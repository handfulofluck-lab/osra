package com.familyshield.agent.social

import android.graphics.Rect
import android.view.accessibility.AccessibilityEvent
import android.view.accessibility.AccessibilityNodeInfo
import com.familyshield.agent.data.AgentSettings
import com.familyshield.agent.data.ConsentState
import com.familyshield.agent.data.RuleRepository
import javax.inject.Inject
import javax.inject.Singleton
import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch

/**
 * Feature #2/#17 social capture: extension of the accessibility pipeline. When the foreground
 * package maps to a monitored app (whatsapp/instagram/tiktok/snapchat/twitter/discord/roblox/line)
 * and the rule set does not opt that app out (absent socialMonitoring key = enabled), the visible
 * node tree is walked (text + content-description, visible nodes only, capped at
 * [MAX_CAPTURE_CHARS] chars per event). WhatsApp/WhatsApp Business queues every new visible
 * conversation bubble through a bounded per-conversation tracker; other monitored apps keep the
 * existing single-candidate heuristic. Text is redacted (TextRedaction) and queued for server-side
 * AI scanning (SocialScanQueue). Debounced to one capture per package per 1500 ms.
 */
@Singleton
class SocialCapture @Inject constructor(
    private val rules: RuleRepository,
    private val queue: SocialScanQueue,
    private val consent: ConsentState,
    @dagger.hilt.android.qualifiers.ApplicationContext private val context: android.content.Context,
    private val settings: AgentSettings,
) {
    internal constructor(
        rules: RuleRepository,
        queue: SocialScanQueue,
        consent: ConsentState,
        context: android.content.Context,
        settings: AgentSettings,
        admissionDispatcher: CoroutineDispatcher,
    ) : this(rules, queue, consent, context, settings) {
        admissionScope = CoroutineScope(SupervisorJob() + admissionDispatcher)
    }

    internal constructor(
        rules: RuleRepository,
        queue: SocialScanQueue,
        consent: ConsentState,
        context: android.content.Context,
        settings: AgentSettings,
        store: ConversationCaptureStateStore,
        hmac: CaptureHmac,
        admissionDispatcher: CoroutineDispatcher = Dispatchers.Unconfined,
    ) : this(rules, queue, consent, context, settings, admissionDispatcher) {
        installConversationTracker(store = store, signature = hmac::sign)
    }

    private var admissionScope = CoroutineScope(SupervisorJob() + Dispatchers.Default)
    private val lock = Any()
    private val lastCaptureAt = HashMap<String, Long>()
    private lateinit var conversationSeen: ConversationCapturePolicy.SeenTracker
    private lateinit var genericContinuity: GenericWindowContinuity
    private val identity = ConversationIdentity()

    init {
        installConversationTracker()
    }

    private fun installConversationTracker(
        store: ConversationCaptureStateStore? = if (settings.isManagedWhenAlreadyActiveSync()) ConversationCaptureFileStore(context) else null,
        signature: (String) -> String = AndroidCaptureHmac()::sign,
    ) {
        conversationSeen = ConversationCapturePolicy.SeenTracker(store = store, signature = signature)
        genericContinuity = GenericWindowContinuity(conversationSeen)
    }
    private val staged = StagedConversationCapture(
        eligible = {
            StagedCaptureGate.buildEligible(
                buildDebug = com.familyshield.agent.BuildConfig.DEBUG,
                builtInBaseUrl = com.familyshield.agent.BuildConfig.API_BASE,
            ) && StagedCaptureGate.allows(
                buildDebug = com.familyshield.agent.BuildConfig.DEBUG,
                builtInBaseUrl = com.familyshield.agent.BuildConfig.API_BASE,
                activeBaseUrl = settings.baseUrlSync(),
                paired = settings.mayCollectSync(
                    consentCurrent = !consent.isPaused(),
                    scopeStillCurrent = !settings.unlinkPendingSync(),
                ),
                consentPaused = consent.isPaused(),
            )
        },
        pairingGeneration = settings::pairingGenerationSync,
        elapsedRealtime = {
            runCatching { android.os.SystemClock.elapsedRealtime() }
                .getOrElse { System.nanoTime() / 1_000_000L }
        },
    )
    private val trailingScope = CoroutineScope(SupervisorJob() + Dispatchers.Default)
    private val trailingJobs = HashMap<String, Job>()
    private val lastWhatsAppEventAt = HashMap<String, Long>()
    private val firstPendingEventAt = HashMap<String, Long>()
    private val pendingRootProviders = HashMap<String, Pair<() -> AccessibilityNodeInfo?, () -> Unit>>()

    init {
        setStagedChatLineSink(queue.stagedContextSink)
        consent.addListener { paused ->
            if (paused) synchronized(lock) {
                cancelAllTrailing()
                conversationSeen.clear()
                genericContinuity.clear()
                staged.invalidateAll()
            }
        }
        rules.addRulesAppliedListener {
            synchronized(lock) {
                conversationSeen.retainOnly { appKey -> rules.socialMonitoringEnabled(appKey) }
                genericContinuity.retainOnly { appKey -> rules.socialMonitoringEnabled(appKey) }
                staged.retainOnly { scope ->
                    MonitoredApps.appKeyFor(scope.appPackage)?.let(rules::socialMonitoringEnabled) == true
                }
                cancelDisabledTrailing()
            }
        }
        settings.addPairingListener { _, _ ->
            synchronized(lock) {
                cancelAllTrailing()
                conversationSeen.clear()
                genericContinuity.clear()
                installConversationTracker()
                staged.onPairingChanged()
            }
        }
    }

    internal fun setStagedChatLineSink(sink: StagedChatLineSink) {
        staged.setSink(sink)
    }

    /** Entry point from AccessibilityMonitorService; cheap no-op for unmonitored packages. */
    @JvmOverloads
    fun onAccessibilityEvent(
        event: AccessibilityEvent,
        rootProvider: () -> AccessibilityNodeInfo? = { event.source },
        nowMs: Long = System.currentTimeMillis(),
        foregroundPackage: String? = null,
        profileUserId: Int = 0,
    ) = capture(event, rootProvider, nowMs, scheduleTrailing = true, foregroundPackage = foregroundPackage, profileUserId = profileUserId)

    private fun nonWhatsAppRootProvider(
        event: AccessibilityEvent,
        pkg: String,
        activeProvider: () -> AccessibilityNodeInfo?,
    ): () -> AccessibilityNodeInfo? = {
        val candidate = activeProvider()
        if (candidate?.packageName?.toString() == pkg) {
            candidate
        } else {
            candidate?.recycle()
            if (event.packageName?.toString() == pkg) {
                runCatching { event.source }.getOrNull()
            } else {
                null
            }
        }
    }

    private fun capture(
        event: AccessibilityEvent,
        rootProvider: () -> AccessibilityNodeInfo?,
        nowMs: Long,
        scheduleTrailing: Boolean,
        foregroundPackage: String?,
        profileUserId: Int = 0,
    ) {
        val pkg = foregroundPackage ?: event.packageName?.toString() ?: return
        val appKey = MonitoredApps.appKeyFor(pkg)
        // osra-security#107: WhatsApp may fall back to the event window only when the active root is
        // absent/foreign; non-WhatsApp apps may fall back to event.source only when the active root is
        // absent/foreign AND event.packageName matches the resolved foreground package (never IME/SystemUI).
        // Every app accepts only a supplied root matching the resolved foreground package.
        val (provider, cleanup) = if (appKey == "whatsapp") {
            AccessibilityRootHelper.rootProviderWithCleanup(event, pkg, rootProvider)
        } else {
            nonWhatsAppRootProvider(event, pkg, rootProvider) to ({})
        }
        val keepWindowOpen = scheduleTrailing && appKey == "whatsapp" &&
            event.eventType == AccessibilityEvent.TYPE_WINDOW_CONTENT_CHANGED
        try {
            capture(
                pkg,
                event.eventType,
                provider,
                nowMs,
                scheduleTrailing,
                eventWindowCleanup = cleanup,
                eventPackage = event.packageName?.toString(),
                profileUserId = profileUserId,
            )
        } finally {
            if (!keepWindowOpen) cleanup()
        }
    }

    private fun debounceScopeKey(appKey: String, profileUserId: Int): String =
        if (profileUserId == 0) SocialHeuristics.debounceKey(appKey) else "${SocialHeuristics.debounceKey(appKey)}:u$profileUserId"

    private fun trailingScopeKey(pkg: String, profileUserId: Int): String =
        if (profileUserId == 0) pkg else "$pkg:u$profileUserId"

    private fun capture(
        pkg: String,
        eventType: Int,
        rootProvider: () -> AccessibilityNodeInfo?,
        nowMs: Long,
        scheduleTrailing: Boolean,
        eventWindowCleanup: () -> Unit = {},
        bypassDebounce: Boolean = false,
        eventPackage: String? = null,
        profileUserId: Int = 0,
    ) {
        if (consent.isPaused()) {
            onMonitoringPaused()
            return // ADR-0008 §3
        }
        val appKey = MonitoredApps.appKeyFor(pkg) ?: return
        if (eventType == AccessibilityEvent.TYPE_WINDOW_STATE_CHANGED && eventPackage == pkg) {
            synchronized(lock) {
                identity.onWindowStateChanged(pkg, userId = profileUserId)
                if (appKey == "whatsapp") {
                    conversationSeen.invalidateWindowLinks(pkg, userId = profileUserId)
                } else {
                    genericContinuity.invalidateWindowLinks(pkg, userId = profileUserId)
                }
            }
        }
        if (!rules.socialMonitoringEnabled(appKey)) {
            cancelTrailing(trailingScopeKey(pkg, profileUserId))
            synchronized(lock) {
                conversationSeen.forgetApp(appKey)
                genericContinuity.forgetApp(appKey)
                staged.invalidateAll()
            }
            return
        }
        if (scheduleTrailing && appKey == "whatsapp" && eventType == AccessibilityEvent.TYPE_WINDOW_CONTENT_CHANGED) {
            scheduleTrailingCapture(pkg, rootProvider, nowMs, eventWindowCleanup = eventWindowCleanup, profileUserId = profileUserId)
        }
        val generationBefore = synchronized(lock) { identity.windowGeneration(pkg, userId = profileUserId) }
        // osra-security#107: never read a root that belongs to another app (also covers the deferred trailing read).
        // An absent/foreign root must not consume the next real row's debounce slot.
        val root = rootProvider()?.let { candidate ->
            if (candidate.packageName?.toString() == pkg) candidate else { candidate.recycle(); null }
        } ?: return
        val dKey = debounceScopeKey(appKey, profileUserId)
        val previousCaptureAt = synchronized(lock) {
            val previous = lastCaptureAt[dKey]
            if (!bypassDebounce && !SocialHeuristics.shouldCapture(previous, nowMs)) {
                root.recycle()
                return
            }
            lastCaptureAt[dKey] = nowMs
            previous
        }
        val texts = ArrayList<ConversationCapturePolicy.VisibleNode>()
        val listEvidence = ListEvidence()
        var rereadHeader: String? = null
        try {
            collectVisibleText(root, StringBuilder(), texts, listEvidence)
            if (appKey == "whatsapp") {
                val headers = runCatching {
                    root.findAccessibilityNodeInfosByViewId("$pkg:id/conversation_contact_name")
                }.getOrDefault(emptyList())
                rereadHeader = headers.singleOrNull()?.text?.toString()?.trim()
                headers.forEach { it.recycle() }
            }
        } finally {
            root.recycle()
        }
        synchronized(lock) {
            // Read the final window generation inside the same capture lock that serializes
            // onWindowStateChanged + invalidateWindowLinks, so a visit change after traversal
            // cannot slip between the generation check and snapshot acceptance.
            val generationAfter = identity.windowGeneration(pkg, userId = profileUserId)
            if (consent.isPaused()) {
                conversationSeen.clear()
                genericContinuity.clear()
                staged.invalidateAll()
                return
            }
            if (!rules.socialMonitoringEnabled(appKey)) {
                conversationSeen.forgetApp(appKey)
                genericContinuity.forgetApp(appKey)
                staged.invalidateAll()
                return
            }
            if (appKey == "whatsapp") {
                val conversation = ConversationCapturePolicy.parse(
                    texts,
                    packageId = pkg,
                    listItemCount = listEvidence.itemCount,
                    containerLeft = listEvidence.containerLeft,
                    containerRight = listEvidence.containerRight,
                    isRtl = null,
                ) ?: return
                val assessment = identity.assess(
                    packageId = pkg,
                    nodes = texts,
                    directions = conversation.directions,
                    windowGenerationBefore = generationBefore,
                    windowGenerationAfter = generationAfter,
                    rereadHeader = rereadHeader,
                    pairingGeneration = settings.pairingGenerationSync(),
                    userId = profileUserId,
                )
                if (!TestChatCaptureGate.allows(context, appKey, conversation.contact)) return
                val stableVisit = generationBefore == generationAfter
                if (!stableVisit) {
                    conversationSeen.invalidateWindowLinks(pkg, userId = profileUserId)
                }
                val trackerAtCapture = conversationSeen
                val versionAtCapture = trackerAtCapture.captureVersion()
                val readAt = queue.readMoment(appKey)
                admissionScope.launch {
                    trackerAtCapture.newCapturesDurable(
                        appKey,
                        conversation,
                        packageId = pkg,
                        userId = profileUserId,
                        windowGeneration = generationAfter,
                        allowWindowLink = stableVisit,
                        expectedVersion = versionAtCapture,
                    ) { capture ->
                        val assessed = capture.copy(
                            verifiedChatKey = assessment.verifiedChatKey,
                            contactUncertain = assessment.contactUncertain,
                        )
                        val redacted = TextRedaction.redact(assessed.text)
                        if (!assessed.verifiedChatKey.isNullOrBlank() && assessed.direction != null) {
                            staged.onCapture(
                                appPackage = pkg,
                                verifiedChatKey = assessed.verifiedChatKey,
                                direction = assessed.direction,
                                occurrenceId = assessed.occurrenceId,
                                redactedText = redacted,
                                profileUserId = profileUserId,
                            )
                        }
                        queue.enqueueDurable(
                            appKey,
                            assessed.contact,
                            redacted,
                            occurrenceId = assessed.occurrenceId,
                            contactUncertain = assessed.contactUncertain,
                            userId = profileUserId,
                            direction = assessed.direction,
                            arrivedAfterMs = assessed.arrivedAfterMs,
                            isValid = { trackerAtCapture.captureVersion() == versionAtCapture },
                            readAtMs = readAt,
                        )
                    }
                }
                return
            }
            // #958 / osra-security#116: preserve the bounded longest+newest + UI-noise + draft-exclusion
            // admission boundary for non-WhatsApp apps (never expand to arbitrary feed/comment nodes).
            // osra#2547 (lead 8185686969): a page with a text field and no message list is a form
            // (the app's own sign-up pages) — nothing from it is kept. A chat has both, even with one
            // single message; a list that cannot be read counts as a chat; in doubt it is read.
            if (SocialHeuristics.isFormPage(
                    hasTextField = listEvidence.sawEditableField,
                    hasMessageList = listEvidence.sawListStructure,
                    pageFullyRead = !listEvidence.walkIncomplete,
                )
            ) {
                synchronized(lock) {
                    if (lastCaptureAt[dKey] == nowMs) {
                        if (previousCaptureAt == null) {
                            lastCaptureAt.remove(dKey)
                        } else {
                            lastCaptureAt[dKey] = previousCaptureAt
                        }
                    }
                }
                return
            }
            // #2549: the name comes from the title bar, or it is not known. The page is read either way.
            val drafts = texts.filter { it.isEditable || it.isFocused }.mapNotNull { it.text?.trim() }
            // Where the app shows no list, its rows are the list: what #2547 takes as the sign of a chat.
            val page = if (texts.any { it.insideList }) texts else texts.map { it.copy(insideList = isMessageRow(it)) }
            val contact = ChatNamePolicy.nameOf(page)
            val firstShort = SocialHeuristics.extractCandidates(page.mapNotNull { it.text }, drafts).first
            val messages = SocialHeuristics.pickMessages(
                // The title is no message. The same word in the list can be one.
                page.filter { it.insideList || it.text?.trim() != contact }.mapNotNull { it.text },
                draftTexts = drafts,
                notAMessage = firstShort?.takeIf { short ->
                    contact == null && page.none { it.insideList && it.text?.trim() == short }
                },
            )
            if (messages.isEmpty()) return
            if (!TestChatCaptureGate.allows(context, appKey, contact)) return
            val stableVisit = generationBefore == generationAfter
            if (!stableVisit) {
                genericContinuity.invalidateWindowLinks(pkg, userId = profileUserId)
            }
            val windowId = texts.mapNotNull { it.windowId }.distinct().singleOrNull()
            val continuityAtCapture = genericContinuity
            val pageTexts = page.filter { it.insideList }.ifEmpty { page }
            val visit = continuityAtCapture.visit(
                packageId = pkg,
                userId = profileUserId,
                windowId = windowId,
                generation = generationAfter,
                named = contact != null,
                lines = pageTexts.mapNotNull { it.text?.trim() }
                    .filter { it.isNotEmpty() && it !in drafts && !ChatNamePolicy.isPageFurniture(it) },
            )
            val versionAtCapture = conversationSeen.captureVersion()
            val readAt = queue.readMoment(appKey)
            admissionScope.launch {
                continuityAtCapture.newCapturesDurable(
                    appKey = appKey,
                    packageId = pkg,
                    userId = profileUserId,
                    windowId = windowId,
                    contact = contact,
                    messages = messages,
                    windowGeneration = generationAfter,
                    allowWindowLink = stableVisit && visit.linked,
                    expectedVersion = versionAtCapture,
                    anonymousVisit = visit.id,
                ) { capture ->
                    queue.enqueueDurable(
                        appKey,
                        capture.contact,
                        TextRedaction.redact(capture.text),
                        occurrenceId = capture.occurrenceId,
                        contactUncertain = capture.contactUncertain,
                        userId = profileUserId,
                        direction = capture.direction ?: Direction.UNKNOWN,
                        isValid = { conversationSeen.captureVersion() == versionAtCapture },
                        readAtMs = readAt,
                    )
                }
            }
        }
    }

    private fun scheduleTrailingCapture(
        pkg: String,
        rootProvider: () -> AccessibilityNodeInfo?,
        nowMs: Long,
        eventWindowCleanup: () -> Unit,
        profileUserId: Int = 0,
    ) {
        val key = trailingScopeKey(pkg, profileUserId)
        val dKey = debounceScopeKey(MonitoredApps.appKeyFor(pkg).orEmpty(), profileUserId)
        synchronized(lock) {
            lastWhatsAppEventAt[key] = nowMs
            firstPendingEventAt.putIfAbsent(key, nowMs)
            pendingRootProviders.put(key, rootProvider to eventWindowCleanup)?.second?.invoke()
            if (trailingJobs[key]?.isActive == true) return
            trailingJobs[key] = trailingScope.launch {
                while (true) {
                    val waitMs = synchronized(lock) {
                        val now = System.currentTimeMillis()
                        val lastEventAt = lastWhatsAppEventAt[key] ?: now
                        val firstAt = firstPendingEventAt[key] ?: lastEventAt
                        val lastReadAt = lastCaptureAt[dKey] ?: 0L
                        trailingReadAtMs(lastEventAt, firstAt, lastReadAt) - now
                    }
                    if (waitMs > 0) delay(waitMs)
                    val pending = synchronized(lock) {
                        val now = System.currentTimeMillis()
                        val lastEventAt = lastWhatsAppEventAt[key] ?: now
                        val firstAt = firstPendingEventAt[key] ?: lastEventAt
                        val lastReadAt = lastCaptureAt[dKey] ?: 0L
                        if (now < trailingReadAtMs(lastEventAt, firstAt, lastReadAt)) {
                            null
                        } else {
                            pendingRootProviders.remove(key)?.also {
                                trailingJobs.remove(key)
                                lastWhatsAppEventAt.remove(key)
                                firstPendingEventAt.remove(key)
                            }
                        }
                    }
                    if (pending != null) {
                        try {
                            // Kimi Code (#1464): at the hard deadline the trailing read may fall inside the debounce
                            // window of a recent immediate read; it must still run, so it bypasses the debounce.
                            capture(
                                pkg,
                                AccessibilityEvent.TYPE_WINDOW_CONTENT_CHANGED,
                                pending.first,
                                System.currentTimeMillis(),
                                scheduleTrailing = false,
                                bypassDebounce = true,
                                profileUserId = profileUserId,
                            )
                        } finally {
                            pending.second()
                        }
                        break
                    }
                }
            }
        }
    }

    private fun cancelTrailing(pkg: String) {
        synchronized(lock) {
            trailingJobs.remove(pkg)?.cancel()
            lastWhatsAppEventAt.remove(pkg)
            firstPendingEventAt.remove(pkg)
            pendingRootProviders.remove(pkg)?.second?.invoke()
        }
    }

    private fun cancelAllTrailing() {
        synchronized(lock) {
            trailingJobs.values.forEach { it.cancel() }
            trailingJobs.clear()
            lastWhatsAppEventAt.clear()
            firstPendingEventAt.clear()
            pendingRootProviders.values.forEach { it.second() }
            pendingRootProviders.clear()
        }
    }

    internal fun cancelDisabledTrailing() {
        synchronized(lock) {
            trailingJobs.keys.filter { key ->
                val pkg = key.substringBefore(":u")
                MonitoredApps.appKeyFor(pkg)?.let(rules::socialMonitoringEnabled) == false
            }.forEach(::cancelTrailing)
        }
    }

    /** Depth-first collection of visible text/content-desc, stopping at [MAX_CAPTURE_CHARS]. */
    internal fun collectVisibleText(
        node: AccessibilityNodeInfo?,
        budget: StringBuilder,
        out: MutableList<ConversationCapturePolicy.VisibleNode>,
        listEvidence: ListEvidence = ListEvidence(),
    ) {
        collectVisibleText(
            node,
            budget,
            out,
            conversationRowKey = null,
            listItemIndex = null,
            rowBoundsLeft = null,
            rowBoundsRight = null,
            parentViewIdResourceName = runCatching { node?.parent?.viewIdResourceName }.getOrElse {
                listEvidence.sawListStructure = true
                listEvidence.walkIncomplete = true
                null
            },
            listEvidence = listEvidence,
        )
    }

    /**
     * #1476 (Kimi Code): the scrollable list's adapter item count, read from its CollectionInfo. The largest
     * scrollable collection on screen is the conversation list; null when none is exposed.
     * #2547: [sawListStructure] is set for any list-like structure (a scrollable container, collection
     * info, a collection item, a conversation/message row, or a RecyclerView/ListView/GridView class),
     * so a page with a text field and no list at all can be told from a chat whose list cannot be read.
     * [walkIncomplete] is set when the walk could not see the whole page (the character budget cut it,
     * a child read came back null, or metadata threw): absence is unproven then and no form is concluded.
     */
    internal class ListEvidence(
        var itemCount: Int? = null,
        var containerLeft: Int? = null,
        var containerRight: Int? = null,
        var sawListStructure: Boolean = false,
        var sawEditableField: Boolean = false,
        var walkIncomplete: Boolean = false,
    )

    /**
     * #2547 (Codex osra-security#260): a view id that names a message or a bubble marks a message row.
     * Such a row is list evidence on its own, so a chat built of plain message rows (the #958 fixture's
     * shape) is never read as a form.
     */
    private fun isMessageLikeViewId(viewId: String): Boolean {
        val resourceName = viewId.substringAfterLast('/').substringAfterLast(':').lowercase()
        if (resourceName.startsWith("error_") || resourceName.startsWith("validation_") ||
            resourceName.endsWith("_error")
        ) return false
        return "message" in resourceName || "bubble" in resourceName
    }

    /** #2549: a row of a list, or a message by its id. The box to write in and its buttons can carry such an id too. */
    private fun isMessageRow(node: ConversationCapturePolicy.VisibleNode): Boolean =
        !node.isEditable && !node.isFocused && (
            node.listItemIndex != null || node.conversationRowKey != null ||
                isMessageLikeViewId(node.viewIdResourceName) && !node.fromDescription && !ChatNamePolicy.isControl(node.className)
            )

    private fun collectVisibleText(
        node: AccessibilityNodeInfo?,
        budget: StringBuilder,
        out: MutableList<ConversationCapturePolicy.VisibleNode>,
        conversationRowKey: String?,
        listItemIndex: Int?,
        rowBoundsLeft: Int?,
        rowBoundsRight: Int?,
        parentViewIdResourceName: String?,
        listEvidence: ListEvidence,
        insideList: Boolean = false,
    ) {
        if (node == null || !node.isVisibleToUser) return
        // osra#2547 (Codex osra-security#260): a walk cut short by the character budget leaves the rest
        // of the page unseen — an absent list is unproven then, and the page is read, never dropped as a form.
        if (budget.length >= MAX_CAPTURE_CHARS) {
            listEvidence.walkIncomplete = true
            return
        }
        if (runCatching { node.isEditable }.getOrDefault(false)) listEvidence.sawEditableField = true
        // Metadata is read once, safely, and the values are reused below. A throwing getter is not the
        // same as missing metadata: the page is in doubt then, so it counts as list-present (read, never
        // silently dropped) and the walk does not prove a form either.
        var metadataFailed = false
        val collectionInfo = runCatching { node.collectionInfo }.getOrElse { metadataFailed = true; null }
        val collectionItemInfo = runCatching { node.collectionItemInfo }.getOrElse { metadataFailed = true; null }
        val viewId = runCatching { node.viewIdResourceName.orEmpty() }.getOrElse { metadataFailed = true; "" }
        val className = runCatching { node.className?.toString().orEmpty() }.getOrElse { metadataFailed = true; "" }
        if (metadataFailed) {
            listEvidence.sawListStructure = true
            listEvidence.walkIncomplete = true
        }
        if (node.isScrollable) {
            listEvidence.sawListStructure = true
            val rows = collectionInfo?.rowCount?.takeIf { it > 0 }
            val grows = rows != null && rows > (listEvidence.itemCount ?: 0)
            if (grows) listEvidence.itemCount = rows
            if (grows || listEvidence.containerLeft == null) {
                val listRect = Rect()
                if (runCatching { node.getBoundsInScreen(listRect); listRect.right > listRect.left }.getOrDefault(false)) {
                    listEvidence.containerLeft = listRect.left
                    listEvidence.containerRight = listRect.right
                }
            }
        } else if (
            collectionInfo != null || collectionItemInfo != null ||
                SocialHeuristics.isMessageListClass(className) ||
                ConversationCapturePolicy.isConversationRow(viewId) || isMessageLikeViewId(viewId)
        ) {
            // #2547: a list that is there but cannot be fully read still counts as a list; in doubt the
            // page is read. Message-shaped rows count too (Codex osra-security#260): a chat with real
            // message rows and a field is a chat even when no scroll/collection metadata is exposed.
            // RecyclerView/ListView/GridView class evidence survives pending adapter updates (Ahmed).
            listEvidence.sawListStructure = true
        }
        val currentItemIndex = collectionItemInfo?.rowIndex?.takeIf { it >= 0 } ?: listItemIndex
        val isRow = ConversationCapturePolicy.isConversationRow(viewId)
        val currentRowKey = if (isRow) {
            System.identityHashCode(node).toString()
        } else {
            conversationRowKey
        }
        var currentRowLeft = rowBoundsLeft
        var currentRowRight = rowBoundsRight
        if (isRow) {
            val rowRect = Rect()
            if (runCatching { node.getBoundsInScreen(rowRect); rowRect.right > rowRect.left }.getOrDefault(false)) {
                currentRowLeft = rowRect.left
                currentRowRight = rowRect.right
            } else {
                currentRowLeft = null
                currentRowRight = null
            }
        }
        val ownText = node.text?.toString()
        val text = ownText ?: node.contentDescription?.toString()
        // #2549: a page that only slides sideways is no list; the title can sit in it.
        val isList = metadataFailed || runCatching {
            (node.isScrollable || collectionInfo != null || SocialHeuristics.isMessageListClass(className)) &&
                SIDEWAYS_CLASSES.none(className::endsWith)
        }.getOrDefault(true)
        if (!text.isNullOrBlank() || ConversationCapturePolicy.isStructuralMarker(viewId)) {
            val nodeRect = Rect()
            val hasBounds = runCatching { node.getBoundsInScreen(nodeRect); nodeRect.right > nodeRect.left }.getOrDefault(false)
            val hasHeight = hasBounds && nodeRect.bottom > nodeRect.top
            out.add(
                ConversationCapturePolicy.VisibleNode(
                    text = text,
                    viewIdResourceName = viewId,
                    className = className,
                    isEditable = node.isEditable,
                    isFocused = node.isFocused,
                    parentViewIdResourceName = parentViewIdResourceName.orEmpty(),
                    conversationRowKey = currentRowKey,
                    windowId = node.windowId,
                    listItemIndex = currentItemIndex,
                    boundsLeft = if (hasBounds) nodeRect.left else null,
                    boundsRight = if (hasBounds) nodeRect.right else null,
                    rowBoundsLeft = currentRowLeft,
                    rowBoundsRight = currentRowRight,
                    insideList = insideList,
                    fromDescription = ownText == null,
                    boundsTop = if (hasHeight) nodeRect.top else null,
                    boundsBottom = if (hasHeight) nodeRect.bottom else null,
                ),
            )
            budget.append(text).append('\n')
        }
        for (i in 0 until node.childCount) {
            val child = node.getChild(i)
            if (child == null) listEvidence.walkIncomplete = true // an unread child leaves the page unproven
            collectVisibleText(
                child,
                budget,
                out,
                currentRowKey,
                currentItemIndex,
                currentRowLeft,
                currentRowRight,
                viewId,
                listEvidence,
                insideList || isList,
            )
            child?.recycle()
            if (budget.length >= MAX_CAPTURE_CHARS) {
                listEvidence.walkIncomplete = true
                return
            }
        }
    }

    fun onMonitoringPaused() = synchronized(lock) {
        cancelAllTrailing()
        conversationSeen.clear()
        genericContinuity.clear()
        staged.invalidateAll()
    }

    companion object {
        /** Max characters collected from the node tree per accessibility event. */
        const val MAX_CAPTURE_CHARS: Int = 4000
        private val SIDEWAYS_CLASSES = listOf("ViewPager", "HorizontalScrollView")
        private const val TRAILING_QUIET_MS = 600L
        /** #1453: upper bound on trailing deferral so continuous UI churn cannot starve open-chat capture. */
        const val TRAILING_MAX_WAIT_MS: Long = 2000L

        /**
         * Kimi Code (#1464): when the trailing open-chat read is due. It waits for a quiet gap and for the
         * immediate-read debounce, but never past the HARD deadline `firstPendingAtMs + TRAILING_MAX_WAIT_MS`:
         * later immediate reads (which move [lastReadAtMs]) cannot postpone it.
         */
        internal fun trailingReadAtMs(lastEventAtMs: Long, firstPendingAtMs: Long, lastReadAtMs: Long): Long {
            val hardDeadline = firstPendingAtMs + TRAILING_MAX_WAIT_MS
            val quietTarget = minOf(lastEventAtMs + TRAILING_QUIET_MS, hardDeadline)
            return minOf(maxOf(quietTarget, lastReadAtMs + SocialHeuristics.DEBOUNCE_WINDOW_MS), hardDeadline)
        }
    }
}
