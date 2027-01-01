package com.familyshield.agent.social

import android.content.Context
import android.view.accessibility.AccessibilityEvent
import android.view.accessibility.AccessibilityNodeInfo
import com.familyshield.agent.data.AgentSettings
import com.familyshield.agent.data.ConsentState
import com.familyshield.agent.data.RuleRepository
import java.io.File
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import org.mockito.Mockito

/**
 * osra#2547 (lead 8185686969; Codex osra-security#260): an app's own sign-up pages (phone number,
 * code, email) read as a chat and raised false "concerning message" alerts. The rule: leave a page
 * out only when something on it says that it is not a chat — a page with a text field and no message
 * list at all is a form and nothing from it is kept; a chat has both, the field and the list, also
 * with one single message; a list that cannot be read counts as a chat; a walk that could not see
 * the whole page (budget cut, null child, throwing metadata) proves nothing — in doubt it is read.
 */
class SignUpFormPagesAreNotChats2547Test {

    private fun mockQueue(): SocialScanQueue {
        val sink = object : StagedChatLineSink {
            override fun onLine(line: StagedChatLine) = Unit
            override fun onScopeInvalidated(scope: ConversationScope) = Unit
        }
        return Mockito.mock(SocialScanQueue::class.java, org.mockito.stubbing.Answer { invocation ->
            when {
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
        scrollable: Boolean = false,
        metadataThrows: Boolean = false,
        nullChild: Boolean = false,
    ): AccessibilityNodeInfo = Mockito.mock(AccessibilityNodeInfo::class.java).apply {
        if (metadataThrows) {
            Mockito.`when`(collectionInfo).thenThrow(RuntimeException("metadata unreadable (test)"))
            Mockito.`when`(collectionItemInfo).thenThrow(RuntimeException("metadata unreadable (test)"))
            Mockito.`when`(viewIdResourceName).thenThrow(RuntimeException("metadata unreadable (test)"))
        } else {
            Mockito.`when`(viewIdResourceName).thenReturn(id)
        }
        Mockito.`when`(this.text).thenReturn(text)
        Mockito.`when`(contentDescription).thenReturn(null)
        Mockito.`when`(this.className).thenReturn(className)
        Mockito.`when`(isVisibleToUser).thenReturn(true)
        Mockito.`when`(isEditable).thenReturn(editable)
        Mockito.`when`(isFocused).thenReturn(focused)
        Mockito.`when`(this.isScrollable).thenReturn(scrollable)
        if (nullChild) {
            // A child the walk cannot read at all: the rest of the page is unseen.
            Mockito.`when`(childCount).thenReturn(1)
            Mockito.`when`(getChild(0)).thenReturn(null)
        } else {
            Mockito.`when`(childCount).thenReturn(children.size)
            children.forEachIndexed { index, child ->
                Mockito.`when`(getChild(index)).thenReturn(child)
                Mockito.`when`(child.parent).thenReturn(this)
            }
        }
    }

    private fun realConsent(): ConsentState {
        val settings = Mockito.mock(AgentSettings::class.java)
        val context = Mockito.mock(Context::class.java)
        val prefs = Mockito.mock(android.content.SharedPreferences::class.java)
        Mockito.`when`(prefs.contains(Mockito.anyString())).thenReturn(false)
        Mockito.`when`(context.getSharedPreferences(Mockito.anyString(), Mockito.anyInt())).thenReturn(prefs)
        return ConsentState(settings, context)
    }

    private fun buildCapture(queue: SocialScanQueue, appKey: String): SocialCapture {
        val rules = Mockito.mock(RuleRepository::class.java)
        Mockito.`when`(rules.socialMonitoringEnabled(appKey)).thenReturn(true)
        val context = Mockito.mock(Context::class.java)
        Mockito.`when`(context.filesDir).thenReturn(File(System.getProperty("java.io.tmpdir")))
        return SocialCapture(
            rules, queue, realConsent(), context,
            Mockito.mock(AgentSettings::class.java),
            kotlinx.coroutines.Dispatchers.Unconfined,
        )
    }

    private fun fire(
        capture: SocialCapture,
        packageId: String,
        root: AccessibilityNodeInfo,
        nowMs: Long = 1_000L,
    ) {
        val event = Mockito.mock(AccessibilityEvent::class.java)
        Mockito.`when`(event.packageName).thenReturn(packageId)
        Mockito.`when`(event.source).thenReturn(root)
        Mockito.`when`(root.packageName).thenReturn(packageId)
        capture.onAccessibilityEvent(event, nowMs = nowMs)
    }

    /** A form page: title, explanation, one editable field, a button — no list anywhere. */
    private fun formPage(
        packageId: String,
        title: String,
        explanation: String,
        fieldText: String,
        button: String,
        descriptionId: String = "page_description",
    ): AccessibilityNodeInfo =
        node(null, "$packageId:id/root", children = listOf(
            node(title, "$packageId:id/page_title"),
            node(explanation, "$packageId:id/$descriptionId"),
            node(fieldText, "$packageId:id/entry", className = "android.widget.EditText", editable = true),
            node(button, "$packageId:id/action"),
        ))

    /** A chat page: contact title, a scrollable message list, an editable compose field. */
    private fun chatPage(
        packageId: String,
        contact: String,
        messages: List<String>,
        draft: String? = null,
        withField: Boolean = true,
        listScrollable: Boolean = true,
        listMetadataThrows: Boolean = false,
    ): AccessibilityNodeInfo {
        val list = node(null, "$packageId:id/message_list", scrollable = listScrollable, metadataThrows = listMetadataThrows, children =
            messages.map { node(it, "$packageId:id/message_text") })
        val children = mutableListOf(
            node(contact, "$packageId:id/title"),
            list,
        )
        if (withField) {
            children += node(draft ?: "", "$packageId:id/compose", className = "android.widget.EditText", editable = true, focused = draft != null)
        }
        return node(null, "$packageId:id/root", children = children)
    }

    /** The original #958 fixture (SocialCaptureTest): title, two message_text bubbles, a composer. Its message-shaped rows are list evidence. */
    private fun original958Tree(packageId: String): AccessibilityNodeInfo =
        node(null, "$packageId:id/root", children = listOf(
            node("Alex", "$packageId:id/title"),
            node(LONG_BUBBLE, "$packageId:id/message_text"),
            node("hey i got weed after school", "$packageId:id/message_text"),
            node("draft text", "$packageId:id/compose", className = "android.widget.EditText", editable = true),
        ))

    private fun enqueuedTexts(queue: SocialScanQueue) =
        enqueueInvocations(queue).map { it.arguments[2] as String? }

    private fun assertFormSilent(appKey: String, packageId: String, tree: AccessibilityNodeInfo) {
        val queue = mockQueue()
        fire(buildCapture(queue, appKey), packageId, tree)
        assertTrue("a form page must not be captured, got ${enqueuedTexts(queue)}", enqueueInvocations(queue).isEmpty())
    }

    @Test
    fun `telegram phone number page brings no chat alert`() {
        assertFormSilent("telegram", "org.telegram.messenger", formPage(
            "org.telegram.messenger",
            title = "Your Phone",
            explanation = "Please confirm your country code and enter your phone number.",
            fieldText = "+1 555 010 12",
            button = "Done",
            descriptionId = "error_message",
        ))
    }

    @Test
    fun `telegram code page brings no chat alert`() {
        assertFormSilent("telegram", "org.telegram.messenger", formPage(
            "org.telegram.messenger",
            title = "Verification code",
            explanation = "We have sent you an SMS with the code.",
            fieldText = "1 2 3 4 5",
            button = "Next",
        ))
    }

    @Test
    fun `telegram email page brings no chat alert`() {
        assertFormSilent("telegram", "org.telegram.messenger", formPage(
            "org.telegram.messenger",
            title = "Add Email",
            explanation = "Add an email address so you can reset your password.",
            fieldText = "name@example.com",
            button = "Continue",
        ))
    }

    @Test
    fun `a chat with one message is still captured`() {
        val queue = mockQueue()
        fire(buildCapture(queue, "telegram"), "org.telegram.messenger", chatPage("org.telegram.messenger", "Alex", listOf("only message")))

        assertEquals(listOf("only message"), enqueuedTexts(queue))
    }

    @Test
    fun `a chat whose list has only its class name is still captured`() {
        for (listClass in listOf(
            "androidx.recyclerview.widget.RecyclerView",
            "android.widget.ListView",
            "android.widget.GridView",
        )) {
            val packageId = "org.telegram.messenger"
            val queue = mockQueue()
            val tree = node(null, "$packageId:id/root", children = listOf(
                node("Alex", "$packageId:id/title"),
                node(null, "$packageId:id/list", className = listClass, children = listOf(
                    node("class-only list evidence", "$packageId:id/row_text"),
                )),
                node("", "$packageId:id/compose", className = "android.widget.EditText", editable = true),
            ))
            fire(buildCapture(queue, "telegram"), packageId, tree)

            assertEquals(listClass, listOf("class-only list evidence"), enqueuedTexts(queue))
        }
    }

    @Test
    fun `a sign up form inside ScrollView still brings no chat alert`() {
        val packageId = "org.telegram.messenger"
        val form = node(null, "$packageId:id/scroll", className = "android.widget.ScrollView", children = listOf(
            node("Your Phone", "$packageId:id/page_title"),
            node("+1 555 010 12", "$packageId:id/entry", className = "android.widget.EditText", editable = true),
            node("Done", "$packageId:id/action"),
        ))
        assertFormSilent("telegram", packageId, form)
    }

    @Test
    fun `a form followed 100ms later by a chat gives the slot back`() {
        val packageId = "org.telegram.messenger"
        val queue = mockQueue()
        val capture = buildCapture(queue, "telegram")
        fire(capture, packageId, formPage(
            packageId,
            title = "Your Phone",
            explanation = "Please enter your phone number.",
            fieldText = "+1 555 010 12",
            button = "Done",
        ))
        assertTrue(enqueueInvocations(queue).isEmpty())

        fire(
            capture,
            packageId,
            chatPage(packageId, "Alex", listOf("message immediately after the form")),
            nowMs = 1_100L,
        )

        assertEquals(listOf("message immediately after the form"), enqueuedTexts(queue))
    }

    @Test
    fun `a chat with a very short contact name is still captured`() {
        val queue = mockQueue()
        fire(buildCapture(queue, "telegram"), "org.telegram.messenger", chatPage("org.telegram.messenger", "Al", listOf("are you around today")))

        assertEquals(listOf("are you around today"), enqueuedTexts(queue))
    }

    @Test
    fun `a chat with only a draft in the field is still captured without the draft`() {
        val queue = mockQueue()
        fire(
            buildCapture(queue, "telegram"), "org.telegram.messenger",
            chatPage("org.telegram.messenger", "Alex", listOf("where are you"), draft = "unsent draft reply"),
        )

        assertEquals(listOf("where are you"), enqueuedTexts(queue))
    }

    @Test
    fun `a channel without a text field is still captured`() {
        val queue = mockQueue()
        fire(
            buildCapture(queue, "telegram"), "org.telegram.messenger",
            chatPage("org.telegram.messenger", "OSRA News", listOf("the new build is out"), withField = false),
        )

        assertEquals(listOf("the new build is out"), enqueuedTexts(queue))
    }

    @Test
    fun `a list that cannot be read still counts as a chat`() {
        // The list container is scrollable but exposes no CollectionInfo, so its item count cannot
        // be read — under the rule the page still counts as a chat and is read.
        val queue = mockQueue()
        fire(
            buildCapture(queue, "telegram"), "org.telegram.messenger",
            chatPage("org.telegram.messenger", "Alex", listOf("message while the list is unreadable"), listScrollable = true),
        )

        assertEquals(listOf("message while the list is unreadable"), enqueuedTexts(queue))
    }

    @Test
    fun `a list whose metadata getter throws still counts as a chat`() {
        // Missing metadata (null) and an actual read failure (a throwing getter) are different cases;
        // both leave the page in doubt, and in doubt it is read.
        val queue = mockQueue()
        fire(
            buildCapture(queue, "telegram"), "org.telegram.messenger",
            chatPage("org.telegram.messenger", "Alex", listOf("message while the metadata throws"), listMetadataThrows = true),
        )

        assertEquals(listOf("message while the metadata throws"), enqueuedTexts(queue))
    }

    @Test
    fun `a form-shaped page with throwing metadata is read, not dropped`() {
        // The field's view id cannot be read: the walk cannot prove the absence of a list, so this is
        // not a proven form and the page is read.
        val queue = mockQueue()
        val tree = node(null, "org.telegram.messenger:id/root", children = listOf(
            node("Your Phone", "org.telegram.messenger:id/page_title"),
            node("+1 555 010 12", "org.telegram.messenger:id/entry", className = "android.widget.EditText", editable = true, metadataThrows = true),
        ))
        fire(buildCapture(queue, "telegram"), "org.telegram.messenger", tree)

        assertTrue("an unproven form must be read, got nothing", enqueueInvocations(queue).isNotEmpty())
    }

    @Test
    fun `a form-shaped page with an unread child is read, not dropped`() {
        val queue = mockQueue()
        val tree = node(null, "org.telegram.messenger:id/root", children = listOf(
            node("Your Phone", "org.telegram.messenger:id/page_title"),
            node("+1 555 010 12", "org.telegram.messenger:id/entry", className = "android.widget.EditText", editable = true),
            node(null, "org.telegram.messenger:id/unread_branch", nullChild = true),
        ))
        fire(buildCapture(queue, "telegram"), "org.telegram.messenger", tree)

        assertTrue("a page whose walk could not see every child must be read, got nothing", enqueueInvocations(queue).isNotEmpty())
    }

    @Test
    fun `a form-shaped page cut short by the character budget is read, not dropped`() {
        // Enough text to exceed MAX_CAPTURE_CHARS before the field is reached: the rest of the page is
        // unseen, so "no list" is unproven and the page is read.
        val filler = (1..30).map { node("x".repeat(200) + " filler $it", "org.telegram.messenger:id/filler$it") }
        val queue = mockQueue()
        // The field comes first, so the walk sees it; the budget then cuts the rest of the page away.
        val tree = node(null, "org.telegram.messenger:id/root", children = listOf(
            node("+1 555 010 12", "org.telegram.messenger:id/entry", className = "android.widget.EditText", editable = true),
        ) + filler)
        fire(buildCapture(queue, "telegram"), "org.telegram.messenger", tree)

        assertTrue("a page whose walk was cut by the budget must be read, got nothing", enqueueInvocations(queue).isNotEmpty())
    }

    /**
     * Codex osra-security#260: the same fixtures with and without the check, over the whole matrix.
     * expectedOn/expectedOff are the exact enqueued texts; null means "non-empty" (the shape only
     * matters, not which candidate the unchanged heuristics pick).
     */
    private class MatrixCase(
        val appKey: String,
        val packageId: String,
        val buildTree: () -> AccessibilityNodeInfo,
        val expectedOn: List<String>?,
        val expectedOff: List<String>?,
    )

    private fun matrixCases(): List<MatrixCase> {
        val tg = "org.telegram.messenger"
        val forms = listOf(
            MatrixCase("telegram", tg, { formPage(tg, "Your Phone", "Please confirm your country code and enter your phone number.", "+1 555 010 12", "Done", descriptionId = "error_message") }, emptyList(), null),
            MatrixCase("telegram", tg, { formPage(tg, "Verification code", "We have sent you an SMS with the code.", "1 2 3 4 5", "Next") }, emptyList(), null),
            MatrixCase("telegram", tg, { formPage(tg, "Add Email", "Add an email address so you can reset your password.", "name@example.com", "Continue") }, emptyList(), null),
            MatrixCase("discord", "com.discord", { formPage("com.discord", "Phone Number", "Add a phone number to keep your account safe.", "+1 555 010 99", "Continue") }, emptyList(), null),
            MatrixCase("line", "jp.naver.line.android", { formPage("jp.naver.line.android", "Add Email", "Register an email address.", "name@example.com", "OK") }, emptyList(), null),
        )
        val chats = listOf(
            // The original #958 tree: its message rows are list evidence, so the result is identical
            // with and without the check — only the five form cases differ between configurations.
            MatrixCase("instagram", "com.instagram.android", { original958Tree("com.instagram.android") },
                listOf(LONG_BUBBLE, "hey i got weed after school"), listOf(LONG_BUBBLE, "hey i got weed after school")),
            MatrixCase("telegram", tg, { chatPage(tg, "Alex", listOf("only message")) }, listOf("only message"), listOf("only message")),
            MatrixCase("telegram", tg, { chatPage(tg, "Al", listOf("are you around today")) }, listOf("are you around today"), listOf("are you around today")),
            MatrixCase("telegram", tg, { chatPage(tg, "Alex", listOf("where are you"), draft = "unsent draft reply") }, listOf("where are you"), listOf("where are you")),
            MatrixCase("telegram", tg, { chatPage(tg, "OSRA News", listOf("the new build is out"), withField = false) }, listOf("the new build is out"), listOf("the new build is out")),
            MatrixCase("telegram", tg, { chatPage(tg, "Alex", listOf("message while the list is unreadable")) }, listOf("message while the list is unreadable"), listOf("message while the list is unreadable")),
            MatrixCase("telegram", tg, { chatPage(tg, "Alex", listOf("message while the metadata throws"), listMetadataThrows = true) }, listOf("message while the metadata throws"), listOf("message while the metadata throws")),
        )
        val uncertain = listOf(
            // Unproven form shapes: read with the check on AND off (null = non-empty).
            MatrixCase("telegram", tg, {
                node(null, "$tg:id/root", children = listOf(
                    node("Your Phone", "$tg:id/page_title"),
                    node("+1 555 010 12", "$tg:id/entry", className = "android.widget.EditText", editable = true, metadataThrows = true),
                ))
            }, null, null),
            MatrixCase("telegram", tg, {
                node(null, "$tg:id/root", children = listOf(
                    node("Your Phone", "$tg:id/page_title"),
                    node("+1 555 010 12", "$tg:id/entry", className = "android.widget.EditText", editable = true),
                    node(null, "$tg:id/unread_branch", nullChild = true),
                ))
            }, null, null),
            MatrixCase("telegram", tg, {
                node(null, "$tg:id/root", children = listOf(
                    node("+1 555 010 12", "$tg:id/entry", className = "android.widget.EditText", editable = true),
                ) + (1..30).map { node("x".repeat(200) + " filler $it", "$tg:id/filler$it") })
            }, null, null),
        )
        return forms + chats + uncertain
    }

    @Test
    fun `the full matrix with and without the check`() {
        for (enabled in listOf(true, false)) {
            SocialHeuristics.formPageFilterEnabled = enabled
            try {
                matrixCases().forEachIndexed { index, case ->
                    val queue = mockQueue()
                    fire(buildCapture(queue, case.appKey), case.packageId, case.buildTree())
                    val expected = if (enabled) case.expectedOn else case.expectedOff
                    if (expected == null) {
                        assertTrue("case $index (check=$enabled) should be read, got nothing", enqueueInvocations(queue).isNotEmpty())
                    } else {
                        assertEquals("case $index (check=$enabled)", expected, enqueuedTexts(queue))
                    }
                }
            } finally {
                SocialHeuristics.formPageFilterEnabled = true
            }
        }
    }

    private companion object {
        const val LONG_BUBBLE = "Hey, how was school today and did you finish the science assignment?"
    }
}
