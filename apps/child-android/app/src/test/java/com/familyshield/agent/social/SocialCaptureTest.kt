package com.familyshield.agent.social

import android.content.Context
import android.graphics.Rect
import android.view.accessibility.AccessibilityNodeInfo
import com.familyshield.agent.data.ConsentState
import com.familyshield.agent.data.RuleRepository
import com.familyshield.agent.data.db.PendingScanDao
import com.familyshield.agent.data.db.PendingScanEntity
import java.io.File
import java.nio.file.Files
import java.util.concurrent.CopyOnWriteArrayList
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeoutOrNull
import kotlinx.coroutines.yield
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import org.mockito.Mockito

class SocialCaptureTest {
    private fun mockQueue(durableResults: ArrayDeque<Boolean>? = null): SocialScanQueue {
        val sink = object : StagedChatLineSink {
            override fun onLine(line: StagedChatLine) = Unit
            override fun onScopeInvalidated(scope: ConversationScope) = Unit
        }
        return Mockito.mock(SocialScanQueue::class.java, org.mockito.stubbing.Answer { invocation ->
            when {
                invocation.method.name == "enqueueDurable" && durableResults != null -> durableResults.removeFirst()
                invocation.method.name == "enqueueDurable" -> true
                else -> org.mockito.Answers.RETURNS_DEFAULTS.answer(invocation)
            }
        }).apply {
            Mockito.`when`(stagedContextSink).thenReturn(sink)
        }
    }

    private fun enqueueInvocations(queue: SocialScanQueue) =
        Mockito.mockingDetails(queue).invocations.filter { it.method.name == "enqueue" || it.method.name == "enqueueDurable" }

    private fun node(
        text: String?,
        id: String,
        className: String = "android.widget.TextView",
        editable: Boolean = false,
        focused: Boolean = false,
        children: List<AccessibilityNodeInfo> = emptyList(),
        boundsLeft: Int? = null,
        boundsRight: Int? = null,
        scrollable: Boolean = false,
    ): AccessibilityNodeInfo = Mockito.mock(AccessibilityNodeInfo::class.java).apply {
        Mockito.`when`(viewIdResourceName).thenReturn(id)
        Mockito.`when`(this.text).thenReturn(text)
        Mockito.`when`(contentDescription).thenReturn(null)
        Mockito.`when`(this.className).thenReturn(className)
        Mockito.`when`(isVisibleToUser).thenReturn(true)
        Mockito.`when`(isEditable).thenReturn(editable)
        Mockito.`when`(isFocused).thenReturn(focused)
        Mockito.`when`(this.isScrollable).thenReturn(scrollable)
        Mockito.`when`(childCount).thenReturn(children.size)
        if (boundsLeft != null && boundsRight != null) {
            Mockito.doAnswer { inv ->
                val rect = inv.getArgument<Rect>(0)
                rect.left = boundsLeft
                rect.right = boundsRight
                null
            }.`when`(this).getBoundsInScreen(Mockito.any(Rect::class.java))
        }
        children.forEachIndexed { index, child ->
            Mockito.`when`(getChild(index)).thenReturn(child)
            Mockito.`when`(child.parent).thenReturn(this)
        }
    }

    private fun capture(): SocialCapture = SocialCapture(
        Mockito.mock(RuleRepository::class.java),
        mockQueue(),
        Mockito.mock(ConsentState::class.java),
        Mockito.mock(Context::class.java),
        Mockito.mock(com.familyshield.agent.data.AgentSettings::class.java),
        kotlinx.coroutines.Dispatchers.Unconfined,
    )

    @Test
    fun `actual collection keeps textless row markers and verifies message ancestry`() {
        val root = node(null, "com.whatsapp:id/conversation_text_row", children = listOf(
            node("Alex", "com.whatsapp:id/conversation_contact_name"),
            node("real bubble", "com.whatsapp:id/message_text"),
            node("unrelated label", "com.whatsapp:id/other"),
        ))
        val out = mutableListOf<ConversationCapturePolicy.VisibleNode>()

        capture().collectVisibleText(root, StringBuilder(), out)
        val conversation = ConversationCapturePolicy.parse(out)

        assertEquals(listOf("real bubble"), conversation?.messages)
    }

    @Test
    fun `actual collection excludes compose draft and wrong parent while keeping valid sibling`() {
        val root = node(null, "com.whatsapp:id/root", children = listOf(
            node("Alex", "com.whatsapp:id/conversation_contact_name"),
            node(null, "com.whatsapp:id/conversation_text_row", children = listOf(
                node("valid sibling", "com.whatsapp:id/message_text"),
            )),
            node(null, "com.whatsapp:id/other_row", children = listOf(
                node("wrong parent", "com.whatsapp:id/message_text"),
            )),
            node("unsent draft", "com.whatsapp:id/entry", "android.widget.EditText", editable = true, focused = true),
        ))
        val out = mutableListOf<ConversationCapturePolicy.VisibleNode>()

        capture().collectVisibleText(root, StringBuilder(), out)

        assertEquals(listOf("valid sibling"), ConversationCapturePolicy.parse(out)?.messages)
    }

    private fun fire(
        capture: SocialCapture,
        packageId: String,
        root: AccessibilityNodeInfo,
        nowMs: Long = 1_000L,
    ) {
        val event = Mockito.mock(android.view.accessibility.AccessibilityEvent::class.java)
        Mockito.`when`(event.packageName).thenReturn(packageId)
        Mockito.`when`(event.source).thenReturn(root)
        Mockito.`when`(root.packageName).thenReturn(packageId)
        capture.onAccessibilityEvent(event, nowMs = nowMs)
    }

    private fun fireResolvedForeground(
        capture: SocialCapture,
        eventPackage: String,
        foregroundPackage: String,
        activeRoot: AccessibilityNodeInfo,
        nowMs: Long,
        eventType: Int = android.view.accessibility.AccessibilityEvent.TYPE_VIEW_TEXT_CHANGED,
        activePackage: String? = null,
    ) {
        val source = node(null, "$eventPackage:id/root").apply {
            Mockito.`when`(packageName).thenReturn(eventPackage)
        }
        val event = Mockito.mock(android.view.accessibility.AccessibilityEvent::class.java)
        Mockito.`when`(event.packageName).thenReturn(eventPackage)
        Mockito.`when`(event.eventType).thenReturn(eventType)
        Mockito.`when`(event.source).thenReturn(source)
        Mockito.`when`(activeRoot.packageName).thenReturn(activePackage ?: foregroundPackage)
        val foregroundMethod = SocialCapture::class.java.methods.firstOrNull {
            it.name == "onAccessibilityEvent" && it.parameterCount == 4
        }
        if (foregroundMethod == null) {
            capture.onAccessibilityEvent(event, { activeRoot }, nowMs = nowMs)
        } else {
            foregroundMethod.invoke(capture, event, { activeRoot }, nowMs, foregroundPackage)
        }
    }

    @Test
    fun `every resolved foreground app captures an IME event from its active app root`() {
        // Mutant: deriving the package from the IME event, or restoring event.source for non-WhatsApp,
        // leaves every queue empty on unchanged production. Reflection keeps this same fixture runnable
        // before and after the additive foregroundPackage parameter exists; it is not a mock of capture.
        val packages = mapOf(
            "whatsapp" to "com.whatsapp",
            "instagram" to "com.instagram.android",
            "tiktok" to "com.zhiliaoapp.musically",
            "snapchat" to "com.snapchat.android",
            "twitter" to "com.twitter.android",
            "discord" to "com.discord",
            "roblox" to "com.roblox.client",
            "line" to "jp.naver.line.android",
            "youtube" to "com.google.android.youtube",
            "telegram" to "org.telegram.messenger",
            "reddit" to "com.reddit.frontpage",
            "messenger" to "com.facebook.orca",
            "facebook" to "com.facebook.katana",
            "facebook_lite" to "com.facebook.lite",
        )
        assertEquals(MonitoredApps.APP_KEYS, packages.keys)
        val longBubble = "Hey, how was school today and did you finish the science assignment?"
        val actual = packages.entries.associate { (appKey, packageId) ->
            val queue = mockQueue()
            val rules = Mockito.mock(RuleRepository::class.java)
            Mockito.`when`(rules.socialMonitoringEnabled(appKey)).thenReturn(true)
            val context = Mockito.mock(Context::class.java)
            Mockito.`when`(context.filesDir).thenReturn(File(System.getProperty("java.io.tmpdir")))
            val capture = SocialCapture(rules, queue, realConsent(), context, Mockito.mock(com.familyshield.agent.data.AgentSettings::class.java), kotlinx.coroutines.Dispatchers.Unconfined)
            val root = if (appKey == "whatsapp") {
                chatTreeWithBothDirections()
            } else {
                node(null, "$packageId:id/root", children = listOf(
                    node("Alex", "$packageId:id/title"),
                    node(longBubble, "$packageId:id/message_text"),
                    node("new reply", "$packageId:id/message_text"),
                ))
            }

            fireResolvedForeground(
                capture,
                eventPackage = "com.google.android.inputmethod.latin",
                foregroundPackage = packageId,
                activeRoot = root,
                nowMs = System.currentTimeMillis(),
            )

            val scanCalls = enqueueInvocations(queue)
            val contextCalls = Mockito.mockingDetails(queue).invocations.count { it.method.name.startsWith("recordContextLine") }
            appKey to Triple(scanCalls.map { it.arguments[2] }, contextCalls, scanCalls.map { it.arguments[6] }.toSet())
        }
        val expected = packages.keys.associateWith { appKey ->
            val texts = if (appKey == "whatsapp") listOf("incoming line", "outgoing line") else listOf(longBubble, "new reply")
            Triple(texts, 0, setOf(true))
        }

        assertEquals(expected, actual)
    }

    @Test
    fun `IME foreground capture admits a valid root and refuses a foreign root unread`() {
        // Mutant: dropping the same-package guard after the early package return also fails the first assertion,
        // then traverses the foreign chat-shaped tree and emits an extra line.
        val (capture, queue) = liveCapture()
        fireResolvedForeground(
            capture,
            eventPackage = "com.google.android.inputmethod.latin",
            foregroundPackage = "com.whatsapp",
            activeRoot = chatTreeWithBothDirections(),
            nowMs = System.currentTimeMillis(),
        )
        val foreign = chatTree("foreign chat-shaped text").apply {
            Mockito.`when`(packageName).thenReturn("com.android.systemui")
        }
        fireResolvedForeground(
            capture,
            eventPackage = "com.google.android.inputmethod.latin",
            foregroundPackage = "com.whatsapp",
            activeRoot = foreign,
            activePackage = "com.android.systemui",
            nowMs = System.currentTimeMillis() + 2_000,
        )

        assertEquals(listOf("incoming line", "outgoing line"), enqueueInvocations(queue).map { it.arguments[2] })
        Mockito.verify(foreign, Mockito.never()).getChild(Mockito.anyInt())
    }

    @Test
    fun `an IME window state event captures without rotating the established chat key`() {
        // Mutant: advancing ConversationIdentity for the IME's package rotates the second line's key.
        val queue = mockQueue()
        val rules = Mockito.mock(RuleRepository::class.java)
        Mockito.`when`(rules.socialMonitoringEnabled("whatsapp")).thenReturn(true)
        val context = Mockito.mock(Context::class.java)
        Mockito.`when`(context.filesDir).thenReturn(File(System.getProperty("java.io.tmpdir")))
        val settings = Mockito.mock(com.familyshield.agent.data.AgentSettings::class.java)
        Mockito.`when`(settings.baseUrlSync()).thenReturn("https://api.staging.osratech.com")
        Mockito.`when`(settings.isManagedWhenAlreadyActiveSync()).thenReturn(true)
        Mockito.`when`(settings.mayCollectSync(Mockito.anyBoolean(), Mockito.anyBoolean())).thenReturn(true)
        Mockito.`when`(settings.pairingGenerationSync()).thenReturn("pairing-1")
        val pairedDecision = com.familyshield.agent.setup.PairingDecision(
            state = com.familyshield.agent.setup.PairingLifecycleState.PAIRED,
            canSignAndUpload = true,
            managed = com.familyshield.agent.setup.ManagedDecision.MANAGED,
            mayCollect = true,
            scanScopeDecision = com.familyshield.agent.setup.ScanScopeDecision.Value("child:dev"),
            collectScope = "child:dev",
        )
        kotlinx.coroutines.runBlocking {
            Mockito.`when`(settings.classifyPairingState(Mockito.any(), Mockito.any())).thenReturn(pairedDecision)
        }
        val capture = SocialCapture(rules, queue, realConsent(), context, settings, kotlinx.coroutines.Dispatchers.Unconfined)
        val lines = mutableListOf<StagedChatLine>()
        capture.setStagedChatLineSink(object : StagedChatLineSink {
            override fun onLine(line: StagedChatLine) { lines += line }
            override fun onScopeInvalidated(scope: ConversationScope) {}
        })
        fire(capture, "com.whatsapp", chatTree("first"), nowMs = 1_000)
        val firstKey = lines.single().scope.verifiedChatKey

        fireResolvedForeground(
            capture,
            eventPackage = "com.google.android.inputmethod.latin",
            foregroundPackage = "com.whatsapp",
            activeRoot = chatTree(listOf("first", "second")),
            nowMs = 4_000,
            eventType = android.view.accessibility.AccessibilityEvent.TYPE_WINDOW_STATE_CHANGED,
        )

        assertEquals(2, lines.size)
        assertEquals(firstKey, lines.last().scope.verifiedChatKey)
    }

    @Test
    fun `non-whatsapp same-app event falls back to event source when active root is null`() {
        // Mutant: dropping the same-app event.source fallback in nonWhatsAppRootProvider leaves the queue empty when rootInActiveWindow is null.
        val queue = mockQueue()
        val rules = Mockito.mock(RuleRepository::class.java)
        Mockito.`when`(rules.socialMonitoringEnabled("instagram")).thenReturn(true)
        val context = Mockito.mock(Context::class.java)
        Mockito.`when`(context.filesDir).thenReturn(File(System.getProperty("java.io.tmpdir")))
        val capture = SocialCapture(rules, queue, realConsent(), context, Mockito.mock(com.familyshield.agent.data.AgentSettings::class.java), kotlinx.coroutines.Dispatchers.Unconfined)
        val pkg = "com.instagram.android"
        val longBubble = "Hey, how was school today and did you finish the science assignment?"
        val source = node(null, "$pkg:id/root", children = listOf(
            node("Alex", "$pkg:id/title"),
            node(longBubble, "$pkg:id/message_text"),
            node("new reply", "$pkg:id/message_text"),
        )).apply { Mockito.`when`(packageName).thenReturn(pkg) }
        val event = Mockito.mock(android.view.accessibility.AccessibilityEvent::class.java).apply {
            Mockito.`when`(packageName).thenReturn(pkg)
            Mockito.`when`(eventType).thenReturn(android.view.accessibility.AccessibilityEvent.TYPE_WINDOW_CONTENT_CHANGED)
            Mockito.`when`(this.source).thenReturn(source)
        }

        capture.onAccessibilityEvent(event, rootProvider = { null }, nowMs = 1_000L, foregroundPackage = pkg)

        val calls = enqueueInvocations(queue).map { it.arguments }
        assertEquals(listOf("instagram", "instagram"), calls.map { it[0] })
        assertEquals(listOf(longBubble, "new reply"), calls.map { it[2] })
    }

    @Test
    fun `non-whatsapp same-app event recycles foreign active root unread and falls back to same-app event source`() {
        // Mutant: accepting a foreign active root reads SystemUI text; dropping the fallback drops Telegram capture when SystemUI holds active root.
        val queue = mockQueue()
        val rules = Mockito.mock(RuleRepository::class.java)
        Mockito.`when`(rules.socialMonitoringEnabled("telegram")).thenReturn(true)
        val context = Mockito.mock(Context::class.java)
        Mockito.`when`(context.filesDir).thenReturn(File(System.getProperty("java.io.tmpdir")))
        val capture = SocialCapture(rules, queue, realConsent(), context, Mockito.mock(com.familyshield.agent.data.AgentSettings::class.java), kotlinx.coroutines.Dispatchers.Unconfined)
        val pkg = "org.telegram.messenger"
        val longBubble = "Hey, how was school today and did you finish the science assignment?"
        val foreign = node(null, "com.android.systemui:id/root", children = listOf(
            node("SystemUI", "com.android.systemui:id/title"),
            node("private notification text should never be scanned", "com.android.systemui:id/message_text"),
        )).apply { Mockito.`when`(packageName).thenReturn("com.android.systemui") }
        val source = node(null, "$pkg:id/root", children = listOf(
            node("Alex", "$pkg:id/title"),
            node(longBubble, "$pkg:id/message_text"),
            node("new reply", "$pkg:id/message_text"),
        )).apply { Mockito.`when`(packageName).thenReturn(pkg) }
        val event = Mockito.mock(android.view.accessibility.AccessibilityEvent::class.java).apply {
            Mockito.`when`(packageName).thenReturn(pkg)
            Mockito.`when`(eventType).thenReturn(android.view.accessibility.AccessibilityEvent.TYPE_WINDOW_CONTENT_CHANGED)
            Mockito.`when`(this.source).thenReturn(source)
        }

        capture.onAccessibilityEvent(event, rootProvider = { foreign }, nowMs = 1_000L, foregroundPackage = pkg)

        val calls = enqueueInvocations(queue).map { it.arguments }
        assertEquals(listOf("telegram", "telegram"), calls.map { it[0] })
        assertEquals(listOf(longBubble, "new reply"), calls.map { it[2] })
        Mockito.verify(foreign, Mockito.never()).getChild(Mockito.anyInt())
        Mockito.verify(foreign).recycle()
    }

    @Test
    fun `non-whatsapp IME event with null active root refuses IME event source unread`() {
        // Mutant: omitting the event.packageName == pkg guard on fallback lets an IME event touch event.source when active root is null.
        val queue = mockQueue()
        val rules = Mockito.mock(RuleRepository::class.java)
        Mockito.`when`(rules.socialMonitoringEnabled("instagram")).thenReturn(true)
        val context = Mockito.mock(Context::class.java)
        Mockito.`when`(context.filesDir).thenReturn(File(System.getProperty("java.io.tmpdir")))
        val capture = SocialCapture(rules, queue, realConsent(), context, Mockito.mock(com.familyshield.agent.data.AgentSettings::class.java), kotlinx.coroutines.Dispatchers.Unconfined)
        val imePkg = "com.google.android.inputmethod.latin"
        val imeSource = node(null, "$imePkg:id/root", children = listOf(
            node("Keyboard", "$imePkg:id/title"),
            node("secret password typed into keyboard buffer", "$imePkg:id/message_text"),
        )).apply { Mockito.`when`(packageName).thenReturn(imePkg) }
        val event = Mockito.mock(android.view.accessibility.AccessibilityEvent::class.java).apply {
            Mockito.`when`(packageName).thenReturn(imePkg)
            Mockito.`when`(eventType).thenReturn(android.view.accessibility.AccessibilityEvent.TYPE_VIEW_TEXT_CHANGED)
            Mockito.`when`(this.source).thenReturn(imeSource)
        }

        capture.onAccessibilityEvent(event, rootProvider = { null }, nowMs = 1_000L, foregroundPackage = "com.instagram.android")

        assertEquals(0, enqueueInvocations(queue).size)
        Mockito.verify(event, Mockito.never()).source
        Mockito.verify(imeSource, Mockito.never()).getChild(Mockito.anyInt())
    }

    @Test
    fun `non-whatsapp IME event recycles foreign-package root unread with zero getChild calls`() {
        // Mutant (osra-security#107 Option A test a): dropping candidate.packageName == pkg traverses the foreign app tree.
        val queue = mockQueue()
        val rules = Mockito.mock(RuleRepository::class.java)
        Mockito.`when`(rules.socialMonitoringEnabled("instagram")).thenReturn(true)
        val context = Mockito.mock(Context::class.java)
        Mockito.`when`(context.filesDir).thenReturn(File(System.getProperty("java.io.tmpdir")))
        val capture = SocialCapture(rules, queue, realConsent(), context, Mockito.mock(com.familyshield.agent.data.AgentSettings::class.java), kotlinx.coroutines.Dispatchers.Unconfined)
        val imePkg = "com.google.android.inputmethod.latin"
        val imeSource = node(null, "$imePkg:id/root", children = listOf(
            node("Keyboard", "$imePkg:id/title"),
            node("ime text should never be scanned", "$imePkg:id/message_text"),
        )).apply { Mockito.`when`(packageName).thenReturn(imePkg) }
        val foreignRoot = node(null, "com.example.bank:id/root", children = listOf(
            node("Bank", "com.example.bank:id/title"),
            node("private bank account text should never be scanned", "com.example.bank:id/message_text"),
        )).apply { Mockito.`when`(packageName).thenReturn("com.example.bank") }
        val event = Mockito.mock(android.view.accessibility.AccessibilityEvent::class.java).apply {
            Mockito.`when`(packageName).thenReturn(imePkg)
            Mockito.`when`(eventType).thenReturn(android.view.accessibility.AccessibilityEvent.TYPE_VIEW_TEXT_CHANGED)
            Mockito.`when`(this.source).thenReturn(imeSource)
        }

        capture.onAccessibilityEvent(event, rootProvider = { foreignRoot }, nowMs = 1_000L, foregroundPackage = "com.instagram.android")

        assertEquals(0, enqueueInvocations(queue).size)
        Mockito.verify(foreignRoot, Mockito.never()).getChild(Mockito.anyInt())
        Mockito.verify(foreignRoot).recycle()
        Mockito.verify(event, Mockito.never()).source
        Mockito.verify(imeSource, Mockito.never()).getChild(Mockito.anyInt())
    }

    @Test
    fun `non-whatsapp IME event recycles OSRA-package root unread with zero getChild calls`() {
        // Mutant (osra-security#107 Option A test b): allowing own OSRA active root reads OSRA screen text under Instagram.
        val queue = mockQueue()
        val rules = Mockito.mock(RuleRepository::class.java)
        Mockito.`when`(rules.socialMonitoringEnabled("instagram")).thenReturn(true)
        val context = Mockito.mock(Context::class.java)
        Mockito.`when`(context.filesDir).thenReturn(File(System.getProperty("java.io.tmpdir")))
        val capture = SocialCapture(rules, queue, realConsent(), context, Mockito.mock(com.familyshield.agent.data.AgentSettings::class.java), kotlinx.coroutines.Dispatchers.Unconfined)
        val imePkg = "com.google.android.inputmethod.latin"
        val imeSource = node(null, "$imePkg:id/root").apply { Mockito.`when`(packageName).thenReturn(imePkg) }
        val osraRoot = node(null, "com.osratech.child.full:id/root", children = listOf(
            node("OSRA", "com.osratech.child.full:id/title"),
            node("private OSRA overlay text should never be scanned", "com.osratech.child.full:id/message_text"),
        )).apply { Mockito.`when`(packageName).thenReturn("com.osratech.child.full") }
        val event = Mockito.mock(android.view.accessibility.AccessibilityEvent::class.java).apply {
            Mockito.`when`(packageName).thenReturn(imePkg)
            Mockito.`when`(eventType).thenReturn(android.view.accessibility.AccessibilityEvent.TYPE_VIEW_TEXT_CHANGED)
            Mockito.`when`(this.source).thenReturn(imeSource)
        }

        capture.onAccessibilityEvent(event, rootProvider = { osraRoot }, nowMs = 1_000L, foregroundPackage = "com.instagram.android")

        assertEquals(0, enqueueInvocations(queue).size)
        Mockito.verify(osraRoot, Mockito.never()).getChild(Mockito.anyInt())
        Mockito.verify(osraRoot).recycle()
        Mockito.verify(event, Mockito.never()).source
        Mockito.verify(imeSource, Mockito.never()).getChild(Mockito.anyInt())
    }

    @Test
    fun `non-whatsapp IME event recycles SystemUI root unread with zero getChild calls`() {
        // Mutant (osra-security#107 Option A test c): allowing SystemUI active root reads notification shade text under Telegram.
        val queue = mockQueue()
        val rules = Mockito.mock(RuleRepository::class.java)
        Mockito.`when`(rules.socialMonitoringEnabled("telegram")).thenReturn(true)
        val context = Mockito.mock(Context::class.java)
        Mockito.`when`(context.filesDir).thenReturn(File(System.getProperty("java.io.tmpdir")))
        val capture = SocialCapture(rules, queue, realConsent(), context, Mockito.mock(com.familyshield.agent.data.AgentSettings::class.java), kotlinx.coroutines.Dispatchers.Unconfined)
        val imePkg = "com.google.android.inputmethod.latin"
        val imeSource = node(null, "$imePkg:id/root").apply { Mockito.`when`(packageName).thenReturn(imePkg) }
        val sysUiRoot = node(null, "com.android.systemui:id/root", children = listOf(
            node("SystemUI", "com.android.systemui:id/title"),
            node("private notification shade text should never be scanned", "com.android.systemui:id/message_text"),
        )).apply { Mockito.`when`(packageName).thenReturn("com.android.systemui") }
        val event = Mockito.mock(android.view.accessibility.AccessibilityEvent::class.java).apply {
            Mockito.`when`(packageName).thenReturn(imePkg)
            Mockito.`when`(eventType).thenReturn(android.view.accessibility.AccessibilityEvent.TYPE_VIEW_TEXT_CHANGED)
            Mockito.`when`(this.source).thenReturn(imeSource)
        }

        capture.onAccessibilityEvent(event, rootProvider = { sysUiRoot }, nowMs = 1_000L, foregroundPackage = "org.telegram.messenger")

        assertEquals(0, enqueueInvocations(queue).size)
        Mockito.verify(sysUiRoot, Mockito.never()).getChild(Mockito.anyInt())
        Mockito.verify(sysUiRoot).recycle()
        Mockito.verify(event, Mockito.never()).source
        Mockito.verify(imeSource, Mockito.never()).getChild(Mockito.anyInt())
    }

    @Test
    fun `non-whatsapp IME event reads nothing when consent is paused or app monitoring is disabled`() {
        // Mutant (osra-security#107 Option A test d): reading active root before checking consent.isPaused() or socialMonitoringEnabled() leaks text.
        val pkg = "com.instagram.android"
        val imePkg = "com.google.android.inputmethod.latin"
        val longBubble = "Hey, how was school today and did you finish the science assignment?"

        // Case 1: consent paused
        val pausedQueue = mockQueue()
        val enabledRules = Mockito.mock(RuleRepository::class.java)
        Mockito.`when`(enabledRules.socialMonitoringEnabled("instagram")).thenReturn(true)
        val pausedConsent = Mockito.mock(ConsentState::class.java)
        Mockito.`when`(pausedConsent.isPaused()).thenReturn(true)
        val context = Mockito.mock(Context::class.java)
        Mockito.`when`(context.filesDir).thenReturn(File(System.getProperty("java.io.tmpdir")))
        val pausedCapture = SocialCapture(enabledRules, pausedQueue, pausedConsent, context, Mockito.mock(com.familyshield.agent.data.AgentSettings::class.java), kotlinx.coroutines.Dispatchers.Unconfined)
        val pausedRoot = node(null, "$pkg:id/root", children = listOf(
            node("Alex", "$pkg:id/title"),
            node(longBubble, "$pkg:id/message_text"),
        )).apply { Mockito.`when`(packageName).thenReturn(pkg) }
        val imeEvent = Mockito.mock(android.view.accessibility.AccessibilityEvent::class.java).apply {
            Mockito.`when`(packageName).thenReturn(imePkg)
            Mockito.`when`(eventType).thenReturn(android.view.accessibility.AccessibilityEvent.TYPE_VIEW_TEXT_CHANGED)
        }
        var pausedProviderCalls = 0
        pausedCapture.onAccessibilityEvent(imeEvent, rootProvider = { pausedProviderCalls++; pausedRoot }, nowMs = 1_000L, foregroundPackage = pkg)
        assertEquals(0, enqueueInvocations(pausedQueue).size)
        assertEquals(0, pausedProviderCalls)
        Mockito.verify(pausedRoot, Mockito.never()).getChild(Mockito.anyInt())

        // Case 2: app monitoring disabled for child
        val disabledQueue = mockQueue()
        val disabledRules = Mockito.mock(RuleRepository::class.java)
        Mockito.`when`(disabledRules.socialMonitoringEnabled("instagram")).thenReturn(false)
        val disabledCapture = SocialCapture(disabledRules, disabledQueue, realConsent(), context, Mockito.mock(com.familyshield.agent.data.AgentSettings::class.java), kotlinx.coroutines.Dispatchers.Unconfined)
        val disabledRoot = node(null, "$pkg:id/root", children = listOf(
            node("Alex", "$pkg:id/title"),
            node(longBubble, "$pkg:id/message_text"),
        )).apply { Mockito.`when`(packageName).thenReturn(pkg) }
        var disabledProviderCalls = 0
        disabledCapture.onAccessibilityEvent(imeEvent, rootProvider = { disabledProviderCalls++; disabledRoot }, nowMs = 1_000L, foregroundPackage = pkg)
        assertEquals(0, enqueueInvocations(disabledQueue).size)
        assertEquals(0, disabledProviderCalls)
        Mockito.verify(disabledRoot, Mockito.never()).getChild(Mockito.anyInt())
        Mockito.verify(imeEvent, Mockito.never()).source
    }

    @Test
    fun `non-whatsapp IME event reads matching-package active root and leaves IME source unread`() {
        // Mutant (osra-security#107 Option A test e): reverting non-WhatsApp to event.source only drops IME-event captures for the other 13 apps.
        val queue = mockQueue()
        val rules = Mockito.mock(RuleRepository::class.java)
        Mockito.`when`(rules.socialMonitoringEnabled("instagram")).thenReturn(true)
        val context = Mockito.mock(Context::class.java)
        Mockito.`when`(context.filesDir).thenReturn(File(System.getProperty("java.io.tmpdir")))
        val capture = SocialCapture(rules, queue, realConsent(), context, Mockito.mock(com.familyshield.agent.data.AgentSettings::class.java), kotlinx.coroutines.Dispatchers.Unconfined)
        val pkg = "com.instagram.android"
        val imePkg = "com.google.android.inputmethod.latin"
        val longBubble = "Hey, how was school today and did you finish the science assignment?"
        val imeSource = node(null, "$imePkg:id/root", children = listOf(
            node("Keyboard", "$imePkg:id/title"),
            node("keyboard text should never be scanned", "$imePkg:id/message_text"),
        )).apply { Mockito.`when`(packageName).thenReturn(imePkg) }
        val matchingRoot = node(null, "$pkg:id/root", children = listOf(
            node("Alex", "$pkg:id/title"),
            node(longBubble, "$pkg:id/message_text"),
            node("new reply", "$pkg:id/message_text"),
        )).apply { Mockito.`when`(packageName).thenReturn(pkg) }
        val event = Mockito.mock(android.view.accessibility.AccessibilityEvent::class.java).apply {
            Mockito.`when`(packageName).thenReturn(imePkg)
            Mockito.`when`(eventType).thenReturn(android.view.accessibility.AccessibilityEvent.TYPE_VIEW_TEXT_CHANGED)
            Mockito.`when`(this.source).thenReturn(imeSource)
        }

        capture.onAccessibilityEvent(event, rootProvider = { matchingRoot }, nowMs = 1_000L, foregroundPackage = pkg)

        val calls = enqueueInvocations(queue).map { it.arguments }
        assertEquals(listOf("instagram", "instagram"), calls.map { it[0] })
        assertEquals(listOf(longBubble, "new reply"), calls.map { it[2] })
        Mockito.verify(matchingRoot).recycle()
        Mockito.verify(event, Mockito.never()).source
        Mockito.verify(imeSource, Mockito.never()).getChild(Mockito.anyInt())
    }

    @Test
    fun `non-whatsapp SystemUI event with null active root refuses SystemUI event source unread`() {
        // Mutant (osra-security#107 Option A rule 2): omitting event.packageName == pkg fallback guard reads SystemUI source when active root is null.
        val queue = mockQueue()
        val rules = Mockito.mock(RuleRepository::class.java)
        Mockito.`when`(rules.socialMonitoringEnabled("instagram")).thenReturn(true)
        val context = Mockito.mock(Context::class.java)
        Mockito.`when`(context.filesDir).thenReturn(File(System.getProperty("java.io.tmpdir")))
        val capture = SocialCapture(rules, queue, realConsent(), context, Mockito.mock(com.familyshield.agent.data.AgentSettings::class.java), kotlinx.coroutines.Dispatchers.Unconfined)
        val sysUiPkg = "com.android.systemui"
        val sysUiSource = node(null, "$sysUiPkg:id/root", children = listOf(
            node("SystemUI", "$sysUiPkg:id/title"),
            node("private notification shade text should never be scanned", "$sysUiPkg:id/message_text"),
        )).apply { Mockito.`when`(packageName).thenReturn(sysUiPkg) }
        val event = Mockito.mock(android.view.accessibility.AccessibilityEvent::class.java).apply {
            Mockito.`when`(packageName).thenReturn(sysUiPkg)
            Mockito.`when`(eventType).thenReturn(android.view.accessibility.AccessibilityEvent.TYPE_WINDOW_CONTENT_CHANGED)
            Mockito.`when`(this.source).thenReturn(sysUiSource)
        }

        capture.onAccessibilityEvent(event, rootProvider = { null }, nowMs = 1_000L, foregroundPackage = "com.instagram.android")

        assertEquals(0, enqueueInvocations(queue).size)
        Mockito.verify(event, Mockito.never()).source
        Mockito.verify(sysUiSource, Mockito.never()).getChild(Mockito.anyInt())
    }

    private fun realConsent(): ConsentState {
        val settings = Mockito.mock(com.familyshield.agent.data.AgentSettings::class.java)
        val context = Mockito.mock(Context::class.java)
        val prefs = Mockito.mock(android.content.SharedPreferences::class.java)
        Mockito.`when`(prefs.contains(Mockito.anyString())).thenReturn(false)
        Mockito.`when`(context.getSharedPreferences(Mockito.anyString(), Mockito.anyInt())).thenReturn(prefs)
        return ConsentState(settings, context)
    }

    @Test
    fun `production entry point captures business package with business resource ids`() {
        val queue = mockQueue()
        val rules = Mockito.mock(RuleRepository::class.java)
        Mockito.`when`(rules.socialMonitoringEnabled("whatsapp")).thenReturn(true)
        val context = Mockito.mock(Context::class.java)
        Mockito.`when`(context.filesDir).thenReturn(File(System.getProperty("java.io.tmpdir")))
        val capture = SocialCapture(rules, queue, realConsent(), context, Mockito.mock(com.familyshield.agent.data.AgentSettings::class.java), kotlinx.coroutines.Dispatchers.Unconfined)
        val root = node(null, "com.whatsapp.w4b:id/conversation_text_row", children = listOf(
            node("Alex", "com.whatsapp.w4b:id/conversation_contact_name"),
            node("business bubble", "com.whatsapp.w4b:id/message_text"),
        ))

        fire(capture, "com.whatsapp.w4b", root)

        val invocation = enqueueInvocations(queue).single()
        val args = invocation.arguments
        assertEquals("whatsapp", args[0])
        assertEquals("Alex", args[1])
        assertEquals("business bubble", args[2])
    }

    @Test
    fun `facebook screen text reaches the queue as facebook`() {
        // #1358: the accessibility path is the other capture witness. A Facebook screen maps to the
        // "facebook" key and its visible text becomes a scan, so the app is monitored on both paths.
        val queue = mockQueue()
        val rules = Mockito.mock(RuleRepository::class.java)
        Mockito.`when`(rules.socialMonitoringEnabled("facebook")).thenReturn(true)
        val context = Mockito.mock(Context::class.java)
        Mockito.`when`(context.filesDir).thenReturn(File(System.getProperty("java.io.tmpdir")))
        val capture = SocialCapture(
            rules, queue, realConsent(), context,
            Mockito.mock(com.familyshield.agent.data.AgentSettings::class.java),
            kotlinx.coroutines.Dispatchers.Unconfined,
        )
        val root = node(null, "com.facebook.katana:id/root", children = listOf(
            node("Sara", "com.facebook.katana:id/title"),
            node(null, "com.facebook.katana:id/message_list", scrollable = true, children = listOf(
                node("are you coming on friday?", "com.facebook.katana:id/message_text"),
            )),
        ))

        fire(capture, "com.facebook.katana", root)

        val args = enqueueInvocations(queue).single().arguments
        assertEquals("facebook", args[0])
        assertEquals("Sara", args[1])
        assertEquals("are you coming on friday?", args[2])
    }

    private fun assertNewerShortReplyAndOlderLongBubble(fixture: (String) -> AccessibilityNodeInfo) {
        // #958 + the all-apps rule: WhatsApp has its own open-chat path; the other thirteen share this one.
        val packages = mapOf(
            "instagram" to "com.instagram.android",
            "tiktok" to "com.zhiliaoapp.musically",
            "snapchat" to "com.snapchat.android",
            "twitter" to "com.twitter.android",
            "discord" to "com.discord",
            "roblox" to "com.roblox.client",
            "line" to "jp.naver.line.android",
            "youtube" to "com.google.android.youtube",
            "telegram" to "org.telegram.messenger",
            "reddit" to "com.reddit.frontpage",
            "messenger" to "com.facebook.orca",
            "facebook" to "com.facebook.katana",
            "facebook_lite" to "com.facebook.lite",
        )
        assertEquals(MonitoredApps.APP_KEYS - "whatsapp", packages.keys)
        val longBubble = "Hey, how was school today and did you finish the science assignment?"
        for ((appKey, packageId) in packages) {
            val queue = mockQueue()
            val rules = Mockito.mock(RuleRepository::class.java)
            Mockito.`when`(rules.socialMonitoringEnabled(appKey)).thenReturn(true)
            val context = Mockito.mock(Context::class.java)
            Mockito.`when`(context.filesDir).thenReturn(File(System.getProperty("java.io.tmpdir")))
            val capture = SocialCapture(
                rules, queue, realConsent(), context,
                Mockito.mock(com.familyshield.agent.data.AgentSettings::class.java),
                kotlinx.coroutines.Dispatchers.Unconfined,
            )

            fire(capture, packageId, fixture(packageId))

            val calls = enqueueInvocations(queue).map { it.arguments }
            assertEquals(appKey, listOf(appKey, appKey), calls.map { it[0] })
            assertEquals(appKey, listOf("Alex", "Alex"), calls.map { it[1] })
            assertEquals(appKey, listOf(longBubble, "hey i got weed after school"), calls.map { it[2] })
        }
    }

    private fun original958Tree(packageId: String): AccessibilityNodeInfo = node(null, "$packageId:id/root", children = listOf(
        node("Alex", "$packageId:id/title"),
        node("Hey, how was school today and did you finish the science assignment?", "$packageId:id/message_text"),
        node("hey i got weed after school", "$packageId:id/message_text"),
        node("draft text", "$packageId:id/compose", className = "android.widget.EditText", editable = true),
    ))

    private fun scrolling958Tree(packageId: String): AccessibilityNodeInfo = node(null, "$packageId:id/root", children = listOf(
        node("Alex", "$packageId:id/title"),
        node(null, "$packageId:id/message_list", scrollable = true, children = listOf(
            node("Hey, how was school today and did you finish the science assignment?", "$packageId:id/message_text"),
            node("hey i got weed after school", "$packageId:id/message_text"),
        )),
        node("draft text", "$packageId:id/compose", className = "android.widget.EditText", editable = true),
    ))

    @Test
    fun `every non-whatsapp monitored app scans the newer short reply as well as the older long bubble`() {
        // osra#2547 (Codex osra-security#260): this original fixture and its assertions are unchanged and
        // pass under the DEFAULT configuration — its message_text rows are message-shaped list evidence,
        // so the form check never reads this tree as a form. The scrollable-list variant below is additional.
        assertNewerShortReplyAndOlderLongBubble(::original958Tree)
    }

    @Test
    fun `the same all-apps row holds with the form check on when the chat models its scrollable list`() {
        assertNewerShortReplyAndOlderLongBubble(::scrolling958Tree)
    }

    @Test
    fun `consent withdrawal clears capture state before any subsequent chat event`() {
        val queue = mockQueue()
        val rules = Mockito.mock(RuleRepository::class.java)
        Mockito.`when`(rules.socialMonitoringEnabled("whatsapp")).thenReturn(true)
        val context = Mockito.mock(Context::class.java)
        Mockito.`when`(context.filesDir).thenReturn(File(System.getProperty("java.io.tmpdir")))
        val consent = realConsent()
        val capture = SocialCapture(rules, queue, consent, context, Mockito.mock(com.familyshield.agent.data.AgentSettings::class.java), kotlinx.coroutines.Dispatchers.Unconfined)
        fire(capture, "com.whatsapp", node(null, "com.whatsapp:id/conversation_text_row", children = listOf(
            node("Alex", "com.whatsapp:id/conversation_contact_name"),
            node("repeat", "com.whatsapp:id/message_text"),
        )))

        Mockito.mockStatic(android.util.Log::class.java).use { ignored ->
            consent.onCommand(com.familyshield.agent.data.ConsentPolicy.COMMAND_REVOKED)
            consent.onCommand(com.familyshield.agent.data.ConsentPolicy.COMMAND_GRANTED)
        }
        val secondRoot = node(null, "com.whatsapp:id/conversation_text_row", children = listOf(
            node("Alex", "com.whatsapp:id/conversation_contact_name"),
            node("repeat", "com.whatsapp:id/message_text"),
        ))
        fire(capture, "com.whatsapp", secondRoot, 3_000L)

        assertEquals(2, enqueueInvocations(queue).size)
    }

    @Test
    fun `consent withdrawal during admission clears state before the next capture`() {
        val queue = mockQueue()
        val rules = Mockito.mock(RuleRepository::class.java)
        Mockito.`when`(rules.socialMonitoringEnabled("whatsapp")).thenReturn(true)
        val context = Mockito.mock(Context::class.java)
        val consent = realConsent()
        val capture = SocialCapture(rules, queue, consent, context, Mockito.mock(com.familyshield.agent.data.AgentSettings::class.java), kotlinx.coroutines.Dispatchers.Unconfined)
        val entered = java.util.concurrent.CountDownLatch(1)
        val release = java.util.concurrent.CountDownLatch(1)
        Mockito.doAnswer {
            entered.countDown()
            release.await(5, java.util.concurrent.TimeUnit.SECONDS)
            File(System.getProperty("java.io.tmpdir"))
        }.`when`(context).filesDir
        val root = node(null, "com.whatsapp:id/conversation_text_row", children = listOf(
            node("Alex", "com.whatsapp:id/conversation_contact_name"),
            node("repeat", "com.whatsapp:id/message_text"),
        ))

        Mockito.mockStatic(android.util.Log::class.java).use { ignored ->
            val first = Thread { fire(capture, "com.whatsapp", root) }
            first.start()
            assertTrue(entered.await(5, java.util.concurrent.TimeUnit.SECONDS))
            val releaser = Thread {
                while (!consent.isPaused()) Thread.sleep(1)
                release.countDown()
            }
            releaser.start()
            consent.onCommand(com.familyshield.agent.data.ConsentPolicy.COMMAND_REVOKED)
            first.join(5_000)
            releaser.join(5_000)
            assertTrue(!first.isAlive)
            assertTrue(!releaser.isAlive)
            consent.onCommand(com.familyshield.agent.data.ConsentPolicy.COMMAND_GRANTED)
            fire(capture, "com.whatsapp", root, 3_000L)
        }

        assertEquals(2, enqueueInvocations(queue).size)
    }

    @Test
    fun `app opt out during admission clears state before the next capture`() {
        val queue = mockQueue()
        val rules = Mockito.mock(RuleRepository::class.java)
        val enabled = java.util.concurrent.atomic.AtomicBoolean(true)
        Mockito.`when`(rules.socialMonitoringEnabled("whatsapp")).thenAnswer { enabled.get() }
        var appliedListener: (() -> Unit)? = null
        Mockito.doAnswer { invocation ->
            appliedListener = invocation.arguments[0] as () -> Unit
            null
        }.`when`(rules).addRulesAppliedListener(Mockito.any<() -> Unit>() ?: {})
        val context = Mockito.mock(Context::class.java)
        val capture = SocialCapture(rules, queue, realConsent(), context, Mockito.mock(com.familyshield.agent.data.AgentSettings::class.java), kotlinx.coroutines.Dispatchers.Unconfined)
        val entered = java.util.concurrent.CountDownLatch(1)
        val release = java.util.concurrent.CountDownLatch(1)
        Mockito.doAnswer {
            entered.countDown()
            release.await(5, java.util.concurrent.TimeUnit.SECONDS)
            File(System.getProperty("java.io.tmpdir"))
        }.`when`(context).filesDir
        val root = node(null, "com.whatsapp:id/conversation_text_row", children = listOf(
            node("Alex", "com.whatsapp:id/conversation_contact_name"),
            node("repeat", "com.whatsapp:id/message_text"),
        ))

        val first = Thread { fire(capture, "com.whatsapp", root) }
        first.start()
        assertTrue(entered.await(5, java.util.concurrent.TimeUnit.SECONDS))
        val releaser = Thread {
            while (enabled.get()) Thread.sleep(1)
            release.countDown()
        }
        releaser.start()
        enabled.set(false)
        appliedListener!!()
        first.join(5_000)
        releaser.join(5_000)
        assertTrue(!first.isAlive)
        assertTrue(!releaser.isAlive)
        enabled.set(true)
        fire(capture, "com.whatsapp", root, 3_000L)

        assertEquals(2, enqueueInvocations(queue).size)
    }

    @Test
    fun `app opt out clears capture state before any subsequent chat event`() {
        val tracker = ConversationCapturePolicy.SeenTracker()
        tracker.newCaptures("whatsapp", listOf(
            ConversationCapturePolicy.VisibleNode("Alex", "com.whatsapp:id/conversation_contact_name", "android.widget.TextView", false, false),
            ConversationCapturePolicy.VisibleNode(null, "com.whatsapp:id/conversation_text_row", "android.widget.FrameLayout", false, false),
            ConversationCapturePolicy.VisibleNode("repeat", "com.whatsapp:id/message_text", "android.widget.TextView", false, false, "com.whatsapp:id/conversation_text_row"),
        ))

        tracker.retainOnly { false }

        assertEquals(0, tracker.trackedConversations)
        assertEquals(1, tracker.newCaptures("whatsapp", listOf(
            ConversationCapturePolicy.VisibleNode("Alex", "com.whatsapp:id/conversation_contact_name", "android.widget.TextView", false, false),
            ConversationCapturePolicy.VisibleNode(null, "com.whatsapp:id/conversation_text_row", "android.widget.FrameLayout", false, false),
            ConversationCapturePolicy.VisibleNode("repeat", "com.whatsapp:id/message_text", "android.widget.TextView", false, false, "com.whatsapp:id/conversation_text_row"),
        )).size)
        val source = File("src/main/java/com/familyshield/agent/social/SocialCapture.kt").readText()
        assertTrue(source.contains("addRulesAppliedListener"))
        assertTrue(source.contains("retainOnly"))
        val repository = File("src/main/java/com/familyshield/agent/data/RuleRepository.kt").readText()
        val applied = repository.indexOf("cached = updated")
        val immediate = repository.indexOf("rulesAppliedListeners.forEach")
        val categoryPack = repository.indexOf("blocklist.refresh(updated.webFilter.blockedCategories)")
        val persisted = repository.indexOf("rulesChangedListeners.forEach")
        assertTrue(applied in 0 until immediate)
        assertTrue(immediate < categoryPack)
        assertTrue(categoryPack < persisted)
    }

    @Test
    fun `paused service path clears occurrence state without another chat event`() {
        val source = File("src/main/java/com/familyshield/agent/services/AccessibilityMonitorService.kt").readText()
        val pausedBlock = source.substringAfter("if (consentState.isPaused()) {", "")

        assertTrue(pausedBlock.contains("social.onMonitoringPaused()"))
        assertTrue(pausedBlock.indexOf("social.onMonitoringPaused()") < pausedBlock.indexOf("return"))
    }

    @Test
    fun `real collection preserves the measured outer row and textless status`() {
        fun messageRow(text: String, outgoing: Boolean): AccessibilityNodeInfo {
            val date = node(null, "com.whatsapp:id/date_wrapper", children = listOfNotNull(
                node("18:42", "com.whatsapp:id/date"),
                if (outgoing) node(null, "com.whatsapp:id/status", "android.widget.ImageView") else null,
            ))
            val textRow = node(null, "com.whatsapp:id/conversation_text_row", children = listOf(
                node(
                    text,
                    "com.whatsapp:id/message_text",
                    boundsLeft = if (outgoing) 540 else 40,
                    boundsRight = if (outgoing) 960 else 460,
                ),
                date,
            ))
            val main = node(null, "com.whatsapp:id/main_layout", children = listOf(textRow))
            return node(
                null,
                "com.whatsapp:id/conversation_row_text",
                children = listOf(main),
                boundsLeft = 0,
                boundsRight = 1000,
            )
        }
        val root = node(null, "com.whatsapp:id/root", children = listOf(
            node("Peer", "com.whatsapp:id/conversation_contact_name"),
            messageRow("received", outgoing = false),
            messageRow("sent", outgoing = true),
        ), boundsLeft = 0, boundsRight = 1000)
        val out = mutableListOf<ConversationCapturePolicy.VisibleNode>()

        capture().collectVisibleText(root, StringBuilder(), out)
        val parsed = ConversationCapturePolicy.parse(out, containerLeft = 0, containerRight = 1000)

        assertEquals(listOf("received", "sent"), parsed?.messages)
        assertEquals(listOf(Direction.INBOUND, Direction.OUTBOUND), parsed?.directions)
    }

    @Test
    fun `stable saved chat stages a keyed line and queues a certain scan`() {
        val queue = mockQueue()
        val rules = Mockito.mock(RuleRepository::class.java)
        Mockito.`when`(rules.socialMonitoringEnabled("whatsapp")).thenReturn(true)
        val context = Mockito.mock(Context::class.java)
        Mockito.`when`(context.filesDir).thenReturn(File(System.getProperty("java.io.tmpdir")))
        val settings = Mockito.mock(com.familyshield.agent.data.AgentSettings::class.java)
        Mockito.`when`(settings.baseUrlSync()).thenReturn("https://api.staging.osratech.com")
        Mockito.`when`(settings.isManagedWhenAlreadyActiveSync()).thenReturn(true)
        Mockito.`when`(settings.mayCollectSync(Mockito.anyBoolean(), Mockito.anyBoolean())).thenReturn(true)
        Mockito.`when`(settings.pairingGenerationSync()).thenReturn("pairing-1")
        val pairedDecision = com.familyshield.agent.setup.PairingDecision(
            state = com.familyshield.agent.setup.PairingLifecycleState.PAIRED,
            canSignAndUpload = true,
            managed = com.familyshield.agent.setup.ManagedDecision.MANAGED,
            mayCollect = true,
            scanScopeDecision = com.familyshield.agent.setup.ScanScopeDecision.Value("child:dev"),
            collectScope = "child:dev",
        )
        kotlinx.coroutines.runBlocking {
            Mockito.`when`(settings.classifyPairingState(Mockito.any(), Mockito.any())).thenReturn(pairedDecision)
        }
        val capture = SocialCapture(rules, queue, realConsent(), context, settings, kotlinx.coroutines.Dispatchers.Unconfined)
        val lines = mutableListOf<StagedChatLine>()
        capture.setStagedChatLineSink(object : StagedChatLineSink {
            override fun onLine(line: StagedChatLine) { lines += line }
            override fun onScopeInvalidated(scope: ConversationScope) {}
        })
        val header = node("Saved Peer", "com.whatsapp:id/conversation_contact_name")
        val date = node(null, "com.whatsapp:id/date_wrapper", children = listOf(node("18:42", "com.whatsapp:id/date")))
        val textRow = node(null, "com.whatsapp:id/conversation_text_row", children = listOf(
            node("hello", "com.whatsapp:id/message_text", boundsLeft = 40, boundsRight = 460), date,
        ))
        val main = node(null, "com.whatsapp:id/main_layout", children = listOf(textRow))
        val outer = node(null, "com.whatsapp:id/conversation_row_text", children = listOf(main), boundsLeft = 0, boundsRight = 1000)
        val root = node(null, "com.whatsapp:id/root", children = listOf(header, outer))
        Mockito.`when`(root.findAccessibilityNodeInfosByViewId("com.whatsapp:id/conversation_contact_name"))
            .thenReturn(listOf(header))

        fire(capture, "com.whatsapp", root)

        val args = enqueueInvocations(queue).single().arguments
        assertEquals(false, args[6])
        assertEquals(1, lines.size)
        // osra-security#148: a single row with no status tick and no WhatsApp layout anchor stays UNKNOWN
        // (never guesses LTR from OSRA's app locale) while still scanning and staging with verified chat key.
        assertEquals(Direction.UNKNOWN, lines.single().direction)
        assertEquals(22, lines.single().scope.verifiedChatKey.length)
        assertTrue(!lines.single().scope.verifiedChatKey.contains("Saved Peer"))
    }

    /**
     * Flip4, WhatsApp 2.26.47.82, child build 1517 (5 Dec 2026): `main_layout`, `conversation_text_row` and
     * `date_wrapper` are not important for accessibility, and the service does not request unimportant views.
     * The tree it receives is list row -> message_text / date / status, with no wrapper node at all. Shape
     * taken from `uiautomator dump --compressed` on the device; the texts here are synthetic.
     */
    @Test
    fun `open chat is captured when WhatsApp hides the bubble wrapper from accessibility`() {
        val queue = mockQueue()
        val rules = Mockito.mock(RuleRepository::class.java)
        Mockito.`when`(rules.socialMonitoringEnabled("whatsapp")).thenReturn(true)
        val context = Mockito.mock(Context::class.java)
        Mockito.`when`(context.filesDir).thenReturn(File(System.getProperty("java.io.tmpdir")))
        val settings = Mockito.mock(com.familyshield.agent.data.AgentSettings::class.java)
        Mockito.`when`(settings.baseUrlSync()).thenReturn("https://api.staging.osratech.com")
        Mockito.`when`(settings.isManagedWhenAlreadyActiveSync()).thenReturn(true)
        Mockito.`when`(settings.mayCollectSync(Mockito.anyBoolean(), Mockito.anyBoolean())).thenReturn(true)
        Mockito.`when`(settings.pairingGenerationSync()).thenReturn("pairing-1")
        val pairedDecision = com.familyshield.agent.setup.PairingDecision(
            state = com.familyshield.agent.setup.PairingLifecycleState.PAIRED,
            canSignAndUpload = true,
            managed = com.familyshield.agent.setup.ManagedDecision.MANAGED,
            mayCollect = true,
            scanScopeDecision = com.familyshield.agent.setup.ScanScopeDecision.Value("child:dev"),
            collectScope = "child:dev",
        )
        kotlinx.coroutines.runBlocking {
            Mockito.`when`(settings.classifyPairingState(Mockito.any(), Mockito.any())).thenReturn(pairedDecision)
        }
        val capture = SocialCapture(rules, queue, realConsent(), context, settings, kotlinx.coroutines.Dispatchers.Unconfined)
        val lines = mutableListOf<StagedChatLine>()
        capture.setStagedChatLineSink(object : StagedChatLineSink {
            override fun onLine(line: StagedChatLine) { lines += line }
            override fun onScopeInvalidated(scope: ConversationScope) {}
        })
        val header = node("Saved Peer", "com.whatsapp:id/conversation_contact_name")
        val received = node(null, "com.whatsapp:id/conversation_row_text", children = listOf(
            node("received line", "com.whatsapp:id/message_text", boundsLeft = 40, boundsRight = 460),
            node("14:00", "com.whatsapp:id/date"),
        ), boundsLeft = 0, boundsRight = 1000)
        val sent = node(null, "com.whatsapp:id/conversation_row_text", children = listOf(
            node("sent line", "com.whatsapp:id/message_text", boundsLeft = 540, boundsRight = 960),
            node("14:00", "com.whatsapp:id/date"),
            node(null, "com.whatsapp:id/status", className = "android.widget.ImageView"),
        ), boundsLeft = 0, boundsRight = 1000)
        val list = node(null, "android:id/list", className = "android.widget.ListView", children = listOf(received, sent))
        val root = node(null, "com.whatsapp:id/root", children = listOf(header, list))
        Mockito.`when`(root.findAccessibilityNodeInfosByViewId("com.whatsapp:id/conversation_contact_name"))
            .thenReturn(listOf(header))

        fire(capture, "com.whatsapp", root)

        assertEquals(listOf("received line", "sent line"), enqueueInvocations(queue).map { it.arguments[2] })
        assertEquals(listOf(Direction.INBOUND, Direction.OUTBOUND), lines.map { it.direction })
    }

    @Test
    fun `message text outside a conversation row is still never read`() {
        val stray = ConversationCapturePolicy.VisibleNode(
            "not a chat bubble", "com.whatsapp:id/message_text", "android.widget.TextView", false, false,
            parentViewIdResourceName = "com.whatsapp:id/status_playback_text",
        )
        assertEquals(null, ConversationCapturePolicy.parse(listOf(stray)))
    }

    @Test
    fun `changing header still queues uncertain scan without a staged line`() {
        val queue = mockQueue()
        val rules = Mockito.mock(RuleRepository::class.java)
        Mockito.`when`(rules.socialMonitoringEnabled("whatsapp")).thenReturn(true)
        val context = Mockito.mock(Context::class.java)
        Mockito.`when`(context.filesDir).thenReturn(File(System.getProperty("java.io.tmpdir")))
        val settings = Mockito.mock(com.familyshield.agent.data.AgentSettings::class.java)
        Mockito.`when`(settings.baseUrlSync()).thenReturn("https://api.staging.osratech.com")
        Mockito.`when`(settings.isManagedWhenAlreadyActiveSync()).thenReturn(true)
        Mockito.`when`(settings.mayCollectSync(Mockito.anyBoolean(), Mockito.anyBoolean())).thenReturn(true)
        Mockito.`when`(settings.pairingGenerationSync()).thenReturn("pairing-1")
        val pairedDecision = com.familyshield.agent.setup.PairingDecision(
            state = com.familyshield.agent.setup.PairingLifecycleState.PAIRED,
            canSignAndUpload = true,
            managed = com.familyshield.agent.setup.ManagedDecision.MANAGED,
            mayCollect = true,
            scanScopeDecision = com.familyshield.agent.setup.ScanScopeDecision.Value("child:dev"),
            collectScope = "child:dev",
        )
        kotlinx.coroutines.runBlocking {
            Mockito.`when`(settings.classifyPairingState(Mockito.any(), Mockito.any())).thenReturn(pairedDecision)
        }
        val capture = SocialCapture(rules, queue, realConsent(), context, settings, kotlinx.coroutines.Dispatchers.Unconfined)
        val lines = mutableListOf<StagedChatLine>()
        capture.setStagedChatLineSink(object : StagedChatLineSink {
            override fun onLine(line: StagedChatLine) { lines += line }
            override fun onScopeInvalidated(scope: ConversationScope) {}
        })
        val header = node("Original Peer", "com.whatsapp:id/conversation_contact_name")
        val changed = node("Changed Peer", "com.whatsapp:id/conversation_contact_name")
        val date = node(null, "com.whatsapp:id/date_wrapper", children = listOf(node("18:42", "com.whatsapp:id/date")))
        val textRow = node(null, "com.whatsapp:id/conversation_text_row", children = listOf(
            node("still scanned", "com.whatsapp:id/message_text"), date,
        ))
        val main = node(null, "com.whatsapp:id/main_layout", children = listOf(textRow))
        val outer = node(null, "com.whatsapp:id/conversation_row_text", children = listOf(main))
        val root = node(null, "com.whatsapp:id/root", children = listOf(header, outer))
        Mockito.`when`(root.findAccessibilityNodeInfosByViewId("com.whatsapp:id/conversation_contact_name"))
            .thenReturn(listOf(changed))

        fire(capture, "com.whatsapp", root)

        val args = enqueueInvocations(queue).single().arguments
        assertEquals(true, args[6])
        assertTrue(lines.isEmpty())
    }

    @Test
    fun `constructed capture binds the real queue context sink`() {
        val rules = Mockito.mock(RuleRepository::class.java)
        Mockito.`when`(rules.socialMonitoringEnabled("whatsapp")).thenReturn(true)
        val context = Mockito.mock(Context::class.java)
        Mockito.`when`(context.filesDir).thenReturn(File(System.getProperty("java.io.tmpdir")))
        val settings = Mockito.mock(com.familyshield.agent.data.AgentSettings::class.java)
        Mockito.`when`(settings.baseUrlSync()).thenReturn("https://api.staging.osratech.com")
        Mockito.`when`(settings.isManagedWhenAlreadyActiveSync()).thenReturn(true)
        Mockito.`when`(settings.mayCollectSync(Mockito.anyBoolean(), Mockito.anyBoolean())).thenReturn(true)
        Mockito.`when`(settings.pairingGenerationSync()).thenReturn("pairing-1")
        val pairedDecision = com.familyshield.agent.setup.PairingDecision(
            state = com.familyshield.agent.setup.PairingLifecycleState.PAIRED,
            canSignAndUpload = true,
            managed = com.familyshield.agent.setup.ManagedDecision.MANAGED,
            mayCollect = true,
            scanScopeDecision = com.familyshield.agent.setup.ScanScopeDecision.Value("child:dev"),
            collectScope = "child:dev",
        )
        kotlinx.coroutines.runBlocking {
            Mockito.`when`(settings.classifyPairingState(Mockito.any(), Mockito.any())).thenReturn(pairedDecision)
        }
        val queue = SocialScanQueue(
            Mockito.mock(com.familyshield.agent.network.ApiService::class.java),
            settings,
            rules,
            Mockito.mock(com.familyshield.agent.data.db.PendingScanDao::class.java),
            context,
            realConsent(),
        )
        queue.contextEnabled = true
        val capture = SocialCapture(rules, queue, realConsent(), context, settings, kotlinx.coroutines.Dispatchers.Unconfined)
        val header = node("Saved Peer", "com.whatsapp:id/conversation_contact_name")
        val date = node(null, "com.whatsapp:id/date_wrapper", children = listOf(node("18:42", "com.whatsapp:id/date")))
        val textRow = node(null, "com.whatsapp:id/conversation_text_row", children = listOf(
            node("eligible line", "com.whatsapp:id/message_text"), date,
        ))
        val main = node(null, "com.whatsapp:id/main_layout", children = listOf(textRow))
        val outer = node(null, "com.whatsapp:id/conversation_row_text", children = listOf(main))
        val root = node(null, "com.whatsapp:id/root", children = listOf(header, outer))
        Mockito.`when`(root.findAccessibilityNodeInfosByViewId("com.whatsapp:id/conversation_contact_name"))
            .thenReturn(listOf(header))

        fire(capture, "com.whatsapp", root)

        assertEquals(1, queue.contextBuffer.trackedScopeCount)
        assertEquals(1, queue.contextBuffer.trackedOccurrenceCount)
    }

    private fun liveCapture(): Pair<SocialCapture, SocialScanQueue> {
        val queue = mockQueue()
        val rules = Mockito.mock(RuleRepository::class.java)
        Mockito.`when`(rules.socialMonitoringEnabled("whatsapp")).thenReturn(true)
        val context = Mockito.mock(Context::class.java)
        Mockito.`when`(context.filesDir).thenReturn(File(System.getProperty("java.io.tmpdir")))
        return SocialCapture(rules, queue, realConsent(), context, Mockito.mock(com.familyshield.agent.data.AgentSettings::class.java), kotlinx.coroutines.Dispatchers.Unconfined) to queue
    }

    private fun chatTree(message: String, packageId: String = "com.whatsapp"): AccessibilityNodeInfo =
        chatTree(listOf(message), packageId)

    private fun chatTree(messages: List<String>, packageId: String = "com.whatsapp"): AccessibilityNodeInfo {
        val header = node("Saved Peer", "$packageId:id/conversation_contact_name")
        val rows = messages.map { message ->
            val date = node(null, "$packageId:id/date_wrapper", children = listOf(node("18:42", "$packageId:id/date")))
            val textRow = node(null, "$packageId:id/conversation_text_row", children = listOf(
                node(message, "$packageId:id/message_text"), date,
            ))
            val main = node(null, "$packageId:id/main_layout", children = listOf(textRow))
            node(null, "$packageId:id/conversation_row_text", children = listOf(main))
        }
        return node(null, "$packageId:id/root", children = listOf(header) + rows).apply {
            Mockito.`when`(findAccessibilityNodeInfosByViewId("$packageId:id/conversation_contact_name"))
                .thenReturn(listOf(header))
        }
    }

    private fun fireWithWindow(
        capture: SocialCapture,
        source: AccessibilityNodeInfo,
        windowRoot: AccessibilityNodeInfo,
        nowMs: Long,
        packageId: String = "com.whatsapp",
        windowPackage: String = packageId,
    ) {
        val event = Mockito.mock(android.view.accessibility.AccessibilityEvent::class.java)
        Mockito.`when`(event.packageName).thenReturn(packageId)
        Mockito.`when`(event.eventType).thenReturn(android.view.accessibility.AccessibilityEvent.TYPE_WINDOW_CONTENT_CHANGED)
        Mockito.`when`(event.source).thenReturn(source)
        val window = Mockito.mock(android.view.accessibility.AccessibilityWindowInfo::class.java)
        Mockito.`when`(window.root).thenReturn(windowRoot)
        Mockito.`when`(source.window).thenReturn(window)
        Mockito.`when`(windowRoot.packageName).thenReturn(windowPackage)
        // Same shape as AccessibilityMonitorService: the live provider is rootInActiveWindow.
        capture.onAccessibilityEvent(event, { windowRoot }, nowMs = nowMs)
    }

    @Test
    fun `a changed text node uses its full window root`() {
        val (capture, queue) = liveCapture()
        val source = node("row-only live line", "com.whatsapp:id/message_text")

        fireWithWindow(capture, source, chatTree("row-only live line"), System.currentTimeMillis())

        assertEquals("row-only live line", enqueueInvocations(queue).single().arguments[2])
    }

    @Test
    fun `a header then list burst captures once after the trailing boundary`() = kotlinx.coroutines.runBlocking {
        val (capture, queue) = liveCapture()
        val header = node("Saved Peer", "com.whatsapp:id/conversation_contact_name")
        val headerRoot = node(null, "com.whatsapp:id/root", children = listOf(header)).apply {
            Mockito.`when`(findAccessibilityNodeInfosByViewId("com.whatsapp:id/conversation_contact_name"))
                .thenReturn(listOf(header))
        }
        val started = System.currentTimeMillis()

        fireWithWindow(capture, node("typing", "com.whatsapp:id/status"), headerRoot, started)
        fireWithWindow(capture, node("new row", "com.whatsapp:id/message_text"), chatTree("after burst"), started + 100)

        kotlinx.coroutines.withTimeout(4_000) {
            while (enqueueInvocations(queue).isEmpty()) kotlinx.coroutines.yield()
        }
        assertEquals("after burst", enqueueInvocations(queue).single().arguments[2])
    }

    @Test
    fun `three rows arriving together after a debounced event all enqueue`() = kotlinx.coroutines.runBlocking {
        val (capture, queue) = liveCapture()
        val started = System.currentTimeMillis()
        val settled = chatTree(listOf("before burst", "burst one", "burst two", "burst three"))

        fireWithWindow(capture, node("before burst", "com.whatsapp:id/message_text"), chatTree("before burst"), started)
        fireWithWindow(capture, node("burst three", "com.whatsapp:id/message_text"), settled, started + 100)

        kotlinx.coroutines.withTimeout(4_000) {
            while (enqueueInvocations(queue).size < 4) kotlinx.coroutines.yield()
        }
        assertEquals(
            listOf("before burst", "burst one", "burst two", "burst three"),
            enqueueInvocations(queue).map { it.arguments[2] },
        )
    }

    @Test
    fun `a foreign root does not consume the next real WhatsApp debounce slot or its reopen`() = kotlinx.coroutines.runBlocking {
        val packages = listOf("com.whatsapp", "com.whatsapp.w4b")
        val actual = packages.associateWith { packageId ->
            val (capture, queue) = liveCapture()
            val foreign = chatTree("foreign window", packageId).apply {
                Mockito.`when`(packageName).thenReturn("com.android.systemui")
            }
            val real = chatTree("new row", packageId).apply {
                Mockito.`when`(packageName).thenReturn(packageId)
            }
            val active = java.util.concurrent.atomic.AtomicReference<AccessibilityNodeInfo>(foreign)
            val source = node("new row", "$packageId:id/message_text")
            val event = Mockito.mock(android.view.accessibility.AccessibilityEvent::class.java)
            Mockito.`when`(event.packageName).thenReturn(packageId)
            Mockito.`when`(event.eventType).thenReturn(android.view.accessibility.AccessibilityEvent.TYPE_WINDOW_CONTENT_CHANGED)
            Mockito.`when`(event.source).thenReturn(source)
            val started = System.currentTimeMillis()

            capture.onAccessibilityEvent(event, { active.get() }, nowMs = started)
            active.set(real)
            capture.onAccessibilityEvent(event, { active.get() }, nowMs = started + 100)
            assertEquals(listOf("new row"), enqueueInvocations(queue).map { it.arguments[2] })
            active.set(foreign)
            kotlinx.coroutines.delay(2_500)

            active.set(real)
            capture.onAccessibilityEvent(event, { active.get() }, nowMs = System.currentTimeMillis())
            assertEquals(1, enqueueInvocations(queue).size)
            active.set(foreign)
            kotlinx.coroutines.delay(2_500)

            enqueueInvocations(queue).map { it.arguments[2] }
        }

        assertEquals(packages.associateWith { listOf("new row") }, actual)
    }

    @Test
    fun `a row missed by a foreign trailing read is recovered when the chat reopens`() = kotlinx.coroutines.runBlocking {
        val packages = listOf("com.whatsapp", "com.whatsapp.w4b")
        val actual = packages.associateWith { packageId ->
            val (capture, queue) = liveCapture()
            val baseline = chatTree("baseline", packageId).apply {
                Mockito.`when`(packageName).thenReturn(packageId)
            }
            val withMissed = chatTree(listOf("baseline", "missed until reopen"), packageId).apply {
                Mockito.`when`(packageName).thenReturn(packageId)
            }
            val foreign = chatTree("foreign window", packageId).apply {
                Mockito.`when`(packageName).thenReturn("com.android.systemui")
            }
            val active = java.util.concurrent.atomic.AtomicReference<AccessibilityNodeInfo>(baseline)
            val source = node("missed until reopen", "$packageId:id/message_text")
            val event = Mockito.mock(android.view.accessibility.AccessibilityEvent::class.java)
            Mockito.`when`(event.packageName).thenReturn(packageId)
            Mockito.`when`(event.eventType).thenReturn(android.view.accessibility.AccessibilityEvent.TYPE_WINDOW_CONTENT_CHANGED)
            Mockito.`when`(event.source).thenReturn(source)
            val started = System.currentTimeMillis()

            capture.onAccessibilityEvent(event, { active.get() }, nowMs = started)
            active.set(withMissed)
            capture.onAccessibilityEvent(event, { active.get() }, nowMs = started + 100)
            assertEquals(listOf("baseline"), enqueueInvocations(queue).map { it.arguments[2] })
            active.set(foreign)
            kotlinx.coroutines.delay(2_500)
            assertEquals(listOf("baseline"), enqueueInvocations(queue).map { it.arguments[2] })

            active.set(withMissed)
            capture.onAccessibilityEvent(event, { active.get() }, nowMs = System.currentTimeMillis())
            assertEquals(listOf("baseline", "missed until reopen"), enqueueInvocations(queue).map { it.arguments[2] })
            active.set(foreign)
            kotlinx.coroutines.delay(2_500)

            enqueueInvocations(queue).map { it.arguments[2] }
        }

        assertEquals(packages.associateWith { listOf("baseline", "missed until reopen") }, actual)
    }

    @Test
    fun `a debounce-rejected root is recycled without traversing its children`() {
        val (capture, queue) = liveCapture()
        val first = chatTree("first").apply {
            Mockito.`when`(packageName).thenReturn("com.whatsapp")
        }
        val rejected = chatTree("rejected").apply {
            Mockito.`when`(packageName).thenReturn("com.whatsapp")
        }
        val active = java.util.concurrent.atomic.AtomicReference<AccessibilityNodeInfo>(first)
        val source = node("rejected", "com.whatsapp:id/message_text")
        val event = Mockito.mock(android.view.accessibility.AccessibilityEvent::class.java)
        Mockito.`when`(event.packageName).thenReturn("com.whatsapp")
        Mockito.`when`(event.eventType).thenReturn(android.view.accessibility.AccessibilityEvent.TYPE_WINDOW_CONTENT_CHANGED)
        Mockito.`when`(event.source).thenReturn(source)
        val started = System.currentTimeMillis()

        capture.onAccessibilityEvent(event, { active.get() }, nowMs = started)
        active.set(rejected)
        capture.onAccessibilityEvent(event, { active.get() }, nowMs = started + 100)

        assertEquals(1, enqueueInvocations(queue).size)
        Mockito.verify(rejected).recycle()
        Mockito.verify(rejected, Mockito.never()).getChild(Mockito.anyInt())
    }

    @Test
    fun `an unreadable source does not consume the next debounce slot for other monitored apps`() {
        val packages = listOf(
            "com.instagram.android",
            "com.zhiliaoapp.musically", "com.ss.android.ugc.trill",
            "com.snapchat.android",
            "com.twitter.android", "com.x.android",
            "com.discord",
            "com.roblox.client",
            "jp.naver.line.android",
            "com.google.android.youtube", "com.google.android.apps.youtube.kids",
            "org.telegram.messenger", "org.telegram.plus",
            "com.reddit.frontpage",
            "com.facebook.orca",
        )
        val actual = packages.associateWith { packageId ->
            val queue = mockQueue()
            val rules = Mockito.mock(RuleRepository::class.java)
            Mockito.`when`(rules.socialMonitoringEnabled(Mockito.anyString())).thenReturn(true)
            val context = Mockito.mock(Context::class.java)
            Mockito.`when`(context.filesDir).thenReturn(File(System.getProperty("java.io.tmpdir")))
            val capture = SocialCapture(rules, queue, realConsent(), context, Mockito.mock(com.familyshield.agent.data.AgentSettings::class.java), kotlinx.coroutines.Dispatchers.Unconfined)
            val started = System.currentTimeMillis()
            val missing = Mockito.mock(android.view.accessibility.AccessibilityEvent::class.java)
            Mockito.`when`(missing.packageName).thenReturn(packageId)
            Mockito.`when`(missing.eventType).thenReturn(android.view.accessibility.AccessibilityEvent.TYPE_WINDOW_CONTENT_CHANGED)
            Mockito.`when`(missing.source).thenReturn(null)

            capture.onAccessibilityEvent(missing, nowMs = started)

            val root = node(null, "$packageId:id/root", children = listOf(
                node("Peer", "$packageId:id/contact"),
                node("new row", "$packageId:id/message"),
            )).apply { Mockito.`when`(packageName).thenReturn(packageId) }
            val real = Mockito.mock(android.view.accessibility.AccessibilityEvent::class.java)
            Mockito.`when`(real.packageName).thenReturn(packageId)
            Mockito.`when`(real.eventType).thenReturn(android.view.accessibility.AccessibilityEvent.TYPE_WINDOW_CONTENT_CHANGED)
            Mockito.`when`(real.source).thenReturn(root)
            capture.onAccessibilityEvent(real, nowMs = started + 100)

            enqueueInvocations(queue).map { it.arguments[2] }
        }

        assertEquals(packages.associateWith { listOf("new row") }, actual)
    }

    @Test
    fun `a live window root from another app is never read, now or on the trailing re-read`() = kotlinx.coroutines.runBlocking {
        // osra-security#107: a WhatsApp event while another app's window is active must not traverse or enqueue it.
        val (capture, queue) = liveCapture()

        fireWithWindow(
            capture,
            node("row", "com.whatsapp:id/message_text"),
            chatTree("foreign window line"),
            System.currentTimeMillis(),
            windowPackage = "com.android.chrome",
        )
        kotlinx.coroutines.delay(2_500)

        assertTrue(enqueueInvocations(queue).isEmpty())
    }

    private fun chatTreeWithBothDirections(): AccessibilityNodeInfo {
        val header = node("Saved Peer", "com.whatsapp:id/conversation_contact_name")
        fun row(message: String, outbound: Boolean): AccessibilityNodeInfo {
            val date = node(null, "com.whatsapp:id/date_wrapper", children = listOf(node("18:42", "com.whatsapp:id/date")))
            val status = if (outbound) {
                node(null, "com.whatsapp:id/status", "android.widget.ImageView")
            } else {
                null
            }
            val textRow = node(null, "com.whatsapp:id/conversation_text_row", children = listOfNotNull(
                node(
                    message,
                    "com.whatsapp:id/message_text",
                    boundsLeft = if (outbound) 540 else 40,
                    boundsRight = if (outbound) 960 else 460,
                ),
                date,
                status,
            ))
            val main = node(null, "com.whatsapp:id/main_layout", children = listOf(textRow))
            return node(
                null,
                "com.whatsapp:id/conversation_row_text",
                children = listOf(main),
                boundsLeft = 0,
                boundsRight = 1000,
            )
        }
        return node(null, "com.whatsapp:id/root", children = listOf(
            header,
            row("incoming line", outbound = false),
            row("outgoing line", outbound = true),
        ), boundsLeft = 0, boundsRight = 1000).apply {
            Mockito.`when`(packageName).thenReturn("com.whatsapp")
            Mockito.`when`(findAccessibilityNodeInfosByViewId("com.whatsapp:id/conversation_contact_name"))
                .thenReturn(listOf(header))
        }
    }

    @Test
    fun `event window root recovers both directions when active root is foreign`() = kotlinx.coroutines.runBlocking<Unit> {
        // #1434: parser control passes, but the current active-root-only capture drops both directions.
        // Mutant: ignore the event window or remove its same-package guard and this must not pass safely.
        val (capture, queue) = liveCapture()
        val controlRoot = chatTreeWithBothDirections()
        val collected = mutableListOf<ConversationCapturePolicy.VisibleNode>()
        capture.collectVisibleText(controlRoot, StringBuilder(), collected)
        val control = ConversationCapturePolicy.parse(collected, containerLeft = 0, containerRight = 1000)
        assertEquals(listOf("incoming line", "outgoing line"), control?.messages)
        assertEquals(listOf(Direction.INBOUND, Direction.OUTBOUND), control?.directions)

        val source = node("outgoing line", "com.whatsapp:id/message_text").apply {
            Mockito.`when`(packageName).thenReturn("com.whatsapp")
        }
        val eventRoots = mutableListOf<AccessibilityNodeInfo>()
        val window = Mockito.mock(android.view.accessibility.AccessibilityWindowInfo::class.java)
        Mockito.`when`(window.root).thenAnswer {
            chatTreeWithBothDirections().also(eventRoots::add)
        }
        Mockito.`when`(source.window).thenReturn(window)
        val event = Mockito.mock(android.view.accessibility.AccessibilityEvent::class.java)
        Mockito.`when`(event.packageName).thenReturn("com.whatsapp")
        Mockito.`when`(event.eventType).thenReturn(android.view.accessibility.AccessibilityEvent.TYPE_WINDOW_CONTENT_CHANGED)
        Mockito.`when`(event.source).thenReturn(source)
        val foreignRoots = mutableListOf<AccessibilityNodeInfo>()
        fun foreignRoot(): AccessibilityNodeInfo = node(null, "com.android.inputmethod.latin:id/root", children = listOf(
            node("not chat", "com.android.inputmethod.latin:id/message"),
        )).apply {
            Mockito.`when`(packageName).thenReturn("com.android.inputmethod.latin")
        }.also(foreignRoots::add)

        capture.onAccessibilityEvent(event, ::foreignRoot, nowMs = System.currentTimeMillis())

        assertEquals(listOf("incoming line", "outgoing line"), enqueueInvocations(queue).map { it.arguments[2] })
        Mockito.verify(source).recycle()
        assertEquals(1, eventRoots.size)
        assertEquals(1, foreignRoots.size)
        Mockito.verify(eventRoots.single()).recycle()
        Mockito.verify(foreignRoots.single()).recycle()
        kotlinx.coroutines.delay(2_500)
        assertEquals(2, eventRoots.size)
        assertEquals(2, foreignRoots.size)
        eventRoots.forEach { Mockito.verify(it).recycle() }
        foreignRoots.forEach {
            Mockito.verify(it).recycle()
            Mockito.verify(it, Mockito.never()).getChild(Mockito.anyInt())
        }
        Mockito.verify(window).recycle()
    }

    private fun fireWithEventWindow(
        capture: SocialCapture,
        eventRoot: AccessibilityNodeInfo,
        activeRoot: AccessibilityNodeInfo,
        nowMs: Long,
        window: android.view.accessibility.AccessibilityWindowInfo = Mockito.mock(android.view.accessibility.AccessibilityWindowInfo::class.java),
    ): android.view.accessibility.AccessibilityWindowInfo =
        fireWithEventWindow(capture, { eventRoot }, { activeRoot }, nowMs, window)

    private fun fireWithEventWindow(
        capture: SocialCapture,
        eventRootProvider: () -> AccessibilityNodeInfo,
        activeRootProvider: () -> AccessibilityNodeInfo,
        nowMs: Long,
        window: android.view.accessibility.AccessibilityWindowInfo = Mockito.mock(android.view.accessibility.AccessibilityWindowInfo::class.java),
    ): android.view.accessibility.AccessibilityWindowInfo {
        val source = node("source", "com.whatsapp:id/message_text").apply {
            Mockito.`when`(packageName).thenReturn("com.whatsapp")
        }
        if (Mockito.mockingDetails(window).stubbings.isEmpty()) {
            Mockito.`when`(window.root).thenAnswer { eventRootProvider() }
        }
        Mockito.`when`(source.window).thenReturn(window)
        val event = Mockito.mock(android.view.accessibility.AccessibilityEvent::class.java)
        Mockito.`when`(event.packageName).thenReturn("com.whatsapp")
        Mockito.`when`(event.eventType).thenReturn(android.view.accessibility.AccessibilityEvent.TYPE_WINDOW_CONTENT_CHANGED)
        Mockito.`when`(event.source).thenReturn(source)
        capture.onAccessibilityEvent(event, activeRootProvider, nowMs = nowMs)
        return window
    }

    @Test
    fun `trailing read recovers new rows when active root stays foreign`() = kotlinx.coroutines.runBlocking<Unit> {
        // The immediate read is debounce-rejected, so the trailing read must retain the safe event window.
        val (capture, queue) = liveCapture()
        val oldRoot = chatTree("older line").apply {
            Mockito.`when`(packageName).thenReturn("com.whatsapp")
        }
        val newRoot = chatTreeWithBothDirections()
        val foreignRoot = node(null, "com.android.inputmethod.latin:id/root").apply {
            Mockito.`when`(packageName).thenReturn("com.android.inputmethod.latin")
        }
        val started = System.currentTimeMillis()

        fireWithEventWindow(capture, oldRoot, oldRoot, started)
        fireWithEventWindow(capture, newRoot, foreignRoot, started + 100)
        kotlinx.coroutines.delay(2_500)

        assertEquals(listOf("older line", "incoming line", "outgoing line"), enqueueInvocations(queue).map { it.arguments[2] })
        Mockito.verify(foreignRoot, Mockito.never()).getChild(Mockito.anyInt())
    }

    @Test
    fun `both roots foreign never capture or traverse either tree`() = kotlinx.coroutines.runBlocking<Unit> {
        val (capture, queue) = liveCapture()
        val eventRoots = mutableListOf<AccessibilityNodeInfo>()
        fun eventRoot(): AccessibilityNodeInfo = chatTree("not an eligible chat").apply {
            Mockito.`when`(packageName).thenReturn("com.android.systemui")
        }.also(eventRoots::add)
        val activeRoots = mutableListOf<AccessibilityNodeInfo>()
        fun activeRoot(): AccessibilityNodeInfo = node(null, "com.android.inputmethod.latin:id/root", children = listOf(
            node("also not chat", "com.android.inputmethod.latin:id/message"),
        )).apply {
            Mockito.`when`(packageName).thenReturn("com.android.inputmethod.latin")
        }.also(activeRoots::add)

        val window = fireWithEventWindow(capture, ::eventRoot, ::activeRoot, System.currentTimeMillis())

        kotlinx.coroutines.delay(2_500)
        assertTrue(enqueueInvocations(queue).isEmpty())
        assertEquals(2, eventRoots.size)
        assertEquals(2, activeRoots.size)
        eventRoots.forEach {
            Mockito.verify(it).recycle()
            Mockito.verify(it, Mockito.never()).getChild(Mockito.anyInt())
        }
        activeRoots.forEach {
            Mockito.verify(it).recycle()
            Mockito.verify(it, Mockito.never()).getChild(Mockito.anyInt())
        }
        Mockito.verify(window).recycle()
    }

    @Test
    fun `replacing a pending event releases the previous window once`() = kotlinx.coroutines.runBlocking<Unit> {
        val (capture, queue) = liveCapture()
        val chatRoot = chatTreeWithBothDirections()
        val foreignRoot = node(null, "com.android.inputmethod.latin:id/root").apply {
            Mockito.`when`(packageName).thenReturn("com.android.inputmethod.latin")
        }
        val firstWindow = Mockito.mock(android.view.accessibility.AccessibilityWindowInfo::class.java)
        val secondWindow = Mockito.mock(android.view.accessibility.AccessibilityWindowInfo::class.java)
        val started = System.currentTimeMillis()

        fireWithEventWindow(capture, chatRoot, foreignRoot, started, firstWindow)
        fireWithEventWindow(capture, chatRoot, foreignRoot, started + 100, secondWindow)

        Mockito.verify(firstWindow).recycle()
        kotlinx.coroutines.delay(2_500)
        Mockito.verify(firstWindow).recycle()
        Mockito.verify(secondWindow).recycle()
    }

    @Test
    fun `enabled monitoring does not clean up before the trailing read`() = kotlinx.coroutines.runBlocking<Unit> {
        val queue = mockQueue()
        val rules = Mockito.mock(RuleRepository::class.java)
        Mockito.`when`(rules.socialMonitoringEnabled("whatsapp")).thenReturn(true)
        val context = Mockito.mock(Context::class.java)
        Mockito.`when`(context.filesDir).thenReturn(File(System.getProperty("java.io.tmpdir")))
        val capture = SocialCapture(rules, queue, realConsent(), context, Mockito.mock(com.familyshield.agent.data.AgentSettings::class.java), kotlinx.coroutines.Dispatchers.Unconfined)
        val foreignRoot = node(null, "com.android.inputmethod.latin:id/root").apply {
            Mockito.`when`(packageName).thenReturn("com.android.inputmethod.latin")
        }
        val window = fireWithEventWindow(capture, chatTreeWithBothDirections(), foreignRoot, System.currentTimeMillis())

        Mockito.verify(window, Mockito.never()).recycle()
        kotlinx.coroutines.delay(2_500)
        Mockito.verify(window).recycle()
    }

    @Test
    fun `an older trailing completion cannot release a newer event window`() = kotlinx.coroutines.runBlocking<Unit> {
        val (capture, queue) = liveCapture()
        val chatRoot = chatTreeWithBothDirections()
        val foreignRoot = node(null, "com.android.inputmethod.latin:id/root").apply {
            Mockito.`when`(packageName).thenReturn("com.android.inputmethod.latin")
        }
        val firstWindow = Mockito.mock(android.view.accessibility.AccessibilityWindowInfo::class.java)
        val firstCleanup = java.util.concurrent.CountDownLatch(1)
        Mockito.doAnswer { firstCleanup.countDown(); null }.`when`(firstWindow).recycle()
        val entered = java.util.concurrent.CountDownLatch(1)
        val release = java.util.concurrent.CountDownLatch(1)
        val block = java.util.concurrent.atomic.AtomicBoolean(false)
        Mockito.`when`(firstWindow.root).thenAnswer {
            if (block.get()) {
                entered.countDown()
                release.await(5, java.util.concurrent.TimeUnit.SECONDS)
            }
            chatRoot
        }
        val started = System.currentTimeMillis()
        fireWithEventWindow(capture, chatRoot, foreignRoot, started, firstWindow)

        val secondWindow = Mockito.mock(android.view.accessibility.AccessibilityWindowInfo::class.java)
        val secondCleanup = java.util.concurrent.CountDownLatch(1)
        Mockito.doAnswer { secondCleanup.countDown(); null }.`when`(secondWindow).recycle()
        block.set(true)
        try {
            assertTrue(entered.await(5, java.util.concurrent.TimeUnit.SECONDS))
            fireWithEventWindow(capture, chatRoot, foreignRoot, System.currentTimeMillis(), secondWindow)
            release.countDown()
            assertTrue(firstCleanup.await(5, java.util.concurrent.TimeUnit.SECONDS))
            Mockito.verify(secondWindow, Mockito.never()).recycle()
            assertTrue(secondCleanup.await(5, java.util.concurrent.TimeUnit.SECONDS))
        } finally {
            release.countDown()
        }
        Mockito.verify(firstWindow).recycle()
        Mockito.verify(secondWindow).recycle()
        assertEquals(2, enqueueInvocations(queue).size)
    }

    @Test
    fun `consent pause releases a retained event window once and cancels trailing`() = kotlinx.coroutines.runBlocking<Unit> {
        val (capture, queue) = liveCapture()
        val foreignRoot = node(null, "com.android.inputmethod.latin:id/root").apply {
            Mockito.`when`(packageName).thenReturn("com.android.inputmethod.latin")
        }
        val window = fireWithEventWindow(capture, chatTreeWithBothDirections(), foreignRoot, System.currentTimeMillis())
        assertEquals(2, enqueueInvocations(queue).size)

        capture.onMonitoringPaused()
        Mockito.verify(window).recycle()
        kotlinx.coroutines.delay(2_500)

        Mockito.verify(window).recycle()
        assertEquals(2, enqueueInvocations(queue).size)
    }

    @Test
    fun `app opt out releases a retained event window once and cancels trailing`() = kotlinx.coroutines.runBlocking<Unit> {
        // Mutant: remove the per-package pending cleanup and this retained window is never recycled.
        val queue = mockQueue()
        val rules = Mockito.mock(RuleRepository::class.java)
        val enabled = java.util.concurrent.atomic.AtomicBoolean(true)
        Mockito.`when`(rules.socialMonitoringEnabled("whatsapp")).thenAnswer { enabled.get() }
        var appliedListener: (() -> Unit)? = null
        Mockito.doAnswer { invocation ->
            appliedListener = invocation.arguments[0] as () -> Unit
            null
        }.`when`(rules).addRulesAppliedListener(Mockito.any<() -> Unit>() ?: {})
        val context = Mockito.mock(Context::class.java)
        Mockito.`when`(context.filesDir).thenReturn(File(System.getProperty("java.io.tmpdir")))
        val capture = SocialCapture(rules, queue, realConsent(), context, Mockito.mock(com.familyshield.agent.data.AgentSettings::class.java), kotlinx.coroutines.Dispatchers.Unconfined)
        val foreignRoot = node(null, "com.android.inputmethod.latin:id/root").apply {
            Mockito.`when`(packageName).thenReturn("com.android.inputmethod.latin")
        }
        val window = fireWithEventWindow(capture, chatTreeWithBothDirections(), foreignRoot, System.currentTimeMillis())
        assertEquals(2, enqueueInvocations(queue).size)

        enabled.set(false)
        appliedListener!!()
        Mockito.verify(window).recycle()
        kotlinx.coroutines.delay(2_500)

        Mockito.verify(window).recycle()
        assertEquals(2, enqueueInvocations(queue).size)
    }

    private fun lifecycleWindowEvent(
        window: android.view.accessibility.AccessibilityWindowInfo,
    ): android.view.accessibility.AccessibilityEvent {
        val source = node("source", "com.whatsapp:id/message_text").apply {
            Mockito.`when`(packageName).thenReturn("com.whatsapp")
            Mockito.`when`(this.window).thenReturn(window)
        }
        Mockito.`when`(window.root).thenAnswer { chatTreeWithBothDirections() }
        return Mockito.mock(android.view.accessibility.AccessibilityEvent::class.java).apply {
            Mockito.`when`(packageName).thenReturn("com.whatsapp")
            Mockito.`when`(eventType).thenReturn(android.view.accessibility.AccessibilityEvent.TYPE_WINDOW_CONTENT_CHANGED)
            Mockito.`when`(this.source).thenReturn(source)
        }
    }

    private fun lifecycleForeignRoot(): AccessibilityNodeInfo =
        node(null, "com.android.inputmethod.latin:id/root").apply {
            Mockito.`when`(packageName).thenReturn("com.android.inputmethod.latin")
        }

    private fun windowCalls(
        window: android.view.accessibility.AccessibilityWindowInfo,
        methodName: String,
    ): Int = Mockito.mockingDetails(window).invocations.count { it.method.name == methodName }

    @Test
    fun `immediate read cannot reacquire a window after trailing cleanup`() = kotlinx.coroutines.runBlocking<Unit> {
        // Mutant: clear the AtomicReference without a closed state; the late immediate read publishes a new window.
        val (capture, _) = liveCapture()
        val window = Mockito.mock(android.view.accessibility.AccessibilityWindowInfo::class.java)
        val windowRecycled = java.util.concurrent.CountDownLatch(1)
        Mockito.doAnswer { windowRecycled.countDown(); null }.`when`(window).recycle()
        val event = lifecycleWindowEvent(window)
        val immediateEntered = java.util.concurrent.CountDownLatch(1)
        val releaseImmediate = java.util.concurrent.CountDownLatch(1)
        val activeCalls = java.util.concurrent.atomic.AtomicInteger()
        val failure = java.util.concurrent.atomic.AtomicReference<Throwable?>()
        val immediate = Thread {
            try {
                capture.onAccessibilityEvent(event, {
                    if (activeCalls.incrementAndGet() == 1) {
                        immediateEntered.countDown()
                        releaseImmediate.await(10, java.util.concurrent.TimeUnit.SECONDS)
                    }
                    lifecycleForeignRoot()
                }, nowMs = System.currentTimeMillis())
            } catch (error: Throwable) {
                failure.set(error)
            }
        }
        immediate.start()
        try {
            assertTrue(immediateEntered.await(5, java.util.concurrent.TimeUnit.SECONDS))
            assertTrue(windowRecycled.await(10, java.util.concurrent.TimeUnit.SECONDS))
        } finally {
            releaseImmediate.countDown()
        }
        immediate.join(10_000)
        assertTrue(!immediate.isAlive)
        failure.get()?.let { throw it }

        assertEquals(1, windowCalls(window, "getRoot"))
        assertEquals(1, windowCalls(window, "recycle"))
    }

    @Test
    fun `replacement before first acquisition cannot leave an unowned window`() = kotlinx.coroutines.runBlocking<Unit> {
        // Every acquisition after replacement cleanup must either be prevented or recycled by that wrapper.
        val (capture, _) = liveCapture()
        val firstWindow = Mockito.mock(android.view.accessibility.AccessibilityWindowInfo::class.java)
        val firstEvent = lifecycleWindowEvent(firstWindow)
        val immediateEntered = java.util.concurrent.CountDownLatch(1)
        val releaseImmediate = java.util.concurrent.CountDownLatch(1)
        val failure = java.util.concurrent.atomic.AtomicReference<Throwable?>()
        val immediate = Thread {
            try {
                capture.onAccessibilityEvent(firstEvent, {
                    immediateEntered.countDown()
                    releaseImmediate.await(10, java.util.concurrent.TimeUnit.SECONDS)
                    lifecycleForeignRoot()
                }, nowMs = System.currentTimeMillis())
            } catch (error: Throwable) {
                failure.set(error)
            }
        }
        immediate.start()
        assertTrue(immediateEntered.await(5, java.util.concurrent.TimeUnit.SECONDS))
        val secondEvent = Mockito.mock(android.view.accessibility.AccessibilityEvent::class.java).apply {
            Mockito.`when`(packageName).thenReturn("com.whatsapp")
            Mockito.`when`(eventType).thenReturn(android.view.accessibility.AccessibilityEvent.TYPE_WINDOW_CONTENT_CHANGED)
        }
        capture.onAccessibilityEvent(secondEvent, { chatTreeWithBothDirections() }, nowMs = System.currentTimeMillis())
        releaseImmediate.countDown()
        immediate.join(10_000)
        assertTrue(!immediate.isAlive)
        failure.get()?.let { throw it }
        capture.onMonitoringPaused()

        assertEquals(windowCalls(firstWindow, "getRoot"), windowCalls(firstWindow, "recycle"))
    }

    @Test
    fun `cancellation before first acquisition cannot leave an unowned window`() = kotlinx.coroutines.runBlocking<Unit> {
        // Mutant: cleanup sees null but does not close the wrapper, so the released provider acquires afterward.
        val (capture, _) = liveCapture()
        val window = Mockito.mock(android.view.accessibility.AccessibilityWindowInfo::class.java)
        val event = lifecycleWindowEvent(window)
        val immediateEntered = java.util.concurrent.CountDownLatch(1)
        val releaseImmediate = java.util.concurrent.CountDownLatch(1)
        val failure = java.util.concurrent.atomic.AtomicReference<Throwable?>()
        val immediate = Thread {
            try {
                capture.onAccessibilityEvent(event, {
                    immediateEntered.countDown()
                    releaseImmediate.await(10, java.util.concurrent.TimeUnit.SECONDS)
                    lifecycleForeignRoot()
                }, nowMs = System.currentTimeMillis())
            } catch (error: Throwable) {
                failure.set(error)
            }
        }
        immediate.start()
        assertTrue(immediateEntered.await(5, java.util.concurrent.TimeUnit.SECONDS))
        capture.onMonitoringPaused()
        releaseImmediate.countDown()
        immediate.join(10_000)
        assertTrue(!immediate.isAlive)
        failure.get()?.let { throw it }

        assertEquals(windowCalls(window, "getRoot"), windowCalls(window, "recycle"))
    }

    @Test
    fun `continuous WhatsApp UI churn does not starve trailing open-chat capture past max wait (#1453)`() = kotlinx.coroutines.runBlocking {
        // Mutant: removing TRAILING_MAX_WAIT_MS starves trailing capture indefinitely while events arrive every 300ms (< TRAILING_QUIET_MS).
        val (capture, queue) = liveCapture()
        val baseline = chatTree("baseline").apply { Mockito.`when`(packageName).thenReturn("com.whatsapp") }
        val updated = chatTree(listOf("baseline", "urgent line during churn")).apply {
            Mockito.`when`(packageName).thenReturn("com.whatsapp")
        }
        // Kimi Code (#1464): isolate the trailing path. Immediate reads run on this test thread and only ever
        // see the baseline; the trailing job runs on a coroutine worker and sees the updated chat. So the urgent
        // line can only come from the trailing read, and immediate reads every ~1.5s still move the debounce.
        val testThread = Thread.currentThread()
        val trailingReads = java.util.concurrent.atomic.AtomicInteger(0)
        val active = java.util.concurrent.atomic.AtomicReference<AccessibilityNodeInfo>(baseline)
        val provider: () -> AccessibilityNodeInfo? = {
            if (Thread.currentThread() === testThread) {
                baseline
            } else {
                trailingReads.incrementAndGet()
                active.get()
            }
        }
        val source = node("urgent line during churn", "com.whatsapp:id/message_text")
        val event = Mockito.mock(android.view.accessibility.AccessibilityEvent::class.java)
        Mockito.`when`(event.packageName).thenReturn("com.whatsapp")
        Mockito.`when`(event.eventType).thenReturn(android.view.accessibility.AccessibilityEvent.TYPE_WINDOW_CONTENT_CHANGED)
        Mockito.`when`(event.source).thenReturn(source)

        capture.onAccessibilityEvent(event, provider, nowMs = System.currentTimeMillis())
        active.set(updated)

        // Fire continuous UI events every 300ms for 2.7s (faster than TRAILING_QUIET_MS=600ms). Without
        // TRAILING_MAX_WAIT_MS the quiet gap never comes; without the hard cap the immediate reads at ~0s and
        // ~1.5s push the trailing read to ~3.0s. Either mutant misses the urgent line by 2.7s.
        repeat(9) {
            kotlinx.coroutines.delay(300)
            capture.onAccessibilityEvent(event, provider, nowMs = System.currentTimeMillis())
        }

        assertTrue("Expected the trailing read itself to run within the 2s hard deadline", trailingReads.get() >= 1)
        val capturedTexts = enqueueInvocations(queue).map { it.arguments[2] }
        assertTrue(
            "Expected trailing capture to fire despite continuous churn, got $capturedTexts",
            capturedTexts.contains("urgent line during churn"),
        )
    }

    @Test
    fun `trailing read deadline is hard and later immediate reads cannot postpone it (Kimi Code #1464)`() {
        val max = SocialCapture.TRAILING_MAX_WAIT_MS
        // Quiet chat: waits for the 600ms quiet gap, then the 1.5s debounce of the read at t=0.
        assertEquals(1_500L, SocialCapture.trailingReadAtMs(lastEventAtMs = 100L, firstPendingAtMs = 0L, lastReadAtMs = 0L))
        // Quiet chat with no recent read: the quiet gap alone.
        assertEquals(700L, SocialCapture.trailingReadAtMs(lastEventAtMs = 100L, firstPendingAtMs = 0L, lastReadAtMs = -10_000L))
        // Churn: events every 300ms and an immediate read at t=1600 (debounce until 3100). Mutant
        // `maxOf(quiet, lastRead + 1500)` without the cap returns 3100; the hard deadline is 2000.
        assertEquals(max, SocialCapture.trailingReadAtMs(lastEventAtMs = 1_900L, firstPendingAtMs = 0L, lastReadAtMs = 1_600L))
        // Repeated 1.5s immediate reads keep moving lastReadAt; the deadline never moves past first + max.
        for (lastRead in listOf(1_500L, 3_000L, 4_500L, 6_000L)) {
            assertTrue(SocialCapture.trailingReadAtMs(lastEventAtMs = lastRead + 200L, firstPendingAtMs = 0L, lastReadAtMs = lastRead) <= max)
        }
        // The trailing loop uses this function for both the wait and the due check, and its read bypasses the debounce.
        val src = File("src/main/java/com/familyshield/agent/social/SocialCapture.kt").readText()
        assertEquals(2, Regex("trailingReadAtMs\\(lastEventAt, firstAt, lastReadAt\\)").findAll(src).count())
        assertTrue(src.contains("bypassDebounce = true,"))
        assertTrue(src.contains("if (!bypassDebounce && !SocialHeuristics.shouldCapture("))
    }

    @Test
    fun `non-WhatsApp feeds stay bounded to at most two non-noise candidates and exclude compose drafts (osra-security#116)`() {
        // osra-security#116: preserve the bounded SocialHeuristics admission boundary on non-WhatsApp apps
        // (no 20-line arbitrary visible-text expansion without row IDs/noise filtering) and exclude editable/focused
        // compose drafts from EVERY branch of SocialHeuristics.extractCandidates.
        val samplePackagePerApp = mapOf(
            "instagram" to "com.instagram.android",
            "tiktok" to "com.zhiliaoapp.musically",
            "snapchat" to "com.snapchat.android",
            "twitter" to "com.twitter.android",
            "discord" to "com.discord",
            "roblox" to "com.roblox.client",
            "line" to "jp.naver.line.android",
            "youtube" to "com.google.android.youtube",
            "telegram" to "org.telegram.messenger",
            "reddit" to "com.reddit.frontpage",
            "messenger" to "com.facebook.orca",
            "facebook" to "com.facebook.katana",
            "facebook_lite" to "com.facebook.lite",
        )
        assertEquals(MonitoredApps.APP_KEYS - "whatsapp", samplePackagePerApp.keys)

        for ((appKey, packageId) in samplePackagePerApp) {
            val queue = mockQueue()
            val rules = Mockito.mock(RuleRepository::class.java)
            Mockito.`when`(rules.socialMonitoringEnabled(Mockito.anyString())).thenReturn(true)
            val context = Mockito.mock(Context::class.java)
            Mockito.`when`(context.filesDir).thenReturn(File(System.getProperty("java.io.tmpdir")))
            val capture = SocialCapture(
                rules, queue, realConsent(), context,
                Mockito.mock(com.familyshield.agent.data.AgentSettings::class.java),
                kotlinx.coroutines.Dispatchers.Unconfined,
            )

            // 20-line feed with UI chrome, timestamps, and an editable compose draft that happens to be the longest string.
            val draftText = "unsent compose draft that is longer than every other visible string on the screen right now"
            val feedChildren = buildList {
                add(node("FeedTitle", "$packageId:id/title"))
                add(node("Today", "$packageId:id/day"))
                add(node("12:34", "$packageId:id/time"))
                add(node("Online", "$packageId:id/status"))
                repeat(15) { i ->
                    add(node("feed caption item number $i", "$packageId:id/item_$i"))
                }
                add(node("newest visible reply", "$packageId:id/latest"))
                add(node(draftText, "$packageId:id/compose", className = "android.widget.EditText", editable = true, focused = true))
            }
            val root = node(null, "$packageId:id/root", children = feedChildren).apply {
                Mockito.`when`(packageName).thenReturn(packageId)
            }
            fire(capture, packageId, root, nowMs = 1_000L)

            val calls = enqueueInvocations(queue)
            assertTrue("$appKey must stay bounded at <= 2 candidates per event, got ${calls.size}", calls.size <= 2)
            val texts = calls.map { it.arguments[2] as String }
            assertTrue("$appKey must never upload editable/focused draft text", draftText !in texts)
            assertTrue("$appKey must never upload UI chrome or timestamps", texts.none { it in setOf("Today", "12:34", "Online") })
        }

        // Direct SocialHeuristics check: even if the ONLY non-chrome string is an editable draft, zero candidates emit.
        val (_, onlyDraft) = SocialHeuristics.extractCandidates(
            texts = listOf("Today", "12:34", "super secret unsent draft message"),
            draftTexts = listOf("super secret unsent draft message"),
        )
        assertTrue("Editable draft must be excluded even from longest/fallback branches, got $onlyDraft", onlyDraft.isEmpty())
    }

    @Test
    fun `cancelDisabledTrailing is lock-guarded and safe under concurrent schedule and rule updates (#1453)`() {
        // Ahmed's #1345 review note: cancelDisabledTrailing must hold lock while iterating trailingJobs.keys.
        val src = File("src/main/java/com/familyshield/agent/social/SocialCapture.kt").readText()
        val body = src.substringAfter("fun cancelDisabledTrailing()").substringBefore("internal fun collectVisibleText")
        assertTrue(
            "cancelDisabledTrailing() must wrap trailingJobs iteration in synchronized(lock)",
            body.contains("synchronized(lock)"),
        )

        val enabled = java.util.concurrent.atomic.AtomicBoolean(true)
        val queue = mockQueue()
        val rules = Mockito.mock(RuleRepository::class.java)
        Mockito.`when`(rules.socialMonitoringEnabled(Mockito.anyString())).thenAnswer { enabled.get() }
        val context = Mockito.mock(Context::class.java)
        Mockito.`when`(context.filesDir).thenReturn(File(System.getProperty("java.io.tmpdir")))
        val capture = SocialCapture(
            rules, queue, realConsent(), context,
            Mockito.mock(com.familyshield.agent.data.AgentSettings::class.java),
            kotlinx.coroutines.Dispatchers.Unconfined,
        )

        val errors = java.util.concurrent.CopyOnWriteArrayList<Throwable>()
        val packages = listOf("com.whatsapp", "com.whatsapp.w4b")
        val t1 = Thread {
            runCatching {
                repeat(150) { i ->
                    val pkg = packages[i % packages.size]
                    val root = chatTree("msg $i", pkg).apply { Mockito.`when`(packageName).thenReturn(pkg) }
                    val ev = Mockito.mock(android.view.accessibility.AccessibilityEvent::class.java)
                    Mockito.`when`(ev.packageName).thenReturn(pkg)
                    Mockito.`when`(ev.eventType).thenReturn(android.view.accessibility.AccessibilityEvent.TYPE_WINDOW_CONTENT_CHANGED)
                    Mockito.`when`(ev.source).thenReturn(root)
                    capture.onAccessibilityEvent(ev, { root }, nowMs = System.currentTimeMillis())
                }
            }.onFailure { errors += it }
        }
        val t2 = Thread {
            runCatching {
                repeat(150) { i ->
                    enabled.set(i % 2 == 0)
                    capture.cancelDisabledTrailing()
                }
            }.onFailure { errors += it }
        }
        t1.start()
        t2.start()
        t1.join(10_000)
        t2.join(10_000)
        // Kimi Code (#1464): a deadlock must fail the test, not pass after the join timeouts.
        assertFalse("schedule thread still running after 10s (deadlock?)", t1.isAlive)
        assertFalse("cancelDisabledTrailing thread still running after 10s (deadlock?)", t2.isAlive)
        assertTrue("Expected zero concurrency errors, got $errors", errors.isEmpty())
    }

    @Test
    fun `every non-whatsapp app queues selected multiline text as separate lines`() {
        // Mutant: do not split the selected candidate and every app enqueues one diluted block.
        val packages = mapOf(
            "instagram" to "com.instagram.android",
            "tiktok" to "com.zhiliaoapp.musically",
            "snapchat" to "com.snapchat.android",
            "twitter" to "com.twitter.android",
            "discord" to "com.discord",
            "roblox" to "com.roblox.client",
            "line" to "jp.naver.line.android",
            "youtube" to "com.google.android.youtube",
            "telegram" to "org.telegram.messenger",
            "reddit" to "com.reddit.frontpage",
            "messenger" to "com.facebook.orca",
            "facebook" to "com.facebook.katana",
            "facebook_lite" to "com.facebook.lite",
        )
        assertEquals(MonitoredApps.APP_KEYS - "whatsapp", packages.keys)
        for ((appKey, packageId) in packages) {
            val queue = mockQueue()
            val rules = Mockito.mock(RuleRepository::class.java)
            Mockito.`when`(rules.socialMonitoringEnabled(appKey)).thenReturn(true)
            val context = Mockito.mock(Context::class.java)
            Mockito.`when`(context.filesDir).thenReturn(File(System.getProperty("java.io.tmpdir")))
            val capture = SocialCapture(rules, queue, realConsent(), context, Mockito.mock(com.familyshield.agent.data.AgentSettings::class.java), kotlinx.coroutines.Dispatchers.Unconfined)
            val root = node(null, "$packageId:id/root", children = listOf(
                node("Peer", "$packageId:id/contact"),
                node("safe context\nharmful line", "$packageId:id/message"),
            ))

            fire(capture, packageId, root)

            assertEquals(appKey, listOf("safe context", "harmful line"), enqueueInvocations(queue).map { it.arguments[2] })
        }
    }

    @Test
    fun `a line carries the moment it was read, not the moment its turn came`() {
        // ADR-0094 §5: a parent may switch the app off and on while the line waits for its turn.
        val packages = mapOf("whatsapp" to "com.whatsapp", "instagram" to "com.instagram.android")
        for ((appKey, packageId) in packages) {
            val queue = mockQueue()
            var moment = 777L
            var under = SocialScanQueue.ReadUnder("p1", 4)
            Mockito.`when`(queue.readMoment(appKey)).thenAnswer { moment }
            Mockito.`when`(queue.readUnder()).thenAnswer { under }
            val rules = Mockito.mock(RuleRepository::class.java)
            Mockito.`when`(rules.socialMonitoringEnabled(appKey)).thenReturn(true)
            val context = Mockito.mock(Context::class.java)
            Mockito.`when`(context.filesDir).thenReturn(File(System.getProperty("java.io.tmpdir")))
            val turns = ArrayDeque<Runnable>()
            val later = object : kotlinx.coroutines.CoroutineDispatcher() {
                override fun dispatch(context: kotlin.coroutines.CoroutineContext, block: Runnable) { turns += block }
            }
            val capture = SocialCapture(rules, queue, realConsent(), context, Mockito.mock(com.familyshield.agent.data.AgentSettings::class.java), later)
            val root = if (appKey == "whatsapp") {
                node(null, "com.whatsapp:id/conversation_text_row", children = listOf(
                    node("Peer", "com.whatsapp:id/conversation_contact_name"),
                    node("hello there", "com.whatsapp:id/message_text"),
                ))
            } else {
                node(null, "$packageId:id/root", children = listOf(
                    node("Peer", "$packageId:id/contact"),
                    node("hello there", "$packageId:id/message"),
                ))
            }

            fire(capture, packageId, root)
            assertTrue("$appKey: still waiting", enqueueInvocations(queue).isEmpty())
            moment = 999L
            under = SocialScanQueue.ReadUnder("p2", 6)
            while (turns.isNotEmpty()) turns.removeFirst().run()

            val calls = enqueueInvocations(queue)
            assertEquals(appKey, listOf("enqueueDurable"), calls.map { it.method.name })
            assertEquals(appKey, listOf(777L), calls.map { it.arguments[14] })
            assertEquals(appKey, listOf(SocialScanQueue.ReadUnder("p1", 4)), calls.map { it.arguments[15] })
        }
    }

    @Test
    fun `non whatsapp identical split lines survive real queue and redraw adds none`() = runBlocking {
        // Mutant: enqueue split lines without occurrence IDs and the real queue retains only the first.
        val rows = CopyOnWriteArrayList<PendingScanEntity>()
        val occurrenceMarkers = mutableSetOf<Pair<String, String>>()
        val dao = object : PendingScanDao {
            private val nextId = java.util.concurrent.atomic.AtomicLong(1L)
            override suspend fun insert(scan: PendingScanEntity): Long {
                val id = nextId.getAndIncrement()
                rows += scan.copy(id = id)
                return id
            }
            override suspend fun insertOccurrenceMarker(
                marker: com.familyshield.agent.data.db.SmsHarvestOccurrenceEntity,
            ): Long = if (occurrenceMarkers.add(marker.stage to marker.occurrenceId)) 1L else -1L
            override suspend fun scanMarksBetween(from: String, until: String): List<String> =
                occurrenceMarkers.filter { it.first == "scan" && it.second >= from && it.second < until }.map { it.second }
            override suspend fun pruneOccurrenceMarkers(stage: String, keep: Int, maxPrunableTs: Long) {}
            override suspend fun oldest(limit: Int): List<PendingScanEntity> = rows.sortedBy { it.createdAt }.take(limit)
            override suspend fun newestForScope(scope: String, notAfter: Long, limit: Int): List<PendingScanEntity> =
                rows.filter { it.scanScope == scope && it.createdAt <= notAfter }.sortedBy { it.createdAt }.takeLast(limit).reversed()
            override suspend fun oldestForScope(scope: String, limit: Int): List<PendingScanEntity> = rows.filter { it.scanScope == scope }.sortedBy { it.createdAt }.take(limit)
            override suspend fun delete(id: Long) { rows.removeIf { it.id == id } }
            override suspend fun bumpAttempts(id: Long) {}
            override suspend fun deleteOldestOfFullestChat(): Int = 0
            override suspend fun apps(): List<String> = emptyList()
            override suspend fun purge(olderThanMs: Long, maxAttempts: Int): Int = 0
            override suspend fun count(): Int = rows.size
            override suspend fun setEventId(id: Long, eventId: String) = Unit
            override suspend fun countForScope(scope: String): Int = rows.count { it.scanScope == scope }
            override suspend fun deleteOtherScopes(scope: String): Int { val n = rows.count { it.scanScope != scope }; rows.removeIf { it.scanScope != scope }; return n }
            override suspend fun deleteForAppUpTo(app: String, upTo: Long): Int = 0
            override suspend fun newestOf(app: String): Long? = null
            override suspend fun deleteForApp(app: String): Int { val n = rows.count { it.app == app }; rows.removeIf { it.app == app }; return n }
            override suspend fun deleteAll(): Int { val n = rows.size; rows.clear(); return n }
        }
        val rules = Mockito.mock(RuleRepository::class.java)
        Mockito.`when`(rules.socialMonitoringEnabled("instagram")).thenReturn(true)
        val settings = Mockito.mock(com.familyshield.agent.data.AgentSettings::class.java)
        val pairedDecision = com.familyshield.agent.setup.PairingDecision(
            state = com.familyshield.agent.setup.PairingLifecycleState.PAIRED,
            canSignAndUpload = true,
            managed = com.familyshield.agent.setup.ManagedDecision.MANAGED,
            mayCollect = true,
            scanScopeDecision = com.familyshield.agent.setup.ScanScopeDecision.Value("child:dev"),
            collectScope = "child:dev",
        )
        Mockito.`when`(settings.classifyPairingState(Mockito.any(), Mockito.any())).thenReturn(pairedDecision)
        val context = Mockito.mock(Context::class.java)
        Mockito.`when`(context.filesDir).thenReturn(File(System.getProperty("java.io.tmpdir")))
        val queue = SocialScanQueue(
            Mockito.mock(com.familyshield.agent.network.ApiService::class.java),
            settings,
            rules,
            dao,
            context,
            realConsent(),
        )
        val capture = SocialCapture(rules, queue, realConsent(), context, settings, kotlinx.coroutines.Dispatchers.Unconfined)
        val packageId = "com.instagram.android"
        val root = node(null, "$packageId:id/root", children = listOf(
            node("Peer", "$packageId:id/contact"),
            node("repeat\nrepeat", "$packageId:id/message"),
        ))

        fire(capture, packageId, root)
        withTimeoutOrNull(5_000) {
            while (rows.size < 2) yield()
        }
        assertEquals(listOf("repeat", "repeat"), rows.map { it.text })

        fire(capture, packageId, root, nowMs = 3_000L)
        withTimeoutOrNull(1_000) {
            while (rows.size < 3) yield()
        }
        assertEquals(2, rows.size)
    }

    @Test
    fun `non whatsapp scroll by one with a repeated line captures the new line`() {
        // Mutant: a blanket same-size/same-counts drop suppresses the repeated A after A scrolls off.
        val queue = mockQueue()
        val rules = Mockito.mock(RuleRepository::class.java)
        Mockito.`when`(rules.socialMonitoringEnabled("instagram")).thenReturn(true)
        val context = Mockito.mock(Context::class.java)
        Mockito.`when`(context.filesDir).thenReturn(File(System.getProperty("java.io.tmpdir")))
        val capture = SocialCapture(
            rules,
            queue,
            realConsent(),
            context,
            Mockito.mock(com.familyshield.agent.data.AgentSettings::class.java),
            kotlinx.coroutines.Dispatchers.Unconfined,
        )
        val packageId = "com.instagram.android"
        val firstRoot = node(null, "$packageId:id/root", children = listOf(
            node("Peer", "$packageId:id/contact"),
            node(null, "$packageId:id/message_list", scrollable = true, children = listOf(
                node("alpha", "$packageId:id/message-a"),
                node("bravo", "$packageId:id/message-b"),
            )),
        ))
        val reorderedRoot = node(null, "$packageId:id/root", children = listOf(
            node("Peer", "$packageId:id/contact"),
            node(null, "$packageId:id/message_list", scrollable = true, children = listOf(
                node("bravo", "$packageId:id/message-b"),
                node("alpha", "$packageId:id/message-a"),
            )),
        ))

        fire(capture, packageId, firstRoot)
        val firstCalls = enqueueInvocations(queue).toList()
        assertEquals(listOf("alpha", "bravo"), firstCalls.map { it.arguments[2] })
        fire(capture, packageId, reorderedRoot, nowMs = 3_000L)
        val reorderedCalls = enqueueInvocations(queue).drop(firstCalls.size)
        assertEquals(listOf("alpha"), reorderedCalls.map { it.arguments[2] })

        val firstIds = firstCalls.associate { it.arguments[2] to it.arguments[5] }
        assertEquals(2, firstIds.values.filterNotNull().toSet().size)
        assertTrue(reorderedCalls.single().arguments[5] != firstIds["alpha"])
    }

    @Test
    fun `non whatsapp redaction collisions admit only the genuinely new candidate`() {
        // Mutant: signing redacted text can suppress the new 3000 or re-alert the shared 2000.
        val queue = mockQueue()
        val rules = Mockito.mock(RuleRepository::class.java)
        Mockito.`when`(rules.socialMonitoringEnabled("instagram")).thenReturn(true)
        val context = Mockito.mock(Context::class.java)
        Mockito.`when`(context.filesDir).thenReturn(File(System.getProperty("java.io.tmpdir")))
        val capture = SocialCapture(
            rules,
            queue,
            realConsent(),
            context,
            Mockito.mock(com.familyshield.agent.data.AgentSettings::class.java),
            kotlinx.coroutines.Dispatchers.Unconfined,
        )
        val packageId = "com.instagram.android"
        val firstRoot = node(null, "$packageId:id/root", children = listOf(
            node("Peer", "$packageId:id/contact"),
            node(null, "$packageId:id/message_list", scrollable = true, children = listOf(
                node("meet 1000", "$packageId:id/message-a"),
                node("meet 2000", "$packageId:id/message-b"),
            )),
        ))
        val laterRoot = node(null, "$packageId:id/root", children = listOf(
            node("Peer", "$packageId:id/contact"),
            node(null, "$packageId:id/message_list", scrollable = true, children = listOf(
                node("meet 2000", "$packageId:id/message-b"),
                node("meet 3000", "$packageId:id/message-c"),
            )),
        ))

        fire(capture, packageId, firstRoot)
        val firstCalls = enqueueInvocations(queue).toList()
        assertEquals(listOf("meet [num]", "meet [num]"), firstCalls.map { it.arguments[2] })
        fire(capture, packageId, laterRoot, nowMs = 3_000L)
        val laterCalls = enqueueInvocations(queue).drop(firstCalls.size)
        assertEquals(listOf("meet [num]"), laterCalls.map { it.arguments[2] })

        val firstSharedId = firstCalls[1].arguments[5]
        val newId = laterCalls.single().arguments[5]
        assertTrue(firstSharedId != null)
        assertTrue(newId != null)
        assertTrue(newId != firstSharedId)
    }

    @Test
    fun `non whatsapp identical text in different contacts gets different occurrence ids`() {
        // Mutant: omitting package/contact from the occurrence ID collides across two independent chats.
        val queue = mockQueue()
        val rules = Mockito.mock(RuleRepository::class.java)
        Mockito.`when`(rules.socialMonitoringEnabled("instagram")).thenReturn(true)
        val context = Mockito.mock(Context::class.java)
        Mockito.`when`(context.filesDir).thenReturn(File(System.getProperty("java.io.tmpdir")))
        val capture = SocialCapture(
            rules,
            queue,
            realConsent(),
            context,
            Mockito.mock(com.familyshield.agent.data.AgentSettings::class.java),
            kotlinx.coroutines.Dispatchers.Unconfined,
        )
        val packageId = "com.instagram.android"
        fun root(contact: String) = node(null, "$packageId:id/root", children = listOf(
            node(contact, "$packageId:id/contact"),
            node(null, "$packageId:id/message_list", scrollable = true, children = listOf(
                node("repeat", "$packageId:id/message"),
            )),
        ))

        fire(capture, packageId, root("Peer A"))
        fire(capture, packageId, root("Peer B"), nowMs = 3_000L)

        val ids = enqueueInvocations(queue).map { it.arguments[5] }
        assertEquals(2, ids.size)
        assertTrue(ids[0] != null)
        assertTrue(ids[0] != ids[1])
    }

    @Test
    fun `same label conversation switch queues candidates without joining screen context`() {
        // Mutant: using the display label as source identity buffers both conversations in one scope.
        val queue = mockQueue()
        val rules = Mockito.mock(RuleRepository::class.java)
        Mockito.`when`(rules.socialMonitoringEnabled("instagram")).thenReturn(true)
        val context = Mockito.mock(Context::class.java)
        Mockito.`when`(context.filesDir).thenReturn(File(System.getProperty("java.io.tmpdir")))
        val capture = SocialCapture(
            rules,
            queue,
            realConsent(),
            context,
            Mockito.mock(com.familyshield.agent.data.AgentSettings::class.java),
            kotlinx.coroutines.Dispatchers.Unconfined,
        )
        val packageId = "com.instagram.android"
        fun root(message: String) = node(null, "$packageId:id/root", children = listOf(
            node("Same Peer", "$packageId:id/contact"),
            node(message, "$packageId:id/message"),
        ))

        fire(capture, packageId, root("first conversation"))
        fire(capture, packageId, root("flagged after same-label switch"), nowMs = 3_000L)

        assertEquals(listOf("first conversation", "flagged after same-label switch"), enqueueInvocations(queue).map { it.arguments[2] })
        assertEquals(0, Mockito.mockingDetails(queue).invocations.count { it.method.name.startsWith("recordContextLine") })
    }

    @Test
    fun `whatsapp capture never reads OSRA app layoutDirection or falls back to whole root bounds (#1708)`() {
        // Mutant (osra-security#148): consulting context.resources.configuration.layoutDirection or
        // falling back to root.getBoundsInScreen fails this row.
        val source = File("src/main/java/com/familyshield/agent/social/SocialCapture.kt").readText()
        assertFalse("SocialCapture must not derive WhatsApp direction from OSRA's app layoutDirection", source.contains("layoutDirection"))
        assertFalse("SocialCapture must not fall back to whole-root bounds for conversation geometry", source.contains("root.getBoundsInScreen"))

        // End-to-end check: whole root has bounds (0..1000) while row and list expose none ->
        // status-tick row stays OUTBOUND and geometry-only row stays UNKNOWN (still scanned).
        val queue = mockQueue()
        val rules = Mockito.mock(RuleRepository::class.java)
        Mockito.`when`(rules.socialMonitoringEnabled("whatsapp")).thenReturn(true)
        val context = Mockito.mock(Context::class.java)
        Mockito.`when`(context.filesDir).thenReturn(File(System.getProperty("java.io.tmpdir")))
        val capture = SocialCapture(rules, queue, realConsent(), context, Mockito.mock(com.familyshield.agent.data.AgentSettings::class.java), kotlinx.coroutines.Dispatchers.Unconfined)
        val header = node("Saved Peer", "com.whatsapp:id/conversation_contact_name")
        val unanchoredRow = node(null, "com.whatsapp:id/conversation_row_text", children = listOf(
            node("unanchored line", "com.whatsapp:id/message_text", boundsLeft = 40, boundsRight = 460),
            node("14:00", "com.whatsapp:id/date"),
        ))
        val tickRow = node(null, "com.whatsapp:id/conversation_row_text", children = listOf(
            node("tick sent line", "com.whatsapp:id/message_text", boundsLeft = 540, boundsRight = 960),
            node("14:01", "com.whatsapp:id/date"),
            node(null, "com.whatsapp:id/status", className = "android.widget.ImageView"),
        ))
        val root = node(null, "com.whatsapp:id/root", children = listOf(header, unanchoredRow, tickRow), boundsLeft = 0, boundsRight = 1000)
        Mockito.`when`(root.findAccessibilityNodeInfosByViewId("com.whatsapp:id/conversation_contact_name")).thenReturn(listOf(header))

        fire(capture, "com.whatsapp", root)

        val enqueued = enqueueInvocations(queue)
        assertEquals(listOf("unanchored line", "tick sent line"), enqueued.map { it.arguments[2] })
        assertEquals(
            listOf(Direction.UNKNOWN, Direction.OUTBOUND),
            enqueued.map { if (it.method.name == "enqueueDurable") it.arguments[9] else it.arguments[8] },
        )
    }

    @Test
    fun `whatsapp read straddling a window state change invalidates links and installs no new link (#1721)`() {
        // Mutant: passing allowWindowLink=true with generationAfter when generationBefore != generationAfter
        // installs a continuity link from the straddling snapshot, causing the later headerless snapshot on
        // window 42 to be swallowed instead of emitted independently.
        val queue = mockQueue()
        val rules = Mockito.mock(RuleRepository::class.java)
        Mockito.`when`(rules.socialMonitoringEnabled("whatsapp")).thenReturn(true)
        val context = Mockito.mock(Context::class.java)
        Mockito.`when`(context.filesDir).thenReturn(File(System.getProperty("java.io.tmpdir")))
        val capture = SocialCapture(
            rules,
            queue,
            realConsent(),
            context,
            Mockito.mock(com.familyshield.agent.data.AgentSettings::class.java),
            kotlinx.coroutines.Dispatchers.Unconfined,
        )
        fun withWindowId(target: AccessibilityNodeInfo, id: Int): AccessibilityNodeInfo = target.apply {
            Mockito.`when`(windowId).thenReturn(id)
        }
        fun waRoot(contact: String?, message: String, winId: Int, onHeaderReread: (() -> Unit)? = null): AccessibilityNodeInfo {
            val bubble = withWindowId(node(message, "com.whatsapp:id/message_text"), winId)
            val date = withWindowId(node("18:42", "com.whatsapp:id/date"), winId)
            val textRow = withWindowId(node(null, "com.whatsapp:id/conversation_text_row", children = listOf(bubble, date)), winId)
            val row = withWindowId(node(null, "com.whatsapp:id/conversation_row_text", children = listOf(textRow)), winId)
            val headerNode = contact?.let { withWindowId(node(it, "com.whatsapp:id/conversation_contact_name"), winId) }
            val root = withWindowId(
                node(null, "com.whatsapp:id/root", children = listOfNotNull(headerNode, row)),
                winId,
            )
            Mockito.`when`(root.packageName).thenReturn("com.whatsapp")
            Mockito.`when`(root.findAccessibilityNodeInfosByViewId("com.whatsapp:id/conversation_contact_name"))
                .thenAnswer {
                    onHeaderReread?.invoke()
                    listOfNotNull(headerNode)
                }
            return root
        }

        // 1. Stable named read on window 42 establishes a named link for "Old Peer".
        val firstRoot = waRoot("Old Peer", "old message", winId = 42)
        fire(capture, "com.whatsapp", firstRoot, nowMs = 1_000L)
        assertEquals(listOf("old message"), enqueueInvocations(queue).map { it.arguments[2] })

        // 2. Second read straddles a TYPE_WINDOW_STATE_CHANGED mid-read: existing link is invalidated,
        //    the straddling snapshot is still processed independently, and NO new link is installed.
        val stateChangedEvent = Mockito.mock(android.view.accessibility.AccessibilityEvent::class.java)
        Mockito.`when`(stateChangedEvent.packageName).thenReturn("com.whatsapp")
        Mockito.`when`(stateChangedEvent.eventType).thenReturn(android.view.accessibility.AccessibilityEvent.TYPE_WINDOW_STATE_CHANGED)
        val straddlingRoot = waRoot("Straddle Peer", "straddle line", winId = 42) {
            capture.onAccessibilityEvent(stateChangedEvent, rootProvider = { null }, nowMs = 3_000L)
        }
        fire(capture, "com.whatsapp", straddlingRoot, nowMs = 3_000L)
        assertEquals(listOf("old message", "straddle line"), enqueueInvocations(queue).map { it.arguments[2] })

        // 3. Subsequent headerless snapshot on window 42 with the same text MUST emit independently
        //    (neither "Old Peer" nor "Straddle Peer" holds an active link after the straddling read).
        val headerlessAfterStraddle = waRoot(null, "straddle line", winId = 42)
        fire(capture, "com.whatsapp", headerlessAfterStraddle, nowMs = 5_000L)
        assertEquals(
            listOf("old message", "straddle line", "straddle line"),
            enqueueInvocations(queue).map { it.arguments[2] },
        )
        // Straddling capture must also keep contactUncertain=true.
        assertEquals(true, enqueueInvocations(queue)[1].arguments[6])
    }

    @Test
    fun `generationAfter and onWindowStateChanged are serialized inside the capture lock (#1721)`() {
        // Mutant: reading generationAfter before `synchronized(lock)` or calling onWindowStateChanged
        // outside `synchronized(lock)` opens a race between trailing reads and accessibility events.
        val source = File("src/main/java/com/familyshield/agent/social/SocialCapture.kt").readText()
        val stateChangedIdx = source.indexOf("eventType == AccessibilityEvent.TYPE_WINDOW_STATE_CHANGED")
        val stateChangedSync = source.indexOf("synchronized(lock)", stateChangedIdx)
        val onWinChangedIdx = source.indexOf("identity.onWindowStateChanged(", stateChangedIdx)
        assertTrue("onWindowStateChanged must run inside synchronized(lock)", stateChangedSync in (stateChangedIdx + 1) until onWinChangedIdx)

        val finallyIdx = source.indexOf("root.recycle()", onWinChangedIdx)
        val acceptSync = source.indexOf("synchronized(lock)", finallyIdx)
        val genAfterIdx = source.indexOf("val generationAfter =", finallyIdx)
        assertTrue("generationAfter must be read inside the acceptance synchronized(lock)", acceptSync in (finallyIdx + 1) until genAfterIdx)
    }

    @Test
    fun `unstable headerless visits with identical text both enqueue`() {
        // Mutant: replacing generationAfter with null for a straddling read suppresses the second visit.
        val queue = mockQueue()
        val rules = Mockito.mock(RuleRepository::class.java)
        Mockito.`when`(rules.socialMonitoringEnabled("whatsapp")).thenReturn(true)
        val capture = SocialCapture(
            rules,
            queue,
            realConsent(),
            Mockito.mock(Context::class.java),
            Mockito.mock(com.familyshield.agent.data.AgentSettings::class.java),
            kotlinx.coroutines.Dispatchers.Unconfined,
        )
        val stateChanged = Mockito.mock(android.view.accessibility.AccessibilityEvent::class.java)
        Mockito.`when`(stateChanged.packageName).thenReturn("com.whatsapp")
        Mockito.`when`(stateChanged.eventType).thenReturn(android.view.accessibility.AccessibilityEvent.TYPE_WINDOW_STATE_CHANGED)

        fun unstableRoot(nowMs: Long): AccessibilityNodeInfo {
            val bubble = node("repeat", "com.whatsapp:id/message_text")
            val date = node("18:42", "com.whatsapp:id/date")
            val textRow = node(null, "com.whatsapp:id/conversation_text_row", children = listOf(bubble, date))
            val row = node(null, "com.whatsapp:id/conversation_row_text", children = listOf(textRow))
            return node(null, "com.whatsapp:id/root", children = listOf(row)).apply {
                Mockito.`when`(packageName).thenReturn("com.whatsapp")
                Mockito.`when`(findAccessibilityNodeInfosByViewId("com.whatsapp:id/conversation_contact_name"))
                    .thenAnswer {
                        capture.onAccessibilityEvent(stateChanged, rootProvider = { null }, nowMs = nowMs)
                        emptyList<AccessibilityNodeInfo>()
                    }
            }
        }

        fire(capture, "com.whatsapp", unstableRoot(1_000L), nowMs = 1_000L)
        fire(capture, "com.whatsapp", unstableRoot(3_000L), nowMs = 3_000L)

        assertEquals(listOf("repeat", "repeat"), enqueueInvocations(queue).map { it.arguments[2] })
    }

    @Test
    fun `production constructor persists after pairing completes`() {
        // Mutant: selecting the store only when initially paired leaves a singleton constructed unpaired nonpersistent.
        val directory = Files.createTempDirectory("social-pairing").toFile()
        val file = File(directory, "visible-capture-v1.bin")
        val context = Mockito.mock(Context::class.java)
        Mockito.`when`(context.filesDir).thenReturn(directory)
        val rules = Mockito.mock(RuleRepository::class.java)
        Mockito.`when`(rules.socialMonitoringEnabled("whatsapp")).thenReturn(true)
        var paired = false
        var pairingListener: ((String?, String?) -> Unit)? = null
        val settings = Mockito.mock(com.familyshield.agent.data.AgentSettings::class.java, org.mockito.stubbing.Answer { invocation ->
            when (invocation.method.name) {
                "isManagedWhenAlreadyActiveSync", "mayCollectSync" -> paired
                "addPairingListener" -> {
                    pairingListener = invocation.getArgument(0) as (String?, String?) -> Unit
                    null
                }
                else -> org.mockito.Answers.RETURNS_DEFAULTS.answer(invocation)
            }
        })
        val capture = SocialCapture(rules, mockQueue(), realConsent(), context, settings, kotlinx.coroutines.Dispatchers.Unconfined)
        fire(capture, "com.whatsapp", chatTree("before pairing"))
        assertFalse(file.exists())

        paired = true
        pairingListener!!.invoke("child", "device")
        fire(capture, "com.whatsapp", chatTree("repeat"))

        assertTrue(file.isFile)
    }

    @Test
    fun `refused durable admission leaves persisted state empty until the next scrape`() {
        // Mutant: committing before enqueueDurable makes the first store.load() nonempty and blocks this retry.
        val directory = Files.createTempDirectory("social-admission").toFile()
        val store = ConversationCaptureFileStore(File(directory, "visible-capture-v1.bin"))
        val results = ArrayDeque<Boolean>().apply {
            add(false)
            add(true)
        }
        val queue = mockQueue(results)
        val rules = Mockito.mock(RuleRepository::class.java)
        Mockito.`when`(rules.socialMonitoringEnabled("whatsapp")).thenReturn(true)
        val capture = persistentCapture(rules, queue, store, persistentHmac())

        fire(capture, "com.whatsapp", chatTree("repeat"))
        assertEquals(emptyList<CaptureConversationState>(), store.load())
        fire(capture, "com.whatsapp", chatTree("repeat"), nowMs = 3_000L)

        assertEquals(2, enqueueInvocations(queue).size)
        assertEquals(1, store.load().size)
    }

    @Test
    fun `a scrape queued before pause admits nothing after the clear`() {
        // Mutant: reading the tracker/generation at coroutine execution time admits the pre-pause scrape.
        val directory = Files.createTempDirectory("social-pause-race").toFile()
        val store = ConversationCaptureFileStore(File(directory, "visible-capture-v1.bin"))
        val queue = mockQueue()
        val rules = Mockito.mock(RuleRepository::class.java)
        Mockito.`when`(rules.socialMonitoringEnabled("whatsapp")).thenReturn(true)
        val dispatcher = HeldDispatcher()
        val capture = persistentCapture(rules, queue, store, persistentHmac(), admissionDispatcher = dispatcher)

        fire(capture, "com.whatsapp", chatTree("pre pause message"))
        assertTrue(enqueueInvocations(queue).isEmpty())
        capture.onMonitoringPaused()
        dispatcher.runNext()

        assertTrue(enqueueInvocations(queue).isEmpty())
        assertEquals(emptyList<CaptureConversationState>(), store.load())
    }

    private class HeldDispatcher : kotlinx.coroutines.CoroutineDispatcher() {
        private val tasks = ArrayDeque<Runnable>()
        override fun dispatch(context: kotlin.coroutines.CoroutineContext, block: Runnable) {
            tasks += block
        }
        fun runNext() {
            tasks.removeFirst().run()
        }
    }

    private fun persistentHmac() = CaptureHmac { value ->
        val mac = javax.crypto.Mac.getInstance("HmacSHA256")
        mac.init(javax.crypto.spec.SecretKeySpec("persistent-test-key".toByteArray(), "HmacSHA256"))
        mac.doFinal(value.toByteArray()).joinToString("") { "%02x".format(it) }
    }

    private fun persistentCapture(
        rules: RuleRepository,
        queue: SocialScanQueue,
        store: ConversationCaptureStateStore,
        hmac: CaptureHmac,
        settings: com.familyshield.agent.data.AgentSettings = Mockito.mock(com.familyshield.agent.data.AgentSettings::class.java),
        admissionDispatcher: kotlinx.coroutines.CoroutineDispatcher = kotlinx.coroutines.Dispatchers.Unconfined,
    ): SocialCapture {
        val context = Mockito.mock(Context::class.java)
        Mockito.`when`(context.filesDir).thenReturn(File(System.getProperty("java.io.tmpdir")))
        return SocialCapture(rules, queue, realConsent(), context, settings, store, hmac, admissionDispatcher)
    }

    @Test
    fun `whatsapp restart redraw queues zero and appended repeat gets a fresh occurrence`() {
        val directory = Files.createTempDirectory("social-restart-wa").toFile()
        val store = ConversationCaptureFileStore(File(directory, "visible-capture-v1.bin"))
        val hmac = persistentHmac()
        val rules = Mockito.mock(RuleRepository::class.java)
        Mockito.`when`(rules.socialMonitoringEnabled("whatsapp")).thenReturn(true)
        val firstQueue = mockQueue()
        val first = persistentCapture(rules, firstQueue, store, hmac)
        fire(first, "com.whatsapp", chatTree("repeat"))
        val firstId = enqueueInvocations(firstQueue).single().arguments[5]

        val restartedQueue = mockQueue()
        val restarted = persistentCapture(rules, restartedQueue, store, hmac)
        fire(restarted, "com.whatsapp", chatTree("repeat"), nowMs = 2_000L)
        assertEquals(0, enqueueInvocations(restartedQueue).size)

        fire(restarted, "com.whatsapp", chatTree("repeat\nrepeat"), nowMs = 5_000L)
        val appended = enqueueInvocations(restartedQueue).single()
        assertEquals("repeat", appended.arguments[2])
        assertTrue(appended.arguments[5] != firstId)
    }

    @Test
    fun `non whatsapp restart redraw queues zero and appended repeat gets a fresh occurrence`() {
        val directory = Files.createTempDirectory("social-restart-generic").toFile()
        val store = ConversationCaptureFileStore(File(directory, "visible-capture-v1.bin"))
        val hmac = persistentHmac()
        val rules = Mockito.mock(RuleRepository::class.java)
        Mockito.`when`(rules.socialMonitoringEnabled("instagram")).thenReturn(true)
        val packageId = "com.instagram.android"
        val line = "repeat concerning message longer than thirty two chars"
        fun root(messages: List<String>) = node(null, "$packageId:id/root", children = listOf(
            node("Peer", "$packageId:id/contact"),
            node(null, "$packageId:id/message_list", scrollable = true, children = messages.map { node(it, "$packageId:id/message") }),
        ))
        val firstQueue = mockQueue()
        val first = persistentCapture(rules, firstQueue, store, hmac)
        fire(first, packageId, root(listOf(line)))
        val firstId = enqueueInvocations(firstQueue).single().arguments[5]

        val restartedQueue = mockQueue()
        val restarted = persistentCapture(rules, restartedQueue, store, hmac)
        fire(restarted, packageId, root(listOf(line)), nowMs = 2_000L)
        assertEquals(0, enqueueInvocations(restartedQueue).size)

        fire(restarted, packageId, root(listOf("$line\n$line")), nowMs = 5_000L)
        val appended = enqueueInvocations(restartedQueue).single()
        assertEquals(line, appended.arguments[2])
        assertTrue(appended.arguments[5] != firstId)
    }

    @Test
    fun `pause opt out and re-pair remove persisted capture state`() {
        val directory = Files.createTempDirectory("social-invalidate").toFile()
        val file = File(directory, "visible-capture-v1.bin")
        val store = ConversationCaptureFileStore(File(directory, "visible-capture-v1.bin"))
        val hmac = persistentHmac()
        val rules = Mockito.mock(RuleRepository::class.java)
        Mockito.`when`(rules.socialMonitoringEnabled("whatsapp")).thenReturn(true)
        var pairingListener: ((String?, String?) -> Unit)? = null
        val settings = Mockito.mock(com.familyshield.agent.data.AgentSettings::class.java, org.mockito.stubbing.Answer { invocation ->
            if (invocation.method.name == "addPairingListener") {
                pairingListener = invocation.getArgument(0) as (String?, String?) -> Unit
                null
            } else {
                org.mockito.Answers.RETURNS_DEFAULTS.answer(invocation)
            }
        })

        fun emit(capture: SocialCapture) = fire(capture, "com.whatsapp", chatTree("repeat"))
        val pausedQueue = mockQueue()
        val paused = persistentCapture(rules, pausedQueue, store, hmac, settings)
        emit(paused)
        assertEquals(1, enqueueInvocations(pausedQueue).size)
        assertTrue(file.isFile)
        paused.onMonitoringPaused()
        assertFalse(file.exists())

        val optedOut = persistentCapture(rules, mockQueue(), store, hmac, settings)
        emit(optedOut)
        assertTrue(file.isFile)
        Mockito.`when`(rules.socialMonitoringEnabled("whatsapp")).thenReturn(false)
        emit(optedOut)
        assertEquals(emptyList<CaptureConversationState>(), store.load())

        Mockito.`when`(rules.socialMonitoringEnabled("whatsapp")).thenReturn(true)
        val repaired = persistentCapture(rules, mockQueue(), store, hmac, settings)
        emit(repaired)
        assertTrue(file.isFile)
        pairingListener!!.invoke("child", "device")
        assertFalse(file.exists())
    }
}
