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

    init {
        setStagedChatLineSink(queue.stagedContextSink)
        consent.addListener { paused ->
            if (paused) synchronized(lock) {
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
            }
        }
        settings.addPairingListener { _, _ ->
            synchronized(lock) {
                conversationSeen.clear()
                staged.onPairingChanged()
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
        if (appKey == "whatsapp" && event.eventType == AccessibilityEvent.TYPE_WINDOW_STATE_CHANGED) {
            identity.onWindowStateChanged(pkg)
        }
        if (!rules.socialMonitoringEnabled(appKey)) {
            synchronized(lock) {
                conversationSeen.forgetApp(appKey)
                staged.invalidateAll()
            }
            return
        }
        synchronized(lock) {
            if (!SocialHeuristics.shouldCapture(lastCaptureAt[SocialHeuristics.debounceKey(appKey)], nowMs)) return
            lastCaptureAt[SocialHeuristics.debounceKey(appKey)] = nowMs
        }
        val generationBefore = if (appKey == "whatsapp") identity.windowGeneration(pkg) else 0L
        val texts = ArrayList<ConversationCapturePolicy.VisibleNode>()
        var rereadHeader: String? = null
        val root = event.source
        if (root != null) {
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
    }

    companion object {
        /** Max characters collected from the node tree per accessibility event. */
        const val MAX_CAPTURE_CHARS: Int = 4000
    }
}
