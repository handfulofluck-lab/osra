package com.familyshield.agent.social

import android.view.accessibility.AccessibilityEvent
import android.view.accessibility.AccessibilityNodeInfo
import com.familyshield.agent.data.AgentSettings
import com.familyshield.agent.data.ConsentState
import com.familyshield.agent.data.RuleRepository
import javax.inject.Inject
import javax.inject.Singleton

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
    private val chatIdentity = ChatIdentity()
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
        elapsedRealtime = android.os.SystemClock::elapsedRealtime,
    )

    init {
        consent.addListener { paused ->
            if (paused) synchronized(lock) {
                conversationSeen.clear()
                staged.invalidateAll()
                chatIdentity.reset()
            }
        }
        rules.addRulesAppliedListener {
            synchronized(lock) {
                conversationSeen.retainOnly { appKey -> rules.socialMonitoringEnabled(appKey) }
                staged.retainOnly { scope ->
                    MonitoredApps.appKeyFor(scope.appPackage)?.let(rules::socialMonitoringEnabled) == true
                }
            }
        }
        settings.addPairingListener { _, _ ->
            synchronized(lock) {
                conversationSeen.clear()
                staged.onPairingChanged()
                chatIdentity.reset()
            }
        }
    }

    internal fun setStagedChatLineSink(sink: StagedChatLineSink) {
        staged.setSink(sink)
    }

    /** Entry point from AccessibilityMonitorService; cheap no-op for unmonitored packages. */
    fun onAccessibilityEvent(event: AccessibilityEvent, nowMs: Long = System.currentTimeMillis()) {
        if (consent.isPaused()) {
            onMonitoringPaused()
            return // ADR-0008 §3
        }
        val pkg = event.packageName?.toString() ?: return
        val appKey = MonitoredApps.appKeyFor(pkg) ?: return
        if (!rules.socialMonitoringEnabled(appKey)) {
            synchronized(lock) {
                conversationSeen.forgetApp(appKey)
                staged.invalidateAll()
                chatIdentity.reset()
            }
            return
        }
        // #1305 item 6: every window change counts, before the debounce, so a chat switch during a walk
        // is always seen.
        if (appKey == "whatsapp" && event.eventType == AccessibilityEvent.TYPE_WINDOW_STATE_CHANGED) {
            chatIdentity.onWindowStateChanged(pkg)
        }
        synchronized(lock) {
            if (!SocialHeuristics.shouldCapture(lastCaptureAt[SocialHeuristics.debounceKey(appKey)], nowMs)) return
            lastCaptureAt[SocialHeuristics.debounceKey(appKey)] = nowMs
        }
        val texts = ArrayList<ConversationCapturePolicy.VisibleNode>()
        val generationBefore = chatIdentity.generation(pkg)
        var headerReread: List<String?> = emptyList()
        val root = event.source
        if (root != null) {
            try {
                collectVisibleText(root, StringBuilder(), texts)
                if (appKey == "whatsapp") headerReread = rereadHeader(root, pkg)
            } finally {
                root.recycle()
            }
        }
        val generationAfter = chatIdentity.generation(pkg)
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
                val conversation = ConversationCapturePolicy.parse(texts, packageId = pkg) ?: return
                if (!TestChatCaptureGate.allows(context, appKey, conversation.contact)) return
                val certain = ChatIdentityCheck.isCertain(
                    conversation = conversation,
                    headerReread = headerReread,
                    generationBefore = generationBefore,
                    generationAfter = generationAfter,
                )
                // Karim 29 Nov: an uncertain chat name never drops a line. It is queued for scanning marked
                // `contactUncertain` (the parent sees "!"), and gets no context key, so it can never be joined
                // into another chat's context.
                val verifiedChatKey = if (certain) {
                    chatIdentity.keyFor(pkg, conversation.contact!!, generationAfter)
                } else {
                    chatIdentity.breakVisit(pkg)
                    null
                }
                for (capture in conversationSeen.newCaptures(appKey, conversation, packageId = pkg)) {
                    val redacted = TextRedaction.redact(capture.text)
                    staged.onCapture(
                        appPackage = pkg,
                        verifiedChatKey = verifiedChatKey,
                        direction = capture.direction,
                        occurrenceId = capture.occurrenceId,
                        redactedText = redacted,
                    )
                    queue.enqueue(
                        appKey,
                        capture.contact,
                        redacted,
                        occurrenceId = capture.occurrenceId,
                        contactUncertain = !certain,
                        direction = capture.direction?.wire,
                    )
                }
                return
            }
            val (contact, message) = SocialHeuristics.extractContactAndMessage(texts.mapNotNull { it.text })
            val redacted = message?.let { TextRedaction.redact(it) } ?: return
            if (!TestChatCaptureGate.allows(context, appKey, contact)) return
            queue.enqueue(appKey, contact, redacted)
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
        conversationSeen.clear()
        staged.invalidateAll()
        chatIdentity.reset()
    }

    /** Second read of the top-bar title on the same root, after the walk (#1305 item 6 stability check). */
    private fun rereadHeader(root: AccessibilityNodeInfo, pkg: String): List<String?> {
        val found = runCatching { root.findAccessibilityNodeInfosByViewId("$pkg:id/conversation_contact_name") }
            .getOrNull() ?: return emptyList()
        return found.map { node ->
            try {
                node.text?.toString()?.trim()
            } finally {
                node.recycle()
            }
        }
    }

    companion object {
        /** Max characters collected from the node tree per accessibility event. */
        const val MAX_CAPTURE_CHARS: Int = 4000
    }
}
