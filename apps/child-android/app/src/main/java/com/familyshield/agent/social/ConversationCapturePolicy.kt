package com.familyshield.agent.social

/** Recognised WhatsApp conversation rows and bounded occurrence tracking for visible bubbles. */
internal object ConversationCapturePolicy {
    const val MAX_MESSAGES_PER_EVENT: Int = 20
    private const val MAX_OCCURRENCE_SIGNATURES: Int = 128
    private const val MAX_HISTORY_ENTRIES: Int = 256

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
        val resolvedIsRtl = isRtl ?: inferWhatsAppRtlFromStatusAnchors(
            messageNodes = messageRows.map { it.first },
            nodes = nodes,
            packageId = packageId,
            containerLeft = containerLeft,
            containerRight = containerRight,
        )
        return Conversation(
            contact = contact,
            messages = messageRows.map { it.second },
            directions = messageRows.map { (node, _) ->
                directionFor(
                    rowKey = node.conversationRowKey,
                    bubbleNode = node,
                    nodes = nodes,
                    packageId = packageId,
                    containerLeft = node.rowBoundsLeft ?: containerLeft,
                    containerRight = node.rowBoundsRight ?: containerRight,
                    isRtl = resolvedIsRtl,
                )
            },
            listItemCount = listItemCount?.takeIf { it > 0 },
            itemIndexes = messageRows.map { (node, _) -> node.listItemIndex },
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
     *   RTL layout direction); otherwise returns [Direction.UNKNOWN] so Parent never shows an inverted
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

    /**
     * #1708 / osra-security#148: infers WhatsApp's own layout direction (`false` = LTR, `true` = RTL)
     * strictly from WhatsApp's own captured conversation tree (never from OSRA's app configuration).
     * Any `status`-tick-verified outgoing bubble with unambiguous horizontal alignment inside its own
     * conversation container anchors the outgoing edge (right = LTR, left = RTL). Returns `null` when
     * no anchor is present or anchors disagree so geometry-only lines remain [Direction.UNKNOWN].
     */
    private fun inferWhatsAppRtlFromStatusAnchors(
        messageNodes: List<VisibleNode>,
        nodes: List<VisibleNode>,
        packageId: String,
        containerLeft: Int?,
        containerRight: Int?,
    ): Boolean? {
        val inferred = messageNodes.mapNotNull { bubbleNode ->
            val rowKey = bubbleNode.conversationRowKey ?: return@mapNotNull null
            val row = nodes.filter { it.conversationRowKey == rowKey }
            val hasDate = row.any { matches(it.viewIdResourceName, "date", packageId) && !it.text.isNullOrBlank() }
            val hasStatus = row.any {
                matches(it.viewIdResourceName, "status", packageId) &&
                    (it.className == "android.widget.ImageView" || it.className.endsWith(".ImageView"))
            }
            if (!hasDate || !hasStatus) return@mapNotNull null
            when (
                bubbleSide(
                    bubbleLeft = bubbleNode.boundsLeft,
                    bubbleRight = bubbleNode.boundsRight,
                    containerLeft = bubbleNode.rowBoundsLeft ?: containerLeft,
                    containerRight = bubbleNode.rowBoundsRight ?: containerRight,
                )
            ) {
                BubbleSide.RIGHT -> false
                BubbleSide.LEFT -> true
                BubbleSide.AMBIGUOUS -> null
            }
        }.distinct()
        return inferred.singleOrNull()
    }

    private fun directionFor(
        rowKey: String?,
        bubbleNode: VisibleNode,
        nodes: List<VisibleNode>,
        packageId: String,
        containerLeft: Int?,
        containerRight: Int?,
        isRtl: Boolean?,
    ): Direction? {
        if (rowKey == null) return null
        val row = nodes.filter { it.conversationRowKey == rowKey }
        val hasDate = row.any {
            matches(it.viewIdResourceName, "date", packageId) && !it.text.isNullOrBlank()
        }
        if (!hasDate) return null
        val hasStatus = row.any {
            matches(it.viewIdResourceName, "status", packageId) &&
                (it.className == "android.widget.ImageView" || it.className.endsWith(".ImageView"))
        }
        if (hasStatus) return Direction.OUTBOUND
        return directionFromBounds(
            bubbleLeft = bubbleNode.boundsLeft,
            bubbleRight = bubbleNode.boundsRight,
            containerLeft = containerLeft,
            containerRight = containerRight,
            isRtl = isRtl,
        )
    }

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
        private val maxConversations: Int = 32,
        private val ttlMs: Long = 30 * 60 * 1000L,
        private val clock: () -> Long = System::currentTimeMillis,
    ) {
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
        )

        private val seen = LinkedHashMap<String, Seen>()
        val trackedConversations: Int get() = seen.size

        fun newCaptures(
            appKey: String,
            nodes: List<VisibleNode>,
            packageId: String = "com.whatsapp",
            userId: Int = 0,
        ): List<Capture> {
            val conversation = parse(nodes, packageId) ?: return emptyList()
            return newCaptures(appKey, conversation, packageId, userId)
        }

        fun newCaptures(
            appKey: String,
            conversation: Conversation,
            packageId: String = "com.whatsapp",
            userId: Int = 0,
        ): List<Capture> {
            prune()
            val key = conversationKey(appKey, conversation.contact, packageId, userId)
            val previous = seen[key]
            val signatures = previous?.signatures ?: LinkedHashSet()
            var nextId = previous?.nextOccurrenceId ?: 1L
            val captures = mutableListOf<Capture>()
            val lastTail = previous?.lastVisible.orEmpty()
            val history = previous?.history.orEmpty()
            // #1453: If the current viewport is a contiguous slice of any already-seen run in
            // this conversation (static redraw, scrolling back to an earlier viewport even when
            // its first line matches the current tail's last line, or scrolling back down to the
            // live tail), nothing is new and we preserve `lastTail` and `history` unchanged.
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
            if (previous != null && (containsSublist(lastTail, conversation.messages) || containsSublist(history, conversation.messages))) {
                if (appendedIndexes.isEmpty()) {
                    remember(key, Seen(signatures, nextId, clock(), lastTail, history, nextTailCount))
                    return emptyList()
                }
                // A reduced or repeated live viewport whose text was all seen before, but the list grew:
                // the appended rows are new occurrences (e.g. the child sends another "ok").
                val appendedCaptures = appendedIndexes.map { index ->
                    Capture(
                        appKey,
                        conversation.contact,
                        conversation.messages[index],
                        "$key\u0000${nextId++}",
                        direction = conversation.directions.getOrNull(index),
                    )
                }
                val grownHistory = (history + appendedIndexes.map { conversation.messages[it] })
                    .let { list -> if (list.size > MAX_HISTORY_ENTRIES) list.takeLast(MAX_HISTORY_ENTRIES) else list }
                remember(
                    key,
                    Seen(signatures, nextId, clock(), conversation.messages.takeLast(MAX_MESSAGES_PER_EVENT), grownHistory, nextTailCount),
                )
                return appendedCaptures
            }
            // Longest suffix of the live tail matching a prefix of the current viewport.
            // Indices before `overlap` are already on screen; indices at/after `overlap` capture
            // newly appended lines (including 3+ consecutive repeats and alternating repeats).
            val overlap = if (previous == null) 0 else longestSuffixPrefixOverlap(lastTail, conversation.messages)
            conversation.messages.forEachIndexed { index, text ->
                val previousText = conversation.messages.getOrNull(index - 1)
                val nextText = conversation.messages.getOrNull(index + 1)
                val predecessor = occurrenceSignature("P\u0000$previousText\u0000$text")
                val successor = occurrenceSignature("S\u0000$text\u0000$nextText")
                val isNew = when {
                    previous == null -> true
                    overlap > 0 -> index >= overlap
                    else -> predecessor !in signatures &&
                        (index == conversation.messages.lastIndex || successor !in signatures)
                }
                if (isNew) {
                    captures += Capture(
                        appKey,
                        conversation.contact,
                        text,
                        "$key\u0000${nextId++}",
                        direction = conversation.directions.getOrNull(index),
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
                conversation.messages.takeLast(MAX_MESSAGES_PER_EVENT)
            } else {
                lastTail
            }
            val nextHistory = buildList<String?> {
                addAll(history)
                when {
                    previous == null -> addAll(conversation.messages)
                    overlap > 0 -> {
                        for (i in overlap until conversation.messages.size) add(conversation.messages[i])
                    }
                    captures.isNotEmpty() -> {
                        if (isNotEmpty()) add(null)
                        addAll(conversation.messages)
                    }
                }
            }.let { list -> if (list.size > MAX_HISTORY_ENTRIES) list.takeLast(MAX_HISTORY_ENTRIES) else list }
            remember(key, Seen(signatures, nextId, clock(), nextTail, nextHistory, nextTailCount))
            return captures
        }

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

        fun forgetApp(appKey: String) {
            seen.keys.removeAll { key -> key.split('\u0000').getOrNull(1) == appKey }
        }

        fun retainOnly(keepApp: (String) -> Boolean) {
            seen.keys.removeAll { key -> !keepApp(key.split('\u0000').getOrNull(1).orEmpty()) }
        }

        fun clear() = seen.clear()

        private fun conversationKey(appKey: String, contact: String?, packageId: String, userId: Int = 0): String =
            if (userId == 0) {
                "$packageId\u0000$appKey\u0000${occurrenceSignature(contact.orEmpty())}"
            } else {
                "$packageId\u0000$appKey\u0000u$userId\u0000${occurrenceSignature(contact.orEmpty())}"
            }

        private fun prune() {
            val cutoff = clock() - ttlMs
            seen.entries.removeAll { it.value.touchedAtMs < cutoff }
        }

        private fun remember(key: String, value: Seen) {
            seen.remove(key)
            seen[key] = value
            while (seen.size > maxConversations) {
                val oldest = seen.keys.firstOrNull() ?: return
                seen.remove(oldest)
            }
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
