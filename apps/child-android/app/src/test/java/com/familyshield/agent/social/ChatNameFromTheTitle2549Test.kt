package com.familyshield.agent.social

import android.content.Context
import android.view.accessibility.AccessibilityEvent
import android.view.accessibility.AccessibilityNodeInfo
import com.familyshield.agent.data.AgentSettings
import com.familyshield.agent.data.ConsentState
import com.familyshield.agent.data.RuleRepository
import com.familyshield.agent.social.ConversationCapturePolicy.VisibleNode
import java.io.File
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import org.mockito.Mockito

/**
 * #2549: a day line at the top of the messages was taken for the name of the chat, so the same message rang again under
 * the next day line. The name comes from the title bar, or it is not known; the message is read and sent either way.
 */
class ChatNameFromTheTitle2549Test {

    private fun outside(text: String, top: Int? = null, bottom: Int? = null, button: Boolean = false) = VisibleNode(
        text = text,
        viewIdResourceName = "",
        className = if (button) "android.widget.ImageButton" else "android.widget.TextView",
        isEditable = false,
        isFocused = false,
        fromDescription = button,
        boundsTop = top,
        boundsBottom = bottom,
    )

    private fun inList(text: String, top: Int? = null, bottom: Int? = null) =
        outside(text, top, bottom).copy(insideList = true)

    private val back = outside("Go back", 60, 200, button = true)
    private val message = inList("are you coming to the park later", 900, 980)

    @Test
    fun `the title is the name and the day line above the messages is not, wherever the title stands in the page`() {
        val day = inList("30 December", 260, 300)
        val title = outside("Alex", 80, 140)
        assertEquals("Alex", ChatNamePolicy.nameOf(listOf(back, title, day, message)))
        assertEquals("Alex", ChatNamePolicy.nameOf(listOf(day, message, back, title)))
        assertEquals("without places", "Alex", ChatNamePolicy.nameOf(listOf(inList("Sunday"), inList("hello"), outside("Alex"))))
    }

    @Test
    fun `without a title, or without a list that can be read, the name is not known`() {
        assertNull(ChatNamePolicy.nameOf(listOf(inList("30 December"), inList("Alex"), message)))
        assertNull(ChatNamePolicy.nameOf(listOf(outside("Alex"), outside("are you coming to the park later"))))
        assertNull(ChatNamePolicy.nameOf(listOf(back, message)))
    }

    @Test
    fun `a day, a date, a time, a count or a status is never the name in any of the seven languages`() {
        val never = listOf(
            "Today", "Yesterday", "30 December", "December 30", "Wed, 30 Dec", "12:30", "3 unread messages", "Online", "last seen recently",
            "اليوم", "أمس", "٣٠ ديسمبر", "3 رسائل جديدة", "متصل الآن",
            "Aujourd’hui", "Hier", "le 30 décembre", "2 messages non lus", "En ligne",
            "Bugün", "Dün", "30 Aralık", "5 okunmamış mesaj", "çevrimiçi",
            "آج", "گزشتہ کل", "30 دسمبر", "آن لائن",
            "Hari ini", "Kemarin", "30 Desember", "2 pesan baru", "sedang mengetik",
            "Semalam", "30 Disember", "2 mesej baharu", "dalam talian",
        )
        for (text in never) {
            assertNull(text, ChatNamePolicy.nameOf(listOf(outside("Go back", 60, 200, button = true), outside(text, 80, 140), message)))
            assertNull("$text, without places", ChatNamePolicy.nameOf(listOf(outside(text), message)))
        }
    }

    @Test
    fun `a person whose name is a month or a weekday keeps it in the title bar`() {
        for (name in listOf("May", "April", "Sunday", "Rabu")) {
            assertEquals(name, ChatNamePolicy.nameOf(listOf(back, outside(name, 80, 140), message)))
        }
        for (name in listOf("Sam", "Omar", "ليلى", "Class 7B")) {
            assertEquals(name, ChatNamePolicy.nameOf(listOf(outside(name), message)))
        }
    }

    @Test
    fun `a day drawn over the list or a line under the title bar is not the name`() {
        val drawnOver = outside("Sunday", 230, 280)
        assertNull("alone", ChatNamePolicy.nameOf(listOf(message, drawnOver)))
        assertNull("under the bar", ChatNamePolicy.nameOf(listOf(back, outside("Pinned message", 220, 280), message)))
        assertEquals("Alex", ChatNamePolicy.nameOf(listOf(drawnOver, message, back, outside("Alex", 80, 140))))
    }

    @Test
    fun `each message is still sent, with the title or with no name`() {
        val day = "30 December"
        val text = "are you coming to the park later"
        val rows = mapOf(
            "title before the list" to (page(title = "Alex", lines = listOf(day, text)) to "Alex"),
            "title after the list" to (page(title = "Alex", lines = listOf(day, text), titleLast = true) to "Alex"),
            "no title" to (page(title = null, lines = listOf(day, text)) to null),
            "no readable list" to (page(title = "Alex", lines = listOf(text), list = false) to null),
        )
        for ((row, expected) in rows) {
            val queue = queue()
            fire(capture(queue), expected.first, 1_000L)
            val sent = sent(queue).filter { it.arguments[2] == text }
            assertEquals(row, 1, sent.size)
            assertEquals(row, expected.second, sent.single().arguments[1])
        }
    }

    @Test
    fun `the same message does not ring again when only the day line above it changes`() {
        val queue = queue()
        val capture = capture(queue)
        val text = "are you coming to the park later"
        fire(capture, page("Alex", listOf("Today", text)), 1_000L)
        fire(capture, page("Alex", listOf("Yesterday", text)), 3_000L)
        assertEquals(1, sent(queue).count { it.arguments[2] == text })
    }

    @Test
    fun `the same words in a second chat without a name are sent again`() {
        // Mutant: one bucket for every page without a name joins two chats.
        val queue = queue()
        val capture = capture(queue)
        fire(capture, page(null, listOf("send me a picture")), 1_000L)
        fire(capture, page(null, listOf("send me a picture")), 3_000L)
        assertEquals("the same page stays quiet", 1, sent(queue).size)
        fire(capture, page(null, listOf("Mum", "Football team", "send me a picture")), 5_000L)
        val before = sent(queue).size
        fire(capture, page(null, listOf("send me a picture")), 7_000L)
        val again = sent(queue).drop(before)
        assertEquals(listOf("send me a picture"), again.map { it.arguments[2] })
        assertNotEquals(sent(queue).first().arguments[5], again.single().arguments[5])
    }

    @Test
    fun `two chats without a name that end with the same two lines are both sent`() {
        // Mutant: "two lines in common are enough" takes the second chat for the first one.
        val queue = queue()
        val capture = capture(queue)
        val last = listOf("send me a picture of you right now", "do it")
        fire(capture, page(null, listOf("hello", "who is this") + last), 1_000L)
        assertEquals(last, sent(queue).map { it.arguments[2] })
        fire(capture, page(null, listOf("good morning", "nice game") + last), 3_000L)
        assertEquals("the second chat is checked too", last + last, sent(queue).map { it.arguments[2] })
        assertEquals("four different messages", 4, sent(queue).map { it.arguments[5] }.toSet().size)
    }

    @Test
    fun `the same page of a known chat stays quiet when it is read again`() {
        val queue = queue()
        val capture = capture(queue)
        val lines = listOf("hello", "send me a picture of you right now", "do it")
        fire(capture, page("Alex", lines), 1_000L)
        val first = sent(queue).size
        fire(capture, page("Alex", lines), 3_000L)
        fire(capture, page("Alex", lines), 60_000L)
        assertEquals(2, first)
        assertEquals(first, sent(queue).size)
    }

    @Test
    fun `a page without any list is still read, and a new line on it is sent`() {
        // The control beside the rows with a list: a missing list costs the name, not the message.
        val queue = queue()
        val capture = capture(queue)
        fire(capture, page("Alex", listOf("alpha one", "bravo"), list = false), 1_000L)
        assertEquals(listOf("alpha one", "bravo"), sent(queue).map { it.arguments[2] })
        fire(capture, page("Alex", listOf("alpha one", "bravo"), list = false), 3_000L)
        assertEquals("the same page stays quiet", 2, sent(queue).size)
        fire(capture, page("Alex", listOf("bravo", "charlie two"), list = false), 5_000L)
        assertTrue("the new line", "charlie two" in sent(queue).drop(2).map { it.arguments[2] })
        assertTrue("no name from such a page", sent(queue).all { it.arguments[1] == null })
    }

    @Test
    fun `without a list a short reply is sent, also when the title is longer or stands last`() {
        // Codex, 1 January. Mutant: the first short text is left out as the name although it is the last line.
        fun sentFrom(page: AccessibilityNodeInfo) = queue().also { fire(capture(it), page, 1_000L) }
            .let { queue -> sent(queue).map { it.arguments[1] to it.arguments[2] } }
        for (reply in listOf("help", "hello")) {
            assertEquals(listOf(null to "Alexandra", null to reply), sentFrom(page("Alexandra", listOf(reply), list = false)))
        }
        // Of two short lines either can be the title, in both orders. Mutant: the first of only two lines is left out.
        for (reply in listOf("help", "come to the park")) for (last in listOf(true, false)) {
            val both = sentFrom(page("Alexandra", listOf(reply), titleLast = last, list = false))
            assertEquals("$reply, title last $last", setOf<Pair<Any?, Any?>>(null to "Alexandra", null to reply), both.toSet())
            assertEquals("each once", 2, both.size)
        }
        val long = "a line that is too long to be the name of anybody"
        assertEquals("a long line is no title", listOf<Pair<Any?, Any?>>(null to long), sentFrom(page("Alexandra", listOf(long), list = false)))
        val lines = listOf("come to the park", "help")
        assertTrue("help after a longer line, no title", (null to "help") in sentFrom(page(null, lines, list = false)))
        val titleLast = sentFrom(page("Alexandra", lines, titleLast = true, list = false))
        assertTrue("the title stands last", lines.all { (null to it) in titleLast })
        assertEquals("with a list only the reply", listOf<Pair<Any?, Any?>>("Alexandra" to "help"), sentFrom(page("Alexandra", listOf("help"))))
    }

    @Test
    fun `without a list a title beside a button of the top line is never sent, and without that proof nothing is lost`() {
        val title = outside("Alexandra", 80, 140)
        val reply = outside("help", 900, 980)
        fun picked(vararg page: VisibleNode, drafts: List<String> = emptyList()) =
            ChatNamePolicy.messagesOf(page.toList(), ChatNamePolicy.nameOf(page.toList()), drafts)
        assertEquals(listOf("help"), picked(back, title, reply))
        assertEquals("the title last", listOf("help"), picked(reply, back, title))
        assertEquals("the same word as a message", listOf("Alexandra"), picked(back, title, outside("Alexandra", 900, 980)))
        assertEquals("no button", listOf("Alexandra", "help"), picked(title, reply))
        assertEquals("no places", listOf("Alexandra", "help"), picked(outside("Alexandra"), reply.copy(boundsTop = null, boundsBottom = null)))
        assertEquals("nothing else on the page", listOf("Alexandra"), picked(title, back).filter { it == "Alexandra" })
        val draft = outside("not sent yet", 1_000, 1_080).copy(isEditable = true)
        assertEquals("the box to write in", listOf("help"), picked(back, title, reply, draft, drafts = listOf("not sent yet")))
    }

    @Test
    fun `without a list a button never takes the place of a message, and a message on a button is checked`() {
        // Codex, 1 January. Mutant: the description of the back button counts as a line of the page.
        fun button(text: String, described: Boolean, kind: String) =
            outside(text, button = described).copy(className = "android.widget.$kind")
        fun picked(vararg page: VisibleNode) = ChatNamePolicy.messagesOf(page.toList(), null, emptyList())
        val title = outside("Alexandra")
        val reply = outside("help")
        for (kind in listOf("Button", "ImageButton", "ImageView")) {
            val arrow = button("Back", described = true, kind = kind)
            for (page in listOf(arrayOf(reply, arrow, title), arrayOf(title, arrow, reply), arrayOf(arrow, title, reply), arrayOf(reply, title, arrow))) {
                assertEquals(kind, setOf("help", "Alexandra"), picked(*page).toSet())
            }
            val long = "Back to the page with all of your conversations"
            assertTrue("$kind, a long description", "help" in picked(reply, button(long, described = true, kind = kind), title))
        }
        assertTrue("text of its own", "meet me" in picked(title, reply, button("meet me", described = false, kind = "Button")))
        val row = "are you coming to the park later today"
        assertTrue("a whole message as a description", row in picked(title, reply, button(row, described = true, kind = "Button")))
    }

    @Test
    fun `rows whose ids name a message are the list where the app shows none, the box and its button are not`() {
        fun chat(vararg rows: AccessibilityNodeInfo) = queue().also {
            fire(capture(it), node(null, listOf(node("Send", id = "$TELEGRAM:id/send_message", button = true), node("Alex")) + rows), 1_000L)
        }
        val named = sent(chat(node("alpha one", id = "$TELEGRAM:id/message_text"), node("bravo", id = "$TELEGRAM:id/message_text")))
        assertEquals(listOf("Alex", "Alex"), named.map { it.arguments[1] })
        assertEquals(listOf("alpha one", "bravo"), named.map { it.arguments[2] })
        val item = Mockito.mock(AccessibilityNodeInfo.CollectionItemInfo::class.java)
        val rows = listOf("alpha one", "bravo").map { text -> node(text).also { Mockito.`when`(it.collectionItemInfo).thenReturn(item) } }
        assertEquals("rows of a list by their place", listOf("Alex", "Alex"), sent(chat(*rows.toTypedArray())).map { it.arguments[1] })
        val unknown = sent(chat(node("alpha one and more")))
        assertTrue("only the button has such an id", unknown.isNotEmpty() && unknown.all { it.arguments[1] == null })
    }

    @Test
    fun `a list that says only its class keeps the name, so the same page stays quiet while Android updates it`() {
        val queue = queue()
        val capture = capture(queue)
        val lines = listOf("30 December", "are you coming to the park later")
        fun updating() = node(null, listOf(node("Alex"), node(null, lines.map { node(it) }, className = "androidx.recyclerview.widget.RecyclerView")))
        fire(capture, updating(), 1_000L)
        fire(capture, page("Alex", lines), 3_000L)
        fire(capture, updating(), 5_000L)
        val text = sent(queue).filter { it.arguments[2] == lines.last() }
        assertEquals(listOf("Alex"), text.map { it.arguments[1] })
    }

    @Test
    fun `the title is not sent as a message, the same word written in the chat is`() {
        // Codex, 1 January. Mutant: the newest line is left out because it reads like the title.
        val after = queue()
        fire(capture(after), page("Daniel", listOf("the longest line of this chat", "Daniel")), 1_000L)
        assertEquals(listOf("the longest line of this chat", "Daniel"), sent(after).map { it.arguments[2] })
        val longTitle = queue()
        fire(capture(longTitle), page("Daniel", listOf("repeat")), 1_000L)
        assertEquals(listOf("Daniel" to "repeat"), sent(longTitle).map { it.arguments[1] to it.arguments[2] })
        val sameWord = queue()
        fire(capture(sameWord), page("Daniel", listOf("Daniel")), 1_000L)
        assertEquals(listOf("Daniel" to "Daniel"), sent(sameWord).map { it.arguments[1] to it.arguments[2] })
    }

    @Test
    fun `a page without a name goes on only when enough of it is the same`() {
        val continuity = GenericWindowContinuity(elapsedRealtimeMs = { 0L })
        fun visit(vararg lines: String, named: Boolean = false, generation: Long = 1L) =
            continuity.visit("org.telegram.messenger", 0, 7, generation, named, lines.toList())

        val first = visit("one", "two", "three")
        assertEquals("nothing to go on from", false, first.linked)
        assertEquals("a new line below", GenericWindowContinuity.Visit(first.id, true), visit("one", "two", "three", "four"))
        assertEquals("moved up by one", GenericWindowContinuity.Visit(first.id, true), visit("two", "three", "four", "five"))
        assertEquals("moved back down by one", GenericWindowContinuity.Visit(first.id, true), visit("one", "two", "three", "four"))
        val sameEnd = visit("eight", "nine", "three", "four")
        assertTrue("only the end is the same", sameEnd.id != first.id && !sameEnd.linked)
        val other = visit("four", "six")
        assertTrue("one line in common is another chat", other.id != sameEnd.id && !other.linked)
        visit("hello", named = true)
        val afterName = visit("hello", "there")
        assertTrue("the title was gone for a moment", afterName.linked && afterName.id != other.id)
        assertNotEquals("a new window visit", afterName.id, visit("hello", "there", generation = 2L).id)
    }

    // The page as the app shows it: a title bar and a list of messages.
    private fun page(title: String?, lines: List<String>, titleLast: Boolean = false, list: Boolean = true): AccessibilityNodeInfo {
        val rows = lines.map { node(it) }
        val messages = if (list) listOf(node(null, rows, scrollable = true)) else rows
        val bar = listOfNotNull(title?.let { node(it) })
        return node(null, if (titleLast) messages + bar else bar + messages)
    }

    private fun node(
        text: String?,
        children: List<AccessibilityNodeInfo> = emptyList(),
        scrollable: Boolean = false,
        id: String? = null,
        button: Boolean = false,
        className: String = if (button) "android.widget.Button" else "android.widget.TextView",
    ): AccessibilityNodeInfo = Mockito.mock(AccessibilityNodeInfo::class.java).apply {
        Mockito.`when`(this.text).thenReturn(text)
        Mockito.`when`(viewIdResourceName).thenReturn(id)
        Mockito.`when`(this.className).thenReturn(className)
        Mockito.`when`(packageName).thenReturn(TELEGRAM)
        Mockito.`when`(isVisibleToUser).thenReturn(true)
        Mockito.`when`(isScrollable).thenReturn(scrollable)
        Mockito.`when`(windowId).thenReturn(7)
        Mockito.`when`(childCount).thenReturn(children.size)
        children.forEachIndexed { index, child -> Mockito.`when`(getChild(index)).thenReturn(child) }
    }

    private fun queue(): SocialScanQueue = Mockito.mock(
        SocialScanQueue::class.java,
        org.mockito.stubbing.Answer { call ->
            if (call.method.name == "enqueueDurable") true else org.mockito.Answers.RETURNS_DEFAULTS.answer(call)
        },
    ).apply {
        Mockito.`when`(stagedContextSink).thenReturn(Mockito.mock(StagedChatLineSink::class.java))
    }

    private fun sent(queue: SocialScanQueue) =
        Mockito.mockingDetails(queue).invocations.filter { it.method.name == "enqueueDurable" }

    private fun capture(queue: SocialScanQueue): SocialCapture {
        val rules = Mockito.mock(RuleRepository::class.java)
        Mockito.`when`(rules.socialMonitoringEnabled("telegram")).thenReturn(true)
        val context = Mockito.mock(Context::class.java)
        Mockito.`when`(context.filesDir).thenReturn(File(System.getProperty("java.io.tmpdir")))
        return SocialCapture(
            rules, queue, Mockito.mock(ConsentState::class.java), context,
            Mockito.mock(AgentSettings::class.java),
            kotlinx.coroutines.Dispatchers.Unconfined,
        )
    }

    private fun fire(capture: SocialCapture, root: AccessibilityNodeInfo, nowMs: Long) {
        val event = Mockito.mock(AccessibilityEvent::class.java)
        Mockito.`when`(event.packageName).thenReturn(TELEGRAM)
        Mockito.`when`(event.eventType).thenReturn(AccessibilityEvent.TYPE_WINDOW_CONTENT_CHANGED)
        capture.onAccessibilityEvent(event, rootProvider = { root }, nowMs = nowMs)
    }

    private companion object {
        const val TELEGRAM = "org.telegram.messenger"
    }
}
