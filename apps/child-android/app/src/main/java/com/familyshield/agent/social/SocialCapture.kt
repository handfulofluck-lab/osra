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
    private val genericOpenChatSeen = ConversationCapturePolicy.SeenTracker()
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
    private val pendingRootProviders = HashMap<String, () -> AccessibilityNodeInfo?>()

    init {
        setStagedChatLineSink(queue.stagedContextSink)
        consent.addListener { paused ->
            if (paused) synchronized(lock) {
                cancelAllTrailing()
                conversationSeen.clear()
                genericOpenChatSeen.clear()
                staged.invalidateAll()
            }
        }
        rules.addRulesAppliedListener {
            synchronized(lock) {
                conversationSeen.retainOnly { appKey -> rules.socialMonitoringEnabled(appKey) }
                genericOpenChatSeen.retainOnly { appKey -> rules.socialMonitoringEnabled(appKey) }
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
                genericOpenChatSeen.clear()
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
    ) = capture(event, rootProvider, nowMs, scheduleTrailing = true)

    private fun capture(
        event: AccessibilityEvent,
        rootProvider: () -> AccessibilityNodeInfo?,
        nowMs: Long,
        scheduleTrailing: Boolean,
    ) {
        val pkg = event.packageName?.toString() ?: return
        // osra-security#107: only WhatsApp reads the live window root; every other app keeps the event source.
        val provider: () -> AccessibilityNodeInfo? =
            if (MonitoredApps.appKeyFor(pkg) == "whatsapp") rootProvider else ({ event.source })
        capture(pkg, event.eventType, provider, nowMs, scheduleTrailing)
    }

    private fun capture(
        pkg: String,
        eventType: Int,
        rootProvider: () -> AccessibilityNodeInfo?,
        nowMs: Long,
        scheduleTrailing: Boolean,
    ) {
        if (consent.isPaused()) {
            onMonitoringPaused()
            return // ADR-0008 §3
        }
        val appKey = MonitoredApps.appKeyFor(pkg) ?: return
        if (appKey == "whatsapp" && eventType == AccessibilityEvent.TYPE_WINDOW_STATE_CHANGED) {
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
            scheduleTrailingCapture(pkg, rootProvider, nowMs)
        }
        val generationBefore = if (appKey == "whatsapp") identity.windowGeneration(pkg) else 0L
        // osra-security#107: never read a root that belongs to another app (also covers the deferred trailing read).
        // An absent/foreign root must not consume the next real row's debounce slot.
        val root = rootProvider()?.let { candidate ->
            if (candidate.packageName?.toString() == pkg) candidate else { candidate.recycle(); null }
        } ?: return
        synchronized(lock) {
            if (!SocialHeuristics.shouldCapture(lastCaptureAt[SocialHeuristics.debounceKey(appKey)], nowMs)) {
                root.recycle()
                return
            }
            lastCaptureAt[SocialHeuristics.debounceKey(appKey)] = nowMs
        }
        val texts = ArrayList<ConversationCapturePolicy.VisibleNode>()
        var rereadHeader: String? = null
        try {
            collectVisibleText(root, StringBuilder(), texts)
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
                genericOpenChatSeen.forgetApp(appKey)
                staged.invalidateAll()
                return
            }
            if (appKey == "whatsapp") {
                val conversation = ConversationCapturePolicy.parse(texts, packageId = pkg) ?: return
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
                    staged.onCapture(
                        appPackage = pkg,
                        verifiedChatKey = capture.verifiedChatKey,
                        direction = capture.direction,
                        occurrenceId = capture.occurrenceId,
                        redactedText = redacted,
                    )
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
            // #958 / #1453: extract visible non-draft lines per line across all non-WhatsApp
            // monitored apps and track occurrences so repeated open-chat lines get distinct
            // occurrenceIds instead of falling into the 10-minute null-occurrence cooldown.
            val drafts = texts.filter { it.isEditable || it.isFocused }.mapNotNull { it.text?.trim() }.toSet()
            val allVisible = texts.mapNotNull { it.text?.trim()?.takeIf(String::isNotEmpty) }
            val (contact, fallbackCandidates) = SocialHeuristics.extractCandidates(allVisible, draftTexts = drafts)
            val perLineMessages = texts
                .filter { !it.isEditable && !it.isFocused }
                .mapNotNull { it.text?.trim()?.takeIf(String::isNotEmpty) }
                .filter { it != contact && it !in drafts }
                .takeLast(ConversationCapturePolicy.MAX_MESSAGES_PER_EVENT)
            val messages = if (perLineMessages.isNotEmpty()) perLineMessages else fallbackCandidates
            if (messages.isEmpty()) return
            if (!TestChatCaptureGate.allows(context, appKey, contact)) return
            val captures = genericOpenChatSeen.newCaptures(
                appKey,
                ConversationCapturePolicy.Conversation(contact = contact, messages = messages),
                packageId = pkg,
            )
            for (capture in captures) {
                queue.enqueue(
                    appKey,
                    capture.contact,
                    TextRedaction.redact(capture.text),
                    source = ScanQueuePolicy.SOURCE_SCREEN,
                    occurrenceId = capture.occurrenceId,
                )
            }
        }
    }

    private fun scheduleTrailingCapture(
        pkg: String,
        rootProvider: () -> AccessibilityNodeInfo?,
        nowMs: Long,
    ) {
        synchronized(lock) {
            lastWhatsAppEventAt[pkg] = nowMs
            firstPendingEventAt.putIfAbsent(pkg, nowMs)
            pendingRootProviders[pkg] = rootProvider
            if (trailingJobs[pkg]?.isActive == true) return
            trailingJobs[pkg] = trailingScope.launch {
                while (true) {
                    val waitMs = synchronized(lock) {
                        val now = System.currentTimeMillis()
                        val lastEventAt = lastWhatsAppEventAt[pkg] ?: now
                        val firstAt = firstPendingEventAt[pkg] ?: lastEventAt
                        val lastReadAt = lastCaptureAt[SocialHeuristics.debounceKey(MonitoredApps.appKeyFor(pkg).orEmpty())] ?: 0L
                        val quietTarget = minOf(lastEventAt + TRAILING_QUIET_MS, firstAt + TRAILING_MAX_WAIT_MS)
                        maxOf(quietTarget, lastReadAt + SocialHeuristics.DEBOUNCE_WINDOW_MS) - now
                    }
                    if (waitMs > 0) delay(waitMs)
                    val pending = synchronized(lock) {
                        val now = System.currentTimeMillis()
                        val lastEventAt = lastWhatsAppEventAt[pkg] ?: now
                        val firstAt = firstPendingEventAt[pkg] ?: lastEventAt
                        val lastReadAt = lastCaptureAt[SocialHeuristics.debounceKey(MonitoredApps.appKeyFor(pkg).orEmpty())] ?: 0L
                        val quietTarget = minOf(lastEventAt + TRAILING_QUIET_MS, firstAt + TRAILING_MAX_WAIT_MS)
                        if (now < quietTarget || now < lastReadAt + SocialHeuristics.DEBOUNCE_WINDOW_MS) {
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
                        capture(pkg, AccessibilityEvent.TYPE_WINDOW_CONTENT_CHANGED, pending, System.currentTimeMillis(), scheduleTrailing = false)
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
            pendingRootProviders.remove(pkg)
        }
    }

    private fun cancelAllTrailing() {
        synchronized(lock) {
            trailingJobs.values.forEach { it.cancel() }
            trailingJobs.clear()
            lastWhatsAppEventAt.clear()
            firstPendingEventAt.clear()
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
    internal fun collectVisibleText(node: AccessibilityNodeInfo?, budget: StringBuilder, out: MutableList<ConversationCapturePolicy.VisibleNode>) {
        collectVisibleText(node, budget, out, conversationRowKey = null)
    }

    private fun collectVisibleText(
        node: AccessibilityNodeInfo?,
        budget: StringBuilder,
        out: MutableList<ConversationCapturePolicy.VisibleNode>,
        conversationRowKey: String?,
    ) {
        if (node == null || !node.isVisibleToUser || budget.length >= MAX_CAPTURE_CHARS) return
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
                ),
            )
            budget.append(text).append('\n')
        }
        for (i in 0 until node.childCount) {
            val child = node.getChild(i)
            collectVisibleText(child, budget, out, currentRowKey)
            child?.recycle()
            if (budget.length >= MAX_CAPTURE_CHARS) return
        }
    }

    fun onMonitoringPaused() = synchronized(lock) {
        cancelAllTrailing()
        conversationSeen.clear()
        genericOpenChatSeen.clear()
        staged.invalidateAll()
    }

    companion object {
        /** Max characters collected from the node tree per accessibility event. */
        const val MAX_CAPTURE_CHARS: Int = 4000
        private const val TRAILING_QUIET_MS = 600L
        /** #1453: upper bound on trailing deferral so continuous UI churn cannot starve open-chat capture. */
        const val TRAILING_MAX_WAIT_MS: Long = 2000L
    }
}
