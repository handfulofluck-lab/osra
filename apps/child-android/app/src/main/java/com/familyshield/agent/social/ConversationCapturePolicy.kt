package com.familyshield.agent.social

import java.util.concurrent.ConcurrentHashMap
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock

/** Recognised WhatsApp conversation rows and bounded occurrence tracking for visible bubbles. */
internal object ConversationCapturePolicy {
    const val MAX_MESSAGES_PER_EVENT: Int = 20
    private const val MAX_OCCURRENCE_SIGNATURES: Int = 128
    private const val MAX_HISTORY_ENTRIES: Int = ConversationCaptureRetention.MAX_HISTORY_PER_CONVERSATION
    private const val VISIT_HEURISTIC_TTL_MS: Long = 30L * 60L * 1000L

    data class VisibleNode(
        val text: String?,
        val viewIdResourceName: String,
        val className: String,
        val isEditable: Boolean,
        val isFocused: Boolean,
        val parentViewIdResourceName: String = "",
        val conversationRowKey: String? = null,
        val windowId: Int? = null,
        /** #1476 (Kimi Code): adapter position of the list item this node sits in, when the list exposes it. */
        val listItemIndex: Int? = null,
        /** #1708: optional horizontal screen bounds of this node (positive width only) for bubble side verification. */
        val boundsLeft: Int? = null,
        val boundsRight: Int? = null,
        /** #1708 / osra-security#148: horizontal bounds of this bubble's enclosing `conversation_row_text` container. */
        val rowBoundsLeft: Int? = null,
        val rowBoundsRight: Int? = null,
        /** #2549: the node sits inside a list or another scrolling part of the page, so it can't be the title. */
        val insideList: Boolean = false,
        /** #2549: the text is only a description for screen readers, such as the name of a button. */
        val fromDescription: Boolean = false,
        /** #2549: vertical place on the screen, to tell the title bar from what is drawn over the list. */
        val boundsTop: Int? = null,
        val boundsBottom: Int? = null,
    )

    data class Conversation(
        val contact: String?,
        val messages: List<String>,
        val directions: List<Direction?> = emptyList(),
        /**
         * #1476 (Kimi Code): viewport-transition evidence beyond text. [listItemCount] is the conversation
         * list's adapter item count and [itemIndexes] the adapter position of each message row. A real new
         * message grows the count; a static redraw, a keyboard resize or a scroll does not.
         */
        val listItemCount: Int? = null,
        val itemIndexes: List<Int?> = emptyList(),
        /**
         * #1721: OS accessibility window ID of this conversation snapshot when exposed, so a
         * headerless exiting/transition snapshot on the same window stays attached to its
         * conversation instead of spawning a fresh anonymous "Unknown contact" bucket.
         */
        val windowId: Int? = null,
    ) {
        /** True only when the list exposes positions and the last message row is the list's last item. */
        val liveTailVisible: Boolean
            get() {
                val count = listItemCount ?: return false
                val last = itemIndexes.lastOrNull() ?: return false
                return count > 0 && last == count - 1
            }
    }
    data class Capture(
        val appKey: String,
        val contact: String?,
        val text: String,
        val occurrenceId: String,
        val direction: Direction? = null,
        val verifiedChatKey: String? = null,
        val contactUncertain: Boolean = true,
        /** Set when the chat was read at this moment without the line, so the line arrived later. */
        val arrivedAfterMs: Long? = null,
    )

    fun parse(
        nodes: List<VisibleNode>,
        packageId: String = "com.whatsapp",
        listItemCount: Int? = null,
        containerLeft: Int? = null,
        containerRight: Int? = null,
        isRtl: Boolean? = null,
    ): Conversation? {
        if (nodes.isEmpty()) return null
        val contact = nodes.firstOrNull { matches(it.viewIdResourceName, "conversation_contact_name", packageId) }
            ?.text?.trim()?.takeIf { it.isNotEmpty() }
        val messageRows = nodes.filter {
            matches(it.viewIdResourceName, "message_text", packageId) &&
                isBubbleParent(it.parentViewIdResourceName, packageId) &&
                !it.isEditable && !it.isFocused && !it.text.isNullOrBlank()
        }.flatMap { node ->
            ScanQueuePolicy.textLines(node.text).map { text -> node to text }
        }.filter { !isNoise(it.second) }.takeLast(MAX_MESSAGES_PER_EVENT)
        if (messageRows.isEmpty()) return null
        val rows = messageRows.map { (node, _) -> rowOf(node, nodes, packageId, containerLeft, containerRight) }
        val sent = rows.filterNotNull().filter { it.hasStatus }.distinctBy { it.key }
        val resolvedIsRtl = isRtl ?: inferWhatsAppRtlFromStatusAnchors(sent)
        val windowId = messageRows.mapNotNull { it.first.windowId }.distinct().singleOrNull()
            ?: nodes.firstOrNull { matches(it.viewIdResourceName, "conversation_contact_name", packageId) }?.windowId
        return Conversation(
            contact = contact,
            messages = messageRows.map { it.second },
            directions = rows.map { directionFor(it, sent, resolvedIsRtl) },
            listItemCount = listItemCount?.takeIf { it > 0 },
            itemIndexes = messageRows.map { (node, _) -> node.listItemIndex },
            windowId = windowId,
        )
    }

    /**
     * The accessibility parent of a message bubble. WhatsApp wraps `message_text` in `conversation_text_row`,
     * but that wrapper is a plain layout that newer WhatsApp builds (seen on 2.26.47.82, Flip4, 5 Dec 2026) no
     * longer mark important for accessibility. Our service does not ask for unimportant views, so the wrapper
     * is absent from its tree and the bubble's parent is the list row `conversation_row_text` itself. Both are
     * conversation-only ids, so the #958 / osra-security#116 boundary (never read arbitrary nodes) is unchanged.
     */
    private fun isBubbleParent(parentId: String, packageId: String): Boolean =
        matches(parentId, "conversation_text_row", packageId) || matches(parentId, "conversation_row_text", packageId)

    /**
     * #1708: positive-only direction classification for a recognised WhatsApp bubble row.
     *
     * - Returns `null` when the row lacks a verified `date` sibling (partial/unverified row).
     * - Returns [Direction.OUTBOUND] when WhatsApp's `status` tick `ImageView` is present in the row.
     * - **Never assumes [Direction.INBOUND] from the absence of `status`:** on MIUI and freshly sent
     *   rows, `status` can be absent or unexposed on the child's own sent messages. Without `status`,
     *   direction is verified ONLY when clear horizontal bubble alignment inside the conversation
     *   container separates start-aligned (`INBOUND`) from end-aligned (`OUTBOUND`) bubbles (respecting
     *   RTL layout direction), or when the bubble clearly ends before the child's own ticked ones do
     *   ([endsBeforeSentOnes]); otherwise returns [Direction.UNKNOWN] so Parent never shows an inverted
     *   "Received" label or victim coaching for the child's own message.
     */
    private enum class BubbleSide { LEFT, RIGHT, AMBIGUOUS }

    private fun bubbleSide(
        bubbleLeft: Int?,
        bubbleRight: Int?,
        containerLeft: Int?,
        containerRight: Int?,
    ): BubbleSide {
        if (bubbleLeft == null || bubbleRight == null || containerLeft == null || containerRight == null) {
            return BubbleSide.AMBIGUOUS
        }
        val containerWidth = containerRight - containerLeft
        val bubbleWidth = bubbleRight - bubbleLeft
        if (containerWidth <= 0 || bubbleWidth <= 0) return BubbleSide.AMBIGUOUS
        if (bubbleLeft < containerLeft - containerWidth / 10 || bubbleRight > containerRight + containerWidth / 10) {
            return BubbleSide.AMBIGUOUS
        }
        val leftMargin = (bubbleLeft - containerLeft).coerceAtLeast(0)
        val rightMargin = (containerRight - bubbleRight).coerceAtLeast(0)
        val maxAnchorMargin = (containerWidth * 20) / 100
        val minAsymmetry = (containerWidth * 15) / 100
        return when {
            rightMargin <= maxAnchorMargin && (leftMargin - rightMargin) >= minAsymmetry -> BubbleSide.RIGHT
            leftMargin <= maxAnchorMargin && (rightMargin - leftMargin) >= minAsymmetry -> BubbleSide.LEFT
            else -> BubbleSide.AMBIGUOUS
        }
    }

    /** The left and right edge of something on the screen. */
    private data class Span(val left: Int, val right: Int) {
        val width get() = right - left
    }

    /**
     * One verified message row (it has a date). The time and the ticks stand inside the bubble, beside a short text, so
     * the text alone ends well before the bubble does. [bubble] is the text, the time and the tick together.
     */
    private class MessageRow(
        val key: String, val hasStatus: Boolean, val bubble: Span?, val date: Span?, val tick: Span?, val container: Span?,
    ) {
        val side = bubbleSide(bubble?.left, bubble?.right, container?.left, container?.right)
    }

    private fun span(left: Int?, right: Int?): Span? =
        if (left != null && right != null && right > left) Span(left, right) else null

    private fun rowOf(
        bubbleNode: VisibleNode,
        nodes: List<VisibleNode>,
        packageId: String,
        containerLeft: Int?,
        containerRight: Int?,
    ): MessageRow? {
        val key = bubbleNode.conversationRowKey ?: return null
        val row = nodes.filter { it.conversationRowKey == key }
        val date = row.firstOrNull { matches(it.viewIdResourceName, "date", packageId) && !it.text.isNullOrBlank() } ?: return null
        val status = row.firstOrNull {
            matches(it.viewIdResourceName, "status", packageId) &&
                (it.className == "android.widget.ImageView" || it.className.endsWith(".ImageView"))
        }
        val text = span(bubbleNode.boundsLeft, bubbleNode.boundsRight)
        val time = span(date.boundsLeft, date.boundsRight)
        val tick = span(status?.boundsLeft, status?.boundsRight)
        return MessageRow(
            key = key,
            hasStatus = status != null,
            // Without the text's own edges the time and the tick say nothing about where the bubble begins.
            bubble = text?.let { listOfNotNull(it, time, tick) }?.let { all -> Span(all.minOf { it.left }, all.maxOf { it.right }) },
            date = time,
            tick = tick,
            container = span(bubbleNode.rowBoundsLeft ?: containerLeft, bubbleNode.rowBoundsRight ?: containerRight),
        )
    }

    /**
     * #1708 / osra-security#148: infers WhatsApp's own layout direction (`false` = LTR, `true` = RTL)
     * strictly from WhatsApp's own captured conversation tree (never from OSRA's app configuration).
     * The tick stands at the outer end of the child's own bubble, however wide that is, so its place says which side is
     * the child's (right = LTR, left = RTL). The bubble's own side counts too. Returns `null` when nothing says it or
     * any two disagree, so geometry-only lines remain [Direction.UNKNOWN].
     */
    private fun inferWhatsAppRtlFromStatusAnchors(sent: List<MessageRow>): Boolean? =
        sent.flatMap { listOf(it.side, tickSide(it)) }
            .filter { it != BubbleSide.AMBIGUOUS }
            .map { it == BubbleSide.LEFT }
            .distinct().singleOrNull()

    private fun tickSide(row: MessageRow): BubbleSide {
        val tick = row.tick ?: return BubbleSide.AMBIGUOUS
        return bubbleSide(tick.left, tick.right, row.container?.left, row.container?.right)
    }

    private fun directionFor(row: MessageRow?, sent: List<MessageRow>, isRtl: Boolean?): Direction? {
        if (row == null) return null
        if (row.hasStatus) return Direction.OUTBOUND
        val bySide = directionFromBounds(row.bubble?.left, row.bubble?.right, row.container?.left, row.container?.right, isRtl)
        if (bySide != Direction.UNKNOWN || isRtl == null) return bySide
        return if (endsBeforeSentOnes(row, sent, isRtl)) Direction.INBOUND else Direction.UNKNOWN
    }

    /**
     * #1708: a long received message fills almost the whole width, so the margins do not tell its side. But every message
     * of the child ends at one line, and a received one ends before it. The time is compared with the time, not with the
     * tick: where a phone hides the tick, the child's own message would look shorter by it.
     *
     * False when no ticked message is on the screen, when the time of one of them was not measured, when they do not end
     * together, or when they do not stand in the same list as [row].
     */
    private fun endsBeforeSentOnes(row: MessageRow, sent: List<MessageRow>, isRtl: Boolean): Boolean {
        val container = row.container ?: return false
        val bubble = row.bubble ?: return false
        if (row.date == null) return false
        val startGap = if (isRtl) container.right - bubble.right else bubble.left - container.left
        if (startGap !in -container.width / 10..container.width / 5) return false
        if (sent.isEmpty() || sent.any { it.date == null || it.container != container }) return false
        val lines = sent.mapNotNull { it.date }.map { endGap(it, container, isRtl) }
        // Compared in whole pixels: a share that is rounded first can pass a limit it does not reach.
        fun perMille(limit: Int) = limit.toLong() * container.width
        if ((lines.max() - lines.min()) * 1000L > perMille(SAME_LINE_PER_MILLE)) return false
        return (endGap(bubble, container, isRtl) - lines.max()) * 1000L >= perMille(CLEARLY_BEFORE_PER_MILLE)
    }

    /** How far [span] ends before the child's side of [container], in pixels. */
    private fun endGap(span: Span, container: Span, isRtl: Boolean): Int =
        if (isRtl) span.left - container.left else container.right - span.right

    /**
     * In thousandths of the list's width: the child's own messages end within this distance of each other. Measured on
     * one Redmi: at the same place (#1708).
     */
    private const val SAME_LINE_PER_MILLE = 20

    /**
     * In thousandths of the list's width: a received message ends at least this far before them. Measured on one Redmi:
     * 56 for a text of three full lines (#1708). On a much wider screen the distance is a smaller part of the width, and
     * the message stays unknown.
     */
    private const val CLEARLY_BEFORE_PER_MILLE = 40

    /**
     * Verifies bubble alignment against the conversation container when BOTH bounds and WhatsApp's
     * layout direction [isRtl] are positively established. Missing [isRtl] (`null`) or missing/wide
     * bounds honestly return [Direction.UNKNOWN] rather than defaulting to LTR.
     */
    internal fun directionFromBounds(
        bubbleLeft: Int?,
        bubbleRight: Int?,
        containerLeft: Int?,
        containerRight: Int?,
        isRtl: Boolean? = null,
    ): Direction {
        if (isRtl == null) return Direction.UNKNOWN
        return when (bubbleSide(bubbleLeft, bubbleRight, containerLeft, containerRight)) {
            BubbleSide.RIGHT -> if (isRtl) Direction.INBOUND else Direction.OUTBOUND
            BubbleSide.LEFT -> if (isRtl) Direction.OUTBOUND else Direction.INBOUND
            BubbleSide.AMBIGUOUS -> Direction.UNKNOWN
        }
    }

    class SeenTracker(
        private val maxConversations: Int = ConversationCaptureRetention.MAX_CONVERSATIONS,
        private val ttlMs: Long = ConversationCaptureRetention.TTL_MS,
        private val headerLossBridgeMs: Long = HEADER_LOSS_BRIDGE_MS,
        private val unnamedContinuityGapMs: Long = UNNAMED_CONTINUITY_GAP_MS,
        private val unnamedContinuityMaxAgeMs: Long = UNNAMED_CONTINUITY_MAX_AGE_MS,
        private val clock: () -> Long = System::currentTimeMillis,
        private val monotonicClock: () -> Long = ::defaultMonotonicMs,
        private val store: ConversationCaptureStateStore? = null,
        private val signature: ((String) -> String)? = null,
        private val health: (String) -> Unit = { message ->
            runCatching { android.util.Log.w("CaptureState", message) }
            Unit
        },
    ) {
        private data class ActiveWindowLink(
            val namedKey: String,
            /** Monotonic elapsed ms of the last snapshot that carried a named header (never refreshed by headerless redraws). */
            val namedSeenAtMonoMs: Long,
            /** Active-visit window generation when the named header was observed (invalidated on window state change). */
            val windowGeneration: Long?,
        )

        private data class ActiveWindowViewport(
            val bucketKey: String,
            /** Monotonic elapsed ms when this continuity chain started (bounded by [unnamedContinuityMaxAgeMs]). */
            val startedAtMonoMs: Long,
            /** Monotonic elapsed ms of the most recent read on this window (bounded by [unnamedContinuityGapMs]). */
            val lastSeenAtMonoMs: Long,
            /** Ordered message signatures last seen on this window. */
            val lastVisibleSignatures: List<String>,
            /** True when anchored by a named read; requires >= 2 ordered lines across window-state changes. */
            val fromNamed: Boolean,
        )

        private data class Seen(
            val signatures: LinkedHashSet<String>,
            var nextOccurrenceId: Long,
            val touchedAtMs: Long,
            val lastVisible: List<String> = emptyList(),
            // Bounded chronological record of seen runs; `null` marks a disjoint viewport jump
            // so earlier viewports cannot accidentally concatenate across a jump.
            val history: List<String?> = emptyList(),
            // #1476: list item count the last time the live tail was on screen (null when the list
            // exposes no positions). Growth since then is real append evidence.
            val tailItemCount: Int? = null,
            val restored: Boolean = false,
        )

        private val seen = LinkedHashMap<String, Seen>()
        /** #1721: maps `(packageId, appKey, userId, windowId)` to the active-visit named conversation link. */
        private val activeNamedByWindow = HashMap<String, ActiveWindowLink>()
        /**
         * #1721: maps `(packageId, appKey, userId, windowId)` to the most recent ordered viewport so
         * repeated unnamed reads of the same OS window within a few seconds continue the prior bucket
         * instead of re-emitting visible lines across transient `TYPE_WINDOW_STATE_CHANGED` bumps.
         */
        private val activeViewportByWindow = HashMap<String, ActiveWindowViewport>()
        private val stateLock = Any()
        private val admissionMutexes = ConcurrentHashMap<String, Mutex>()
        private val untrustedApps = mutableSetOf<String>()
        private var allUntrusted = false
        private var invalidationVersion = 0L
        val trackedConversations: Int get() = seen.size

        init {
            require(store == null || signature != null) { "Persistent capture state requires a keyed signature" }
            if (store != null) {
                val restored = runCatching { store!!.load() }.getOrElse { emptyList() }
                for (state in restored) {
                    // Android window IDs and process-local generations are not durable visit identities.
                    // Only explicitly named conversations restore; anonymous/legacy keys fail open.
                    if (state.key.split('\u0000').getOrNull(2)?.startsWith("N") != true) continue
                    seen[state.key] = Seen(
                        state.signatures,
                        state.nextOccurrenceId,
                        state.touchedAtMs,
                        state.lastVisible,
                        state.history,
                        state.tailItemCount,
                        restored = true,
                    )
                }
                prune()
                persist()
            }
        }

        private val fallbackSignature = CaptureHmac.ephemeral()

        private fun sign(raw: String): String {
            if (signature == null) return occurrenceSignature(raw)
            return runCatching { signature!!.invoke(raw) }.getOrElse { fallbackSignature!!.sign(raw) }
        }

        fun newCaptures(
            appKey: String,
            nodes: List<VisibleNode>,
            packageId: String = "com.whatsapp",
            userId: Int = 0,
            windowGeneration: Long? = null,
            allowWindowLink: Boolean = true,
        ): List<Capture> {
            val conversation = parse(nodes, packageId) ?: return emptyList()
            return newCaptures(appKey, conversation, packageId, userId, windowGeneration, allowWindowLink)
        }

        fun newCaptures(
            appKey: String,
            conversation: Conversation,
            packageId: String = "com.whatsapp",
            userId: Int = 0,
            windowGeneration: Long? = null,
            allowWindowLink: Boolean = true,
            anonymousVisit: Long? = windowGeneration,
        ): List<Capture> = synchronized(stateLock) {
            newCapturesInternal(appKey, conversation, packageId, userId, windowGeneration, allowWindowLink, anonymousVisit) { key, value, viewportWinKey, viewport, clearNamedLink ->
                rememberLocked(key, value, viewportWinKey, viewport, clearNamedLink)
            }
        }

        private fun newCapturesInternal(
            appKey: String,
            conversation: Conversation,
            packageId: String,
            userId: Int,
            windowGeneration: Long?,
            allowWindowLink: Boolean,
            anonymousVisit: Long?,
            rememberCapture: (String, Seen, String?, ActiveWindowViewport?, Boolean) -> Unit,
        ): List<Capture> {
            prune()
            val nowMonoMs = monotonicClock()
            val trimmedContact = conversation.contact?.trim()?.takeIf { it.isNotEmpty() }
            val winKey = conversation.windowId?.let { windowKey(packageId, appKey, userId, it) }
            val messageSignatures = conversation.messages.map { sign("M\u0000$it") }
            var viewportUpdate: ActiveWindowViewport? = null
            var borrowedNamedBucket = false
            val key = if (trimmedContact != null) {
                conversationKey(appKey, trimmedContact, packageId, userId).also { namedKey ->
                    if (winKey != null) {
                        if (allowWindowLink) {
                            activeNamedByWindow[winKey] = ActiveWindowLink(
                                namedKey = namedKey,
                                namedSeenAtMonoMs = nowMonoMs,
                                windowGeneration = windowGeneration,
                            )
                            viewportUpdate = ActiveWindowViewport(
                                bucketKey = namedKey,
                                startedAtMonoMs = nowMonoMs,
                                lastSeenAtMonoMs = nowMonoMs,
                                lastVisibleSignatures = messageSignatures,
                                fromNamed = true,
                            )
                        } else {
                            // A read straddling a visit change processes independently and must never
                            // create or refresh a continuity link under the new generation.
                            activeNamedByWindow.remove(winKey)
                            activeViewportByWindow.remove(winKey)
                        }
                    }
                }
            } else {
                // #1721 narrow fix: a brief headerless snapshot of the SAME OS window during the SAME
                // stable active visit (allowWindowLink, same windowGeneration, within monotonic
                // headerLossBridgeMs of the last named header) continues that named conversation.
                // Headerless snapshots never extend the bridge window.
                val link = winKey?.let { activeNamedByWindow[it] }
                val elapsedMs = if (link != null) nowMonoMs - link.namedSeenAtMonoMs else Long.MAX_VALUE
                val withinBridge = allowWindowLink &&
                    link != null &&
                    link.namedKey in seen &&
                    elapsedMs in 0..headerLossBridgeMs &&
                    (windowGeneration == null || link.windowGeneration == null || link.windowGeneration == windowGeneration)
                if (withinBridge) {
                    val bridgedKey = link!!.namedKey
                    val priorViewport = winKey?.let { activeViewportByWindow[it] }?.takeIf { it.bucketKey == bridgedKey }
                    viewportUpdate = ActiveWindowViewport(
                        bucketKey = bridgedKey,
                        startedAtMonoMs = priorViewport?.startedAtMonoMs ?: nowMonoMs,
                        lastSeenAtMonoMs = nowMonoMs,
                        lastVisibleSignatures = messageSignatures,
                        fromNamed = true,
                    )
                    bridgedKey
                } else {
                    if (winKey != null && link != null) activeNamedByWindow.remove(winKey)
                    // #1721 viewport continuity (shared by WhatsApp and GenericWindowContinuity):
                    // when transient window-state events bump windowGeneration and drop the header on
                    // the same OS window, an unnamed read within the 10 s monotonic gap and 30 s
                    // monotonic max-age continues the prior bucket ONLY when >= 2 lines overlap AND
                    // the new viewport adds lines or scrolls forward (not an identical screen):
                    // - Single-line viewports never continue across a window-state change.
                    // - An identical screen (current == previous) across a window-state change counts
                    //   as new (fail-open on the phone; identical repeats are handled server-side).
                    val priorViewport = winKey?.let { activeViewportByWindow[it] }
                    val gapMs = if (priorViewport != null) nowMonoMs - priorViewport.lastSeenAtMonoMs else Long.MAX_VALUE
                    val ageMs = if (priorViewport != null) nowMonoMs - priorViewport.startedAtMonoMs else Long.MAX_VALUE
                    val continuesPriorViewport = allowWindowLink &&
                        priorViewport != null &&
                        priorViewport.bucketKey in seen &&
                        gapMs in 0..unnamedContinuityGapMs &&
                        ageMs in 0..unnamedContinuityMaxAgeMs &&
                        continuesViewport(priorViewport.lastVisibleSignatures, messageSignatures)
                    if (continuesPriorViewport) {
                        val continuedKey = priorViewport!!.bucketKey
                        borrowedNamedBucket = priorViewport.fromNamed
                        viewportUpdate = ActiveWindowViewport(
                            bucketKey = continuedKey,
                            startedAtMonoMs = priorViewport.startedAtMonoMs,
                            lastSeenAtMonoMs = nowMonoMs,
                            lastVisibleSignatures = messageSignatures,
                            fromNamed = priorViewport.fromNamed,
                        )
                        continuedKey
                    } else {
                        if (winKey != null && !allowWindowLink) {
                            activeViewportByWindow.remove(winKey)
                        }
                        conversationKey(appKey, null, packageId, userId, windowId = conversation.windowId, windowGeneration = anonymousVisit).also { anonKey ->
                            if (winKey != null && allowWindowLink) {
                                viewportUpdate = ActiveWindowViewport(
                                    bucketKey = anonKey,
                                    startedAtMonoMs = nowMonoMs,
                                    lastSeenAtMonoMs = nowMonoMs,
                                    lastVisibleSignatures = messageSignatures,
                                    fromNamed = false,
                                )
                            }
                        }
                    }
                }
            }
            if (trimmedContact != null && conversation.windowId != null) {
                seen.remove(conversationKey(appKey, null, packageId, userId, conversation.windowId, anonymousVisit))
            }
            val previous = if (allUntrusted || appKey in untrustedApps) null else seen[key]
            val signatures = previous?.signatures?.let(::LinkedHashSet) ?: LinkedHashSet()
            // Never write newly emitted lines from an unnamed read into a named chat's history:
            // if an unnamed read of a second chat shares lines with a named chat and carries a new
            // line, fork the updated state into an anonymous bucket so the same text arriving later
            // in the named chat is still emitted.
            val unnamedForkKey = if (borrowedNamedBucket) {
                conversationKey(appKey, null, packageId, userId, windowId = conversation.windowId, windowGeneration = anonymousVisit)
            } else {
                null
            }
            val captureKey = unnamedForkKey ?: key
            var nextId = if (unnamedForkKey != null) {
                maxOf(previous?.nextOccurrenceId ?: 1L, seen[unnamedForkKey]?.nextOccurrenceId ?: 1L)
            } else {
                previous?.nextOccurrenceId ?: 1L
            }
            val captures = mutableListOf<Capture>()
            val lastTail = previous?.lastVisible.orEmpty()
            val history = previous?.history.orEmpty()
            // #1453: If the current viewport is a contiguous slice of any already-seen run in
            // this conversation (static redraw, scrolling back to an earlier viewport even when
            // its first line matches the current tail's last line, or scrolling back down to the
            // live tail), nothing is new and we preserve `lastTail` and `history` unchanged.
            // Equal occurrence counts may identify candidate reordering only with adapter evidence
            // in the current visit. Without it, a scroll-by-one must fail open.
            val currentVisit = previous != null && !previous.restored &&
                clock() - previous.touchedAtMs <= VISIT_HEURISTIC_TTL_MS
            val adapterEvidence = conversation.listItemCount != null && conversation.itemIndexes.isNotEmpty()
            val reorderedVisibleOccurrences = currentVisit && adapterEvidence &&
                messageSignatures.size == lastTail.size &&
                messageSignatures.groupingBy { it }.eachCount() == lastTail.groupingBy { it }.eachCount()
            val tailVisible = conversation.liveTailVisible
            // #1476 (Kimi Code): list item count from the previous event, kept only while the live tail stays
            // on screen. Scrolling away drops it, because older pages load at the top while scrolled up and
            // would shift every position; positions are only compared across consecutive live-tail events.
            val previousTailCount = previous?.tailItemCount
            val nextTailCount = if (tailVisible) conversation.listItemCount else null
            // Rows whose adapter position is at or after the previous item count were appended since the last
            // event: real new occurrences even when their text repeats lines already seen.
            val appendedIndexes = if (tailVisible && previousTailCount != null) {
                conversation.messages.indices.filter { i ->
                    val position = conversation.itemIndexes.getOrNull(i)
                    position != null && position >= previousTailCount
                }
            } else {
                emptyList()
            }
            if (previous != null && (reorderedVisibleOccurrences || containsSublist(lastTail, messageSignatures) || containsSublist(history, messageSignatures))) {
                if (appendedIndexes.isEmpty()) {
                    rememberCapture(key, Seen(signatures, nextId, clock(), lastTail, history, nextTailCount), winKey, viewportUpdate, false)
                    return emptyList()
                }
                // A reduced or repeated live viewport whose text was all seen before, but the list grew:
                // the appended rows are new occurrences (e.g. the child sends another "ok").
                val appendedCaptures = appendedIndexes.map { index ->
                    Capture(
                        appKey,
                        conversation.contact,
                        conversation.messages[index],
                        "$captureKey\u0000${nextId++}",
                        direction = conversation.directions.getOrNull(index),
                        arrivedAfterMs = previous.touchedAtMs,
                    )
                }
                val grownHistory = (history + appendedIndexes.map { messageSignatures[it] })
                    .let { list -> if (list.size > MAX_HISTORY_ENTRIES) list.takeLast(MAX_HISTORY_ENTRIES) else list }
                val forkedViewport = if (unnamedForkKey != null) {
                    viewportUpdate?.copy(bucketKey = unnamedForkKey, fromNamed = false)
                } else {
                    viewportUpdate
                }
                rememberCapture(
                    captureKey,
                    Seen(signatures, nextId, clock(), messageSignatures.takeLast(MAX_MESSAGES_PER_EVENT), grownHistory, nextTailCount),
                    winKey,
                    forkedViewport,
                    unnamedForkKey != null,
                )
                return appendedCaptures
            }
            // Longest suffix of the live tail matching a prefix of the current viewport.
            // Indices before `overlap` are already on screen; indices at/after `overlap` capture
            // newly appended lines (including 3+ consecutive repeats and alternating repeats).
            val overlap = if (previous == null) 0 else longestSuffixPrefixOverlap(lastTail, messageSignatures)
            val trailingOverlap = if (previous == null || !currentVisit || overlap > 0) 0 else longestSuffixSuffixOverlap(lastTail, messageSignatures)
            val trailingOldStart = messageSignatures.size - trailingOverlap
            conversation.messages.forEachIndexed { index, text ->
                val previousText = conversation.messages.getOrNull(index - 1)
                val nextText = conversation.messages.getOrNull(index + 1)
                val predecessor = sign("P\u0000$previousText\u0000$text")
                val successor = sign("S\u0000$text\u0000$nextText")
                val isNew = when {
                    previous == null -> true
                    index >= trailingOldStart -> false
                    overlap > 0 -> index >= overlap
                    else -> !currentVisit || (predecessor !in signatures &&
                        (index == conversation.messages.lastIndex || successor !in signatures))
                }
                if (isNew) {
                    captures += Capture(
                        appKey,
                        conversation.contact,
                        text,
                        "$captureKey\u0000${nextId++}",
                        direction = conversation.directions.getOrNull(index),
                        arrivedAfterMs = previous?.touchedAtMs?.takeIf { index in appendedIndexes },
                    )
                }
                signatures += predecessor
                signatures += successor
            }
            while (signatures.size > MAX_OCCURRENCE_SIGNATURES) {
                signatures.remove(signatures.first())
            }
            // Preserve the live tail when scrolling back into already-seen history (overlap == 0 and
            // nothing new), so scrolling back down to the tail later never re-emits seen lines.
            val nextTail = if (previous == null || overlap > 0 || captures.isNotEmpty()) {
                messageSignatures.takeLast(MAX_MESSAGES_PER_EVENT)
            } else {
                lastTail
            }
            val nextHistory = buildList<String?> {
                addAll(history)
                when {
                    previous == null -> addAll(messageSignatures)
                    overlap > 0 -> {
                        for (i in overlap until messageSignatures.size) add(messageSignatures[i])
                    }
                    captures.isNotEmpty() -> {
                        if (isNotEmpty()) add(null)
                        addAll(messageSignatures.take(trailingOldStart))
                    }
                }
            }.let { list -> if (list.size > MAX_HISTORY_ENTRIES) list.takeLast(MAX_HISTORY_ENTRIES) else list }
            val forkToAnon = unnamedForkKey != null && captures.isNotEmpty()
            val targetKey = if (forkToAnon) unnamedForkKey!! else key
            val finalViewport = if (forkToAnon) {
                viewportUpdate?.copy(bucketKey = targetKey, fromNamed = false)
            } else {
                viewportUpdate
            }
            rememberCapture(targetKey, Seen(signatures, nextId, clock(), nextTail, nextHistory, nextTailCount), winKey, finalViewport, forkToAnon)
            return captures
        }

        suspend fun newCapturesDurable(
            appKey: String,
            conversation: Conversation,
            packageId: String = "com.whatsapp",
            userId: Int = 0,
            windowGeneration: Long? = null,
            allowWindowLink: Boolean = true,
            expectedVersion: Long? = null,
            anonymousVisit: Long? = windowGeneration,
            admit: suspend (Capture) -> Boolean,
        ): List<Capture> = admissionMutexes.getOrPut(appKey) { Mutex() }.withLock {
            var version = 0L
            var commitKey: String? = null
            var commitValue: Seen? = null
            var commitWinKey: String? = null
            var commitViewport: ActiveWindowViewport? = null
            var commitClearNamedLink = false
            val captures = synchronized(stateLock) {
                if (expectedVersion != null && invalidationVersion != expectedVersion) return@withLock emptyList()
                version = expectedVersion ?: invalidationVersion
                newCapturesInternal(appKey, conversation, packageId, userId, windowGeneration, allowWindowLink, anonymousVisit) { key, value, winKey, viewport, clearNamedLink ->
                    commitKey = key
                    commitValue = value
                    commitWinKey = winKey
                    commitViewport = viewport
                    commitClearNamedLink = clearNamedLink
                }
            }
            for (capture in captures) {
                if (expectedVersion != null && captureVersion() != expectedVersion) return@withLock emptyList()
                if (!admit(capture)) return@withLock emptyList()
            }
            synchronized(stateLock) {
                if (version != invalidationVersion) {
                    emptyList()
                } else {
                    val key = commitKey
                    val value = commitValue
                    if (key != null && value != null) rememberLocked(key, value, commitWinKey, commitViewport, commitClearNamedLink)
                    captures
                }
            }
        }

        fun captureVersion(): Long = synchronized(stateLock) { invalidationVersion }

        private fun containsSublist(haystack: List<String?>, needle: List<String>): Boolean {
            if (needle.isEmpty() || needle.size > haystack.size) return false
            outer@ for (start in 0..(haystack.size - needle.size)) {
                for (i in needle.indices) {
                    if (haystack[start + i] != needle[i]) continue@outer
                }
                return true
            }
            return false
        }

        private fun longestSuffixPrefixOverlap(previous: List<String>, current: List<String>): Int {
            val maxLen = minOf(previous.size, current.size)
            for (len in maxLen downTo 1) {
                var matches = true
                val start = previous.size - len
                for (i in 0 until len) {
                    if (previous[start + i] != current[i]) {
                        matches = false
                        break
                    }
                }
                if (matches) return len
            }
            return 0
        }

        private fun longestSuffixSuffixOverlap(previous: List<String>, current: List<String>): Int {
            val maxLen = minOf(previous.size, current.size)
            for (len in maxLen downTo 1) {
                if (previous.takeLast(len) == current.takeLast(len)) return len
            }
            return 0
        }

        private fun continuesViewport(
            previous: List<String>,
            current: List<String>,
        ): Boolean {
            if (previous.size < 2 || current.size < 2) return false
            if (current == previous) return false
            if (current.size > previous.size && current.subList(0, previous.size) == previous) return true
            return longestSuffixPrefixOverlap(previous, current) >= 2
        }

        fun forgetApp(appKey: String) = synchronized(stateLock) {
            invalidateScope(appKey)
            invalidationVersion += 1
            seen.keys.removeAll { key -> key.split('\u0000').getOrNull(1) == appKey }
            pruneWindowLinks()
            persist()
        }

        fun retainOnly(keepApp: (String) -> Boolean) = synchronized(stateLock) {
            val removedApps = seen.keys.mapNotNull { it.split('\u0000').getOrNull(1) }.distinct().filterNot(keepApp)
            removedApps.forEach(::invalidateScope)
            invalidationVersion += 1
            seen.keys.removeAll { key -> !keepApp(key.split('\u0000').getOrNull(1).orEmpty()) }
            pruneWindowLinks()
            persist()
        }

        /**
         * Drops active named-header links (`activeNamedByWindow`) on window-state changes while
         * intentionally keeping `activeViewportByWindow` in place (bounded by monotonic gap and
         * ordered viewport matching) so repeated unnamed reads across transient window-state events
         * do not re-emit already-visible lines.
         */
        fun invalidateWindowLinks(packageId: String, userId: Int = 0) = synchronized(stateLock) {
            val prefix = "$packageId\u0000"
            val userMarker = "\u0000u$userId\u0000"
            activeNamedByWindow.keys.removeAll { it.startsWith(prefix) && it.contains(userMarker) }
        }

        fun clear() = synchronized(stateLock) {
            invalidateScope(null)
            invalidationVersion += 1
            seen.clear()
            activeNamedByWindow.clear()
            activeViewportByWindow.clear()
        }

        private fun invalidateScope(appKey: String?) {
            if (appKey == null) allUntrusted = false else untrustedApps.remove(appKey)
            val currentStore = store ?: return
            val tombstoned = runCatching {
                if (appKey == null) currentStore.clear() else currentStore.invalidate(appKey)
            }.isSuccess
            if (tombstoned) return
            val blanked = runCatching { currentStore.save(emptyList()) }.isSuccess
            if (blanked) return
            if (appKey == null) allUntrusted = true else untrustedApps += appKey
            health("capture state invalidation untrusted scope=${appKey ?: "all"}")
        }

        private fun windowKey(packageId: String, appKey: String, userId: Int, windowId: Int): String =
            "$packageId\u0000$appKey\u0000u$userId\u0000$windowId"

        private fun conversationKey(
            appKey: String,
            contact: String?,
            packageId: String,
            userId: Int = 0,
            windowId: Int? = null,
            windowGeneration: Long? = null,
        ): String {
            // Key distinct anonymous windows by their windowId and visit generation so two separately
            // identified headerless windows or visit transitions never collapse into one bucket.
            val identityPart = if (!contact.isNullOrBlank()) {
                sign("C\u0000$contact")
            } else if (windowId != null) {
                sign("W\u0000$windowId\u0000$windowGeneration")
            } else {
                sign("W\u0000")
            }
            val identityKind = if (contact.isNullOrBlank()) "A" else "N"
            return if (userId == 0) {
                "$packageId\u0000$appKey\u0000$identityKind$identityPart"
            } else {
                "$packageId\u0000$appKey\u0000${identityKind}u$userId\u0000$identityPart"
            }
        }

        private fun prune() {
            val nowMs = clock()
            val cutoff = nowMs - ttlMs
            seen.entries.removeAll { it.value.touchedAtMs < cutoff }
            pruneWindowLinks(monotonicClock())
        }

        private fun pruneWindowLinks(nowMonoMs: Long = monotonicClock()) {
            activeNamedByWindow.entries.removeAll { (_, link) ->
                val elapsed = nowMonoMs - link.namedSeenAtMonoMs
                link.namedKey !in seen || elapsed !in 0..headerLossBridgeMs
            }
            activeViewportByWindow.entries.removeAll { (_, viewport) ->
                val gap = nowMonoMs - viewport.lastSeenAtMonoMs
                val age = nowMonoMs - viewport.startedAtMonoMs
                viewport.bucketKey !in seen ||
                    gap !in 0..unnamedContinuityGapMs ||
                    age !in 0..unnamedContinuityMaxAgeMs
            }
        }

        private fun rememberLocked(
            key: String,
            value: Seen,
            viewportWinKey: String? = null,
            viewport: ActiveWindowViewport? = null,
            clearNamedLink: Boolean = false,
        ) {
            seen.remove(key)
            seen[key] = value
            if (viewportWinKey != null && clearNamedLink) {
                activeNamedByWindow.remove(viewportWinKey)
            }
            if (viewportWinKey != null && viewport != null) {
                activeViewportByWindow[viewportWinKey] = viewport
            }
            while (seen.size > maxConversations) {
                val oldest = seen.keys.firstOrNull() ?: return
                seen.remove(oldest)
            }
            pruneWindowLinks()
            if (persist()) {
                untrustedApps.remove(key.split('\u0000').getOrNull(1))
                allUntrusted = false
            }
        }

        private fun persist(): Boolean {
            if (store == null) return true
            val snapshots = seen.map { (key, value) ->
                CaptureConversationState(
                    key = key,
                    signatures = value.signatures,
                    nextOccurrenceId = value.nextOccurrenceId,
                    touchedAtMs = value.touchedAtMs,
                    lastVisible = value.lastVisible,
                    history = value.history,
                    tailItemCount = value.tailItemCount,
                )
            }
            val retained = ConversationCaptureRetention.prune(snapshots, clock())
            val restoredKeys = seen.filterValues { it.restored }.keys
            seen.clear()
            for (state in retained) {
                seen[state.key] = Seen(
                    state.signatures,
                    state.nextOccurrenceId,
                    state.touchedAtMs,
                    state.lastVisible,
                    state.history,
                    state.tailItemCount,
                    restored = state.key in restoredKeys,
                )
            }
            return runCatching { store!!.save(retained) }.isSuccess
        }

        companion object {
            /** Active-visit transition bridge window (5 s, monotonic elapsed time) from the last observed named header. */
            const val HEADER_LOSS_BRIDGE_MS: Long = 5_000L

            /** Maximum monotonic gap (10 s) between consecutive reads on the same OS window to continue an unnamed viewport. */
            const val UNNAMED_CONTINUITY_GAP_MS: Long = 10_000L

            /** Maximum monotonic total age (30 s) for an unnamed viewport continuity chain before failing closed. */
            const val UNNAMED_CONTINUITY_MAX_AGE_MS: Long = 30_000L

            private fun defaultMonotonicMs(): Long =
                runCatching { android.os.SystemClock.elapsedRealtime().takeIf { it > 0L } }.getOrNull()
                    ?: (System.nanoTime() / 1_000_000L)
        }
    }

    fun occurrenceSignature(raw: String): String {
        val digest = java.security.MessageDigest.getInstance("SHA-256").digest(raw.toByteArray(Charsets.UTF_8))
        return digest.joinToString("") { "%02x".format(it) }
    }

    fun isConversationRow(viewIdResourceName: String): Boolean =
        viewIdResourceName == "com.whatsapp:id/conversation_row_text" ||
            viewIdResourceName == "com.whatsapp.w4b:id/conversation_row_text"

    fun isStructuralMarker(viewIdResourceName: String): Boolean = listOf(
        "conversation_contact_name",
        "conversation_text_row",
        "message_text",
        "status",
    ).any { base ->
        viewIdResourceName == "com.whatsapp:id/$base" || viewIdResourceName == "com.whatsapp.w4b:id/$base"
    }

    private fun matches(actual: String, base: String, packageId: String): Boolean = when (packageId) {
        "com.whatsapp" -> actual == "com.whatsapp:id/$base"
        "com.whatsapp.w4b" -> actual == "com.whatsapp.w4b:id/$base"
        else -> false
    }

    private fun isNoise(text: String): Boolean {
        val lower = text.lowercase()
        if (lower in NOISE) return true
        if (NOISE_PREFIXES.any(lower::startsWith)) return true
        if (lower.contains("end-to-end encrypted") || lower.contains("مشفرة") || lower.contains("مشفر")) return true
        return DATE_TIME_PATTERNS.any { it.matches(lower) }
    }

    private val NOISE = setOf(
        "online", "typing…", "typing...", "recording audio…", "recording audio...",
        "today", "yesterday", "tomorrow", "اليوم", "أمس", "امس", "غدًا", "غدا",
        "type a message", "message", "reply", "forwarded", "edited",
        "you deleted this message", "this message was deleted",
    )

    private val NOISE_PREFIXES = listOf(
        "last seen", "you deleted", "this message was deleted", "only people in this chat",
    )

    private val DATE_TIME_PATTERNS = listOf(
        Regex("^\\d{1,2}:\\d{2}(?::\\d{2})?(\\s*[ap]m)?$"),
        Regex("^\\d{1,2}[/.-]\\d{1,2}([/.-]\\d{2,4})?$"),
        Regex("^\\d{1,2}\\s+\\p{L}+\\s+\\d{4}$"),
        Regex("^\\p{L}+\\s+\\d{1,2},?\\s+\\d{4}$"),
    )
}
