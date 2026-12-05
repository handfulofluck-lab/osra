package com.familyshield.agent.social

import android.view.accessibility.AccessibilityEvent
import android.view.accessibility.AccessibilityNodeInfo
import com.familyshield.agent.data.AgentSettings
import com.familyshield.agent.data.ConsentState
import com.familyshield.agent.data.RuleRepository
import javax.inject.Inject
import javax.inject.Singleton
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
    private val lock = Any()
    private val lastCaptureAt = HashMap<String, Long>()
    private val conversationSeen = ConversationCapturePolicy.SeenTracker()
    private val identity = ConversationIdentity()
    private val staged = StagedConversationCapture(
        eligible = {
            StagedCaptureGate.buildEligible(
                buildDebug = com.familyshield.agent.BuildConfig.DEBUG,
                builtInBaseUrl = com.familyshield.agent.BuildConfig.API_BASE,
            ) && StagedCaptureGate.allows(
                buildDebug = com.familyshield.agent.BuildConfig.DEBUG,
                builtInBaseUrl = com.familyshield.agent.BuildConfig.API_BASE,
                activeBaseUrl = settings.baseUrlSync(),
                paired = settings.isPairedSync(),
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
                staged.invalidateAll()
            }
        }
        rules.addRulesAppliedListener {
            synchronized(lock) {
                conversationSeen.retainOnly { appKey -> rules.socialMonitoringEnabled(appKey) }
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
                staged.onPairingChanged()
            }
        }
    }

    internal fun setStagedChatLineSink(sink: StagedChatLineSink) {
        staged.setSink(sink)
    }

    /** Entry point from AccessibilityMonitorService; cheap no-op for unmonitored packages. */
    fun onAccessibilityEvent(
        event: AccessibilityEvent,
        rootProvider: () -> AccessibilityNodeInfo? = { event.source },
        nowMs: Long = System.currentTimeMillis(),
        foregroundPackage: String? = null,
    ) = capture(event, rootProvider, nowMs, scheduleTrailing = true, foregroundPackage = foregroundPackage)

    private fun rootProviderWithCleanup(
        event: AccessibilityEvent,
        pkg: String,
        activeProvider: () -> AccessibilityNodeInfo?,
    ): Pair<() -> AccessibilityNodeInfo?, () -> Unit> {
        val lifecycleLock = Any()
        var window: android.view.accessibility.AccessibilityWindowInfo? = null
        var closed = false
        val provider = {
            val candidate = activeProvider()
            if (candidate?.packageName?.toString() == pkg) {
                candidate
            } else {
                candidate?.recycle()
                synchronized(lifecycleLock) {
                    if (closed) {
                        null
                    } else {
                        if (window == null) {
                            window = runCatching {
                                val source = event.source
                                try {
                                    source?.window
                                } finally {
                                    source?.recycle()
                                }
                            }.getOrNull()
                        }
                        runCatching { window?.root }.getOrNull()
                    }
                }
            }
        }
        val cleanup = {
            synchronized(lifecycleLock) {
                closed = true
                runCatching { window?.recycle() }
                window = null
            }
            Unit
        }
        return provider to cleanup
    }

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
    ) {
        val pkg = foregroundPackage ?: event.packageName?.toString() ?: return
        val appKey = MonitoredApps.appKeyFor(pkg)
        // osra-security#107: WhatsApp may fall back to the event window only when the active root is
        // absent/foreign; non-WhatsApp apps may fall back to event.source only when the active root is
        // absent/foreign AND event.packageName matches the resolved foreground package (never IME/SystemUI).
        // Every app accepts only a supplied root matching the resolved foreground package.
        val (provider, cleanup) = if (appKey == "whatsapp") {
            rootProviderWithCleanup(event, pkg, rootProvider)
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
            )
        } finally {
            if (!keepWindowOpen) cleanup()
        }
    }

    private fun capture(
        pkg: String,
        eventType: Int,
        rootProvider: () -> AccessibilityNodeInfo?,
        nowMs: Long,
        scheduleTrailing: Boolean,
        eventWindowCleanup: () -> Unit = {},
        bypassDebounce: Boolean = false,
        eventPackage: String? = null,
    ) {
        if (consent.isPaused()) {
            onMonitoringPaused()
            return // ADR-0008 §3
        }
        val appKey = MonitoredApps.appKeyFor(pkg) ?: return
        if (appKey == "whatsapp" && eventType == AccessibilityEvent.TYPE_WINDOW_STATE_CHANGED && eventPackage == pkg) {
            identity.onWindowStateChanged(pkg)
        }
        if (!rules.socialMonitoringEnabled(appKey)) {
            cancelTrailing(pkg)
            synchronized(lock) {
                conversationSeen.forgetApp(appKey)
                staged.invalidateAll()
            }
            return
        }
        if (scheduleTrailing && appKey == "whatsapp" && eventType == AccessibilityEvent.TYPE_WINDOW_CONTENT_CHANGED) {
            scheduleTrailingCapture(pkg, rootProvider, nowMs, eventWindowCleanup = eventWindowCleanup)
        }
        val generationBefore = if (appKey == "whatsapp") identity.windowGeneration(pkg) else 0L
        // osra-security#107: never read a root that belongs to another app (also covers the deferred trailing read).
        // An absent/foreign root must not consume the next real row's debounce slot.
        val root = rootProvider()?.let { candidate ->
            if (candidate.packageName?.toString() == pkg) candidate else { candidate.recycle(); null }
        } ?: return
        synchronized(lock) {
            if (!bypassDebounce && !SocialHeuristics.shouldCapture(lastCaptureAt[SocialHeuristics.debounceKey(appKey)], nowMs)) {
                root.recycle()
                return
            }
            lastCaptureAt[SocialHeuristics.debounceKey(appKey)] = nowMs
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
        val generationAfter = if (appKey == "whatsapp") identity.windowGeneration(pkg) else 0L
        synchronized(lock) {
            if (consent.isPaused()) {
                conversationSeen.clear()
                staged.invalidateAll()
                return
            }
            if (!rules.socialMonitoringEnabled(appKey)) {
                conversationSeen.forgetApp(appKey)
                staged.invalidateAll()
                return
            }
            if (appKey == "whatsapp") {
                val conversation = ConversationCapturePolicy.parse(
                    texts,
                    packageId = pkg,
                    listItemCount = listEvidence.itemCount,
                ) ?: return
                val assessment = identity.assess(
                    packageId = pkg,
                    nodes = texts,
                    directions = conversation.directions,
                    windowGenerationBefore = generationBefore,
                    windowGenerationAfter = generationAfter,
                    rereadHeader = rereadHeader,
                    pairingGeneration = settings.pairingGenerationSync(),
                )
                if (!TestChatCaptureGate.allows(context, appKey, conversation.contact)) return
                val captures = conversationSeen.newCaptures(appKey, conversation, packageId = pkg).map {
                    it.copy(
                        verifiedChatKey = assessment.verifiedChatKey,
                        contactUncertain = assessment.contactUncertain,
                    )
                }
                for (capture in captures) {
                    val redacted = TextRedaction.redact(capture.text)
                    if (capture.verifiedChatKey.isNullOrBlank() || capture.direction == null) {
                        queue.recordContextLine(
                            appKey = appKey,
                            appPackage = pkg,
                            sourceIdentity = capture.contact?.let { "screen:$it" },
                            verifiedChatKey = capture.verifiedChatKey,
                            direction = capture.direction ?: Direction.UNKNOWN,
                            occurrenceId = capture.occurrenceId,
                            redactedText = redacted,
                            consentPaused = consent.isPaused(),
                        )
                    } else {
                        staged.onCapture(
                            appPackage = pkg,
                            verifiedChatKey = capture.verifiedChatKey,
                            direction = capture.direction,
                            occurrenceId = capture.occurrenceId,
                            redactedText = redacted,
                        )
                    }
                    queue.enqueue(
                        appKey,
                        capture.contact,
                        redacted,
                        occurrenceId = capture.occurrenceId,
                        contactUncertain = capture.contactUncertain,
                    )
                }
                return
            }
            // #958 / osra-security#116: preserve the bounded longest+newest + UI-noise + draft-exclusion
            // admission boundary for non-WhatsApp apps (never expand to arbitrary feed/comment nodes).
            val (contact, messages) = SocialHeuristics.extractCandidates(
                texts.mapNotNull { it.text },
                draftTexts = texts.filter { it.isEditable || it.isFocused }.mapNotNull { it.text },
            )
            if (messages.isEmpty()) return
            if (!TestChatCaptureGate.allows(context, appKey, contact)) return
            val ordinals = mutableMapOf<String, Int>()
            for (message in messages) {
                val redacted = TextRedaction.redact(message)
                val signature = ConversationCapturePolicy.occurrenceSignature(message)
                val ordinal = ordinals[signature] ?: 0
                ordinals[signature] = ordinal + 1
                val occurrenceId = "$appKey:screen:$signature:$ordinal"
                queue.recordContextLine(
                    appKey = appKey,
                    appPackage = pkg,
                    sourceIdentity = contact?.let { "screen:$it" },
                    verifiedChatKey = null,
                    direction = Direction.UNKNOWN,
                    occurrenceId = occurrenceId,
                    redactedText = redacted,
                    consentPaused = consent.isPaused(),
                )
                queue.enqueue(
                    appKey,
                    contact,
                    redacted,
                    occurrenceId = occurrenceId,
                    contactUncertain = true,
                )
            }
        }
    }

    private fun scheduleTrailingCapture(
        pkg: String,
        rootProvider: () -> AccessibilityNodeInfo?,
        nowMs: Long,
        eventWindowCleanup: () -> Unit,
    ) {
        synchronized(lock) {
            lastWhatsAppEventAt[pkg] = nowMs
            firstPendingEventAt.putIfAbsent(pkg, nowMs)
            pendingRootProviders.put(pkg, rootProvider to eventWindowCleanup)?.second?.invoke()
            if (trailingJobs[pkg]?.isActive == true) return
            trailingJobs[pkg] = trailingScope.launch {
                while (true) {
                    val waitMs = synchronized(lock) {
                        val now = System.currentTimeMillis()
                        val lastEventAt = lastWhatsAppEventAt[pkg] ?: now
                        val firstAt = firstPendingEventAt[pkg] ?: lastEventAt
                        val lastReadAt = lastCaptureAt[SocialHeuristics.debounceKey(MonitoredApps.appKeyFor(pkg).orEmpty())] ?: 0L
                        trailingReadAtMs(lastEventAt, firstAt, lastReadAt) - now
                    }
                    if (waitMs > 0) delay(waitMs)
                    val pending = synchronized(lock) {
                        val now = System.currentTimeMillis()
                        val lastEventAt = lastWhatsAppEventAt[pkg] ?: now
                        val firstAt = firstPendingEventAt[pkg] ?: lastEventAt
                        val lastReadAt = lastCaptureAt[SocialHeuristics.debounceKey(MonitoredApps.appKeyFor(pkg).orEmpty())] ?: 0L
                        if (now < trailingReadAtMs(lastEventAt, firstAt, lastReadAt)) {
                            null
                        } else {
                            pendingRootProviders.remove(pkg)?.also {
                                trailingJobs.remove(pkg)
                                lastWhatsAppEventAt.remove(pkg)
                                firstPendingEventAt.remove(pkg)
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
            trailingJobs.keys.filter { pkg ->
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
        collectVisibleText(node, budget, out, conversationRowKey = null, listItemIndex = null, listEvidence = listEvidence)
    }

    /**
     * #1476 (Kimi Code): the scrollable list's adapter item count, read from its CollectionInfo. The largest
     * scrollable collection on screen is the conversation list; null when none is exposed.
     */
    internal class ListEvidence(var itemCount: Int? = null)

    private fun collectVisibleText(
        node: AccessibilityNodeInfo?,
        budget: StringBuilder,
        out: MutableList<ConversationCapturePolicy.VisibleNode>,
        conversationRowKey: String?,
        listItemIndex: Int?,
        listEvidence: ListEvidence,
    ) {
        if (node == null || !node.isVisibleToUser || budget.length >= MAX_CAPTURE_CHARS) return
        node.collectionInfo?.rowCount?.takeIf { it > 0 && node.isScrollable }?.let { rows ->
            if (rows > (listEvidence.itemCount ?: 0)) listEvidence.itemCount = rows
        }
        val currentItemIndex = node.collectionItemInfo?.rowIndex?.takeIf { it >= 0 } ?: listItemIndex
        val currentRowKey = if (ConversationCapturePolicy.isConversationRow(node.viewIdResourceName.orEmpty())) {
            System.identityHashCode(node).toString()
        } else {
            conversationRowKey
        }
        val text = node.text?.toString() ?: node.contentDescription?.toString()
        if (!text.isNullOrBlank() || ConversationCapturePolicy.isStructuralMarker(node.viewIdResourceName.orEmpty())) {
            out.add(
                ConversationCapturePolicy.VisibleNode(
                    text = text,
                    viewIdResourceName = node.viewIdResourceName.orEmpty(),
                    className = node.className?.toString().orEmpty(),
                    isEditable = node.isEditable,
                    isFocused = node.isFocused,
                    parentViewIdResourceName = node.parent?.viewIdResourceName.orEmpty(),
                    conversationRowKey = currentRowKey,
                    windowId = node.windowId,
                    listItemIndex = currentItemIndex,
                ),
            )
            budget.append(text).append('\n')
        }
        for (i in 0 until node.childCount) {
            val child = node.getChild(i)
            collectVisibleText(child, budget, out, currentRowKey, currentItemIndex, listEvidence)
            child?.recycle()
            if (budget.length >= MAX_CAPTURE_CHARS) return
        }
    }

    fun onMonitoringPaused() = synchronized(lock) {
        cancelAllTrailing()
        conversationSeen.clear()
        staged.invalidateAll()
    }

    companion object {
        /** Max characters collected from the node tree per accessibility event. */
        const val MAX_CAPTURE_CHARS: Int = 4000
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
