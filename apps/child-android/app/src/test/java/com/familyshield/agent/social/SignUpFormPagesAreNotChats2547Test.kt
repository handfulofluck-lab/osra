package com.familyshield.agent.social

import android.content.Context
import android.graphics.Rect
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
 * osra#2547 (lead 8185686969): an app's own sign-up pages (phone number, code, email) read as a
 * chat and raised false "concerning message" alerts. The rule: leave a page out only when
 * something on it says that it is not a chat — a page with a text field and no message list at
 * all is a form and nothing from it is kept; a chat has both, the field and the list, also with
 * one single message; a list that cannot be read counts as a chat; in doubt it is read.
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
        children.forEachIndexed { index, child ->
            Mockito.`when`(getChild(index)).thenReturn(child)
            Mockito.`when`(child.parent).thenReturn(this)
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

    private fun fire(capture: SocialCapture, packageId: String, root: AccessibilityNodeInfo) {
        val event = Mockito.mock(AccessibilityEvent::class.java)
        Mockito.`when`(event.packageName).thenReturn(packageId)
        Mockito.`when`(event.source).thenReturn(root)
        Mockito.`when`(root.packageName).thenReturn(packageId)
        capture.onAccessibilityEvent(event, nowMs = 1_000L)
    }

    /** A form page: title, explanation, one editable field, a button — no list anywhere. */
    private fun formPage(packageId: String, title: String, explanation: String, fieldText: String, button: String): AccessibilityNodeInfo =
        node(null, "$packageId:id/root", children = listOf(
            node(title, "$packageId:id/page_title"),
            node(explanation, "$packageId:id/page_description"),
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
    ): AccessibilityNodeInfo {
        val list = node(null, "$packageId:id/message_list", scrollable = listScrollable, children =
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

    private fun enqueuedTexts(queue: SocialScanQueue) =
        enqueueInvocations(queue).map { it.arguments[2] as String? }

    @Test
    fun `telegram phone number page brings no chat alert`() {
        val queue = mockQueue()
        val capture = buildCapture(queue, "telegram")

        fire(capture, "org.telegram.messenger", formPage(
            "org.telegram.messenger",
            title = "Your Phone",
            explanation = "Please confirm your country code and enter your phone number.",
            fieldText = "+1 555 010 12",
            button = "Done",
        ))

        assertTrue("a form page must not be captured, got ${enqueuedTexts(queue)}", enqueueInvocations(queue).isEmpty())
    }

    @Test
    fun `telegram code page brings no chat alert`() {
        val queue = mockQueue()
        val capture = buildCapture(queue, "telegram")

        fire(capture, "org.telegram.messenger", formPage(
            "org.telegram.messenger",
            title = "Verification code",
            explanation = "We have sent you an SMS with the code.",
            fieldText = "1 2 3 4 5",
            button = "Next",
        ))

        assertTrue("a form page must not be captured, got ${enqueuedTexts(queue)}", enqueueInvocations(queue).isEmpty())
    }

    @Test
    fun `telegram email page brings no chat alert`() {
        val queue = mockQueue()
        val capture = buildCapture(queue, "telegram")

        fire(capture, "org.telegram.messenger", formPage(
            "org.telegram.messenger",
            title = "Add Email",
            explanation = "Add an email address so you can reset your password.",
            fieldText = "name@example.com",
            button = "Continue",
        ))

        assertTrue("a form page must not be captured, got ${enqueuedTexts(queue)}", enqueueInvocations(queue).isEmpty())
    }

    @Test
    fun `a chat with one message is still captured`() {
        val queue = mockQueue()
        val capture = buildCapture(queue, "telegram")

        fire(capture, "org.telegram.messenger", chatPage("org.telegram.messenger", "Alex", listOf("only message")))

        assertEquals(listOf("only message"), enqueuedTexts(queue))
    }

    @Test
    fun `a chat with a very short contact name is still captured`() {
        val queue = mockQueue()
        val capture = buildCapture(queue, "telegram")

        fire(capture, "org.telegram.messenger", chatPage("org.telegram.messenger", "Al", listOf("are you around today")))

        assertEquals(listOf("are you around today"), enqueuedTexts(queue))
    }

    @Test
    fun `a chat with only a draft in the field is still captured without the draft`() {
        val queue = mockQueue()
        val capture = buildCapture(queue, "telegram")

        fire(
            capture, "org.telegram.messenger",
            chatPage("org.telegram.messenger", "Alex", listOf("where are you"), draft = "unsent draft reply"),
        )

        assertEquals(listOf("where are you"), enqueuedTexts(queue))
    }

    @Test
    fun `a channel without a text field is still captured`() {
        val queue = mockQueue()
        val capture = buildCapture(queue, "telegram")

        fire(
            capture, "org.telegram.messenger",
            chatPage("org.telegram.messenger", "OSRA News", listOf("the new build is out"), withField = false),
        )

        assertEquals(listOf("the new build is out"), enqueuedTexts(queue))
    }

    @Test
    fun `a list that cannot be read still counts as a chat`() {
        // The list container is scrollable but exposes no CollectionInfo, so its item count cannot
        // be read — under the rule the page still counts as a chat and is read.
        val queue = mockQueue()
        val capture = buildCapture(queue, "telegram")

        fire(
            capture, "org.telegram.messenger",
            chatPage("org.telegram.messenger", "Alex", listOf("message while the list is unreadable"), listScrollable = true),
        )

        assertEquals(listOf("message while the list is unreadable"), enqueuedTexts(queue))
    }

    @Test
    fun `discord phone page brings no chat alert`() {
        val queue = mockQueue()
        val capture = buildCapture(queue, "discord")

        fire(capture, "com.discord", formPage(
            "com.discord",
            title = "Phone Number",
            explanation = "Add a phone number to keep your account safe.",
            fieldText = "+1 555 010 99",
            button = "Continue",
        ))

        assertTrue("a form page must not be captured, got ${enqueuedTexts(queue)}", enqueueInvocations(queue).isEmpty())
    }

    @Test
    fun `line email page brings no chat alert`() {
        val queue = mockQueue()
        val capture = buildCapture(queue, "line")

        fire(capture, "jp.naver.line.android", formPage(
            "jp.naver.line.android",
            title = "Add Email",
            explanation = "Register an email address.",
            fieldText = "name@example.com",
            button = "OK",
        ))

        assertTrue("a form page must not be captured, got ${enqueuedTexts(queue)}", enqueueInvocations(queue).isEmpty())
    }

    @Test
    fun `with the form check off only the form rows go red`() {
        // Mutant control: the same pages with the check disabled — only the form pages may capture;
        // the chat row is unchanged either way.
        SocialHeuristics.formPageFilterEnabled = false
        try {
            val formQueue = mockQueue()
            buildCapture(formQueue, "telegram").let { capture ->
                fire(capture, "org.telegram.messenger", formPage(
                    "org.telegram.messenger",
                    title = "Your Phone",
                    explanation = "Please confirm your country code and enter your phone number.",
                    fieldText = "+1 555 010 12",
                    button = "Done",
                ))
                assertTrue("with the check off the form page is read again, got nothing", enqueueInvocations(formQueue).isNotEmpty())
            }
            val chatQueue = mockQueue()
            buildCapture(chatQueue, "telegram").let { capture ->
                fire(capture, "org.telegram.messenger", chatPage("org.telegram.messenger", "Alex", listOf("only message")))
                assertEquals("the chat row must not change with the check off", listOf("only message"), enqueuedTexts(chatQueue))
            }
        } finally {
            SocialHeuristics.formPageFilterEnabled = true
        }
    }
}
