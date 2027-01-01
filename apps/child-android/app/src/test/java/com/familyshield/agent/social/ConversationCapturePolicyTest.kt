package com.familyshield.agent.social

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class ConversationCapturePolicyTest {
    private val banner = "Messages and calls are end-to-end encrypted. Only people in this chat can read, listen to or share them."

    private fun node(
        text: String?,
        id: String,
        className: String = "android.widget.TextView",
        editable: Boolean = false,
        focused: Boolean = false,
        parentViewIdResourceName: String = "",
    ) = ConversationCapturePolicy.VisibleNode(text, id, className, editable, focused, parentViewIdResourceName)

    private fun resource(base: String, packageId: String): String = when (packageId) {
        "com.whatsapp" -> "com.whatsapp:id/$base"
        "com.whatsapp.w4b" -> "com.whatsapp.w4b:id/$base"
        else -> "unsupported.example:id/$base"
    }

    private fun header(name: String? = "Alex Rivera", packageId: String = "com.whatsapp") =
        node(name, resource("conversation_contact_name", packageId))
    private fun row(packageId: String = "com.whatsapp") =
        node(null, resource("conversation_text_row", packageId), "android.widget.FrameLayout")
    private fun bubble(text: String, packageId: String = "com.whatsapp") = node(
        text,
        resource("message_text", packageId),
        parentViewIdResourceName = resource("conversation_text_row", packageId),
    )

    private fun conversation(
        contact: String?,
        messages: List<String>,
        packageId: String = "com.whatsapp",
    ): List<ConversationCapturePolicy.VisibleNode> = buildList {
        add(header(contact, packageId))
        add(row(packageId))
        messages.forEach { add(bubble(it, packageId)) }
        if (packageId != "com.whatsapp") {
            add(node("com.whatsapp.w4b", "android.app.Activity", "com.whatsapp.w4b.Conversation"))
        }
    }

    @Test
    fun `short message beside encryption banner is captured without the banner or header`() {
        val conversation = ConversationCapturePolicy.parse(
            listOf(header(), row(), bubble(banner), bubble("Today"), bubble("help"), bubble("18:42")),
        )

        assertEquals("Alex Rivera", conversation?.contact)
        assertEquals(listOf("help"), conversation?.messages)
    }

    @Test
    fun `same visible screen produces no new captures`() {
        val tracker = ConversationCapturePolicy.SeenTracker()
        val texts = conversation("Alex Rivera", listOf("hello", "see you at 6"))

        assertEquals(2, tracker.newCaptures("whatsapp", texts).size)
        repeat(4) {
            assertEquals(0, tracker.newCaptures("whatsapp", texts).size)
        }
    }

    @Test
    fun `reopening old history in the same conversation adds no scans`() {
        val tracker = ConversationCapturePolicy.SeenTracker()
        val oldHistory = conversation("Alex Rivera", listOf("old incoming", "old sent"))
        tracker.newCaptures("whatsapp", oldHistory)
        tracker.newCaptures("whatsapp", conversation("Other contact", listOf("other chat")))

        assertEquals(0, tracker.newCaptures("whatsapp", oldHistory).size)
    }

    @Test
    fun `revisiting an earlier viewport does not requeue an already seen occurrence`() {
        val tracker = ConversationCapturePolicy.SeenTracker()
        tracker.newCaptures("whatsapp", conversation("Alex", listOf("one", "two", "three", "four")))
        assertEquals(listOf("five"), tracker.newCaptures("whatsapp", conversation("Alex", listOf("two", "three", "four", "five"))).map { it.text })

        assertEquals(0, tracker.newCaptures("whatsapp", conversation("Alex", listOf("three", "four"))).size)
        assertEquals(0, tracker.newCaptures("whatsapp", conversation("Alex", listOf("two", "three"))).size)
    }

    @Test
    fun `two genuinely separate messages with identical text both capture`() {
        val tracker = ConversationCapturePolicy.SeenTracker()
        val first = tracker.newCaptures("whatsapp", conversation("Alex", listOf("ok", "later", "ok")))

        val second = tracker.newCaptures("whatsapp", conversation("Alex", listOf("ok", "later", "ok", "ok")))

        assertEquals(3, first.size)
        assertEquals(listOf("ok"), second.map { it.text })
        assertNotEquals(first.last().occurrenceId, second.single().occurrenceId)
        assertTrue(!first.last().occurrenceId.contains("Alex"))
    }

    @Test
    fun `three or more consecutive identical bubbles in an open chat each capture as a new occurrence (#1453)`() {
        // Mutant: relying solely on (prev, curr) signature pairs swallows the 3rd+ identical bubble.
        val tracker = ConversationCapturePolicy.SeenTracker()
        val c1 = tracker.newCaptures("whatsapp", conversation("Alex", listOf("send pics")))
        assertEquals(listOf("send pics"), c1.map { it.text })

        // Static redraw emits nothing.
        assertEquals(0, tracker.newCaptures("whatsapp", conversation("Alex", listOf("send pics"))).size)

        val c2 = tracker.newCaptures("whatsapp", conversation("Alex", listOf("send pics", "send pics")))
        assertEquals(listOf("send pics"), c2.map { it.text })

        val c3 = tracker.newCaptures("whatsapp", conversation("Alex", listOf("send pics", "send pics", "send pics")))
        assertEquals(listOf("send pics"), c3.map { it.text })

        val c4 = tracker.newCaptures("whatsapp", conversation("Alex", listOf("send pics", "send pics", "send pics", "send pics")))
        assertEquals(listOf("send pics"), c4.map { it.text })

        // Static redraw of all 4 identical bubbles emits nothing.
        assertEquals(0, tracker.newCaptures("whatsapp", conversation("Alex", listOf("send pics", "send pics", "send pics", "send pics"))).size)

        val ids = listOf(c1.single().occurrenceId, c2.single().occurrenceId, c3.single().occurrenceId, c4.single().occurrenceId)
        assertEquals(4, ids.toSet().size)
    }

    @Test
    fun `alternating repeat bubbles in an open chat capture newly appended pairs while suppressing redraws and scroll-back (#1453)`() {
        // Codex #1453 finding: appending "Yes", "No" after "Ready", "Yes", "No", "Yes", "No" must capture both new lines.
        val tracker = ConversationCapturePolicy.SeenTracker()
        val initial = listOf("Ready", "Yes", "No", "Yes", "No")
        val c1 = tracker.newCaptures("whatsapp", conversation("Alex", initial))
        assertEquals(initial, c1.map { it.text })

        // Static redraw of the exact same screen emits nothing.
        assertEquals(0, tracker.newCaptures("whatsapp", conversation("Alex", initial)).size)

        // Appending "Yes", "No" while top stays visible captures both new occurrences.
        val appended = listOf("Ready", "Yes", "No", "Yes", "No", "Yes", "No")
        val c2 = tracker.newCaptures("whatsapp", conversation("Alex", appended))
        assertEquals(listOf("Yes", "No"), c2.map { it.text })
        assertEquals(2, c2.map { it.occurrenceId }.toSet().size)
        assertTrue((c2.map { it.occurrenceId } intersect c1.map { it.occurrenceId }.toSet()).isEmpty())

        // Fixed-size viewport scrolling off the top while appending "Yes", "No" also captures both.
        val trackerScrolled = ConversationCapturePolicy.SeenTracker()
        trackerScrolled.newCaptures("whatsapp", conversation("Alex", initial))
        val scrolledAppended = listOf("No", "Yes", "No", "Yes", "No")
        val cScrolled = trackerScrolled.newCaptures("whatsapp", conversation("Alex", scrolledAppended))
        assertEquals(listOf("Yes", "No"), cScrolled.map { it.text })

        // Scrolling up into earlier history and then back down to the tail emits nothing.
        val scrollTracker = ConversationCapturePolicy.SeenTracker()
        scrollTracker.newCaptures("whatsapp", conversation("Alex", listOf("one", "two", "three", "four")))
        assertEquals(
            listOf("five"),
            scrollTracker.newCaptures("whatsapp", conversation("Alex", listOf("two", "three", "four", "five"))).map { it.text },
        )
        assertEquals(0, scrollTracker.newCaptures("whatsapp", conversation("Alex", listOf("one", "two", "three"))).size)
        assertEquals(0, scrollTracker.newCaptures("whatsapp", conversation("Alex", listOf("two", "three", "four", "five"))).size)

        // Ahmed & Codex #1453 scroll-back overlap edge case:
        // older viewport begins with "Okay", later live viewport ends with "Okay";
        // returning to the older viewport MUST emit 0 (not re-alert on the already-read next line),
        // while subsequent genuinely new lines after "Okay" still capture!
        val overlapScrollTracker = ConversationCapturePolicy.SeenTracker()
        val olderView = listOf("Okay", "already read next line", "older closing")
        val laterView = listOf("later start", "middle note", "Okay")
        assertEquals(olderView, overlapScrollTracker.newCaptures("whatsapp", conversation("Alex", olderView)).map { it.text })
        assertEquals(laterView, overlapScrollTracker.newCaptures("whatsapp", conversation("Alex", laterView)).map { it.text })
        assertEquals(0, overlapScrollTracker.newCaptures("whatsapp", conversation("Alex", olderView)).size)
        assertEquals(0, overlapScrollTracker.newCaptures("whatsapp", conversation("Alex", listOf("Okay", "already read next line"))).size)
        assertEquals(
            listOf("brand new reply"),
            overlapScrollTracker.newCaptures("whatsapp", conversation("Alex", listOf("middle note", "Okay", "brand new reply"))).map { it.text },
        )
    }

    @Test
    fun `same text in two conversations is tracked independently`() {
        val tracker = ConversationCapturePolicy.SeenTracker()

        val first = tracker.newCaptures("whatsapp", conversation("Alex", listOf("same text")))
        val second = tracker.newCaptures("whatsapp", conversation("Sam", listOf("same text")))

        assertEquals(1, first.size)
        assertEquals(1, second.size)
        assertNotEquals(first.single().occurrenceId, second.single().occurrenceId)
    }

    @Test
    fun `whatsapp and whatsapp business do not share conversation state`() {
        val tracker = ConversationCapturePolicy.SeenTracker()
        val personal = conversation("Alex", listOf("same text"))
        val business = conversation("Alex", listOf("same text"), packageId = "com.whatsapp.w4b")

        assertEquals(1, tracker.newCaptures("whatsapp", personal).size)
        assertEquals(1, tracker.newCaptures("whatsapp", business, packageId = "com.whatsapp.w4b").size)
    }

    @Test
    fun `compose draft is never captured even beside a real bubble`() {
        val nodes = listOf(
            header(), row(), bubble("already sent"),
            node("unsent harmful draft", "com.whatsapp:id/entry", "android.widget.EditText", editable = true, focused = true),
        )

        val conversation = ConversationCapturePolicy.parse(nodes)

        assertEquals(listOf("already sent"), conversation?.messages)
    }

    @Test
    fun `unknown layout and partial message row fail closed`() {
        assertNull(ConversationCapturePolicy.parse(listOf(header(), bubble("not a recognised row").copy(parentViewIdResourceName = "com.whatsapp:id/other"))))
        assertNull(ConversationCapturePolicy.parse(listOf(node("navigation label", "com.whatsapp:id/menu"))))
    }

    @Test
    fun `capture count is capped to the newest bubbles per event`() {
        val messages = List(30) { "message $it" }
        val conversation = ConversationCapturePolicy.parse(conversation("Alex", messages))

        assertEquals(ConversationCapturePolicy.MAX_MESSAGES_PER_EVENT, conversation?.messages?.size)
        assertEquals("message 29", conversation?.messages?.last())
    }

    @Test
    fun `seen state is bounded per conversation and expires`() {
        var now = 1_000L
        val tracker = ConversationCapturePolicy.SeenTracker(maxConversations = 2, ttlMs = 10_000L, clock = { now })
        repeat(3) { index ->
            tracker.newCaptures("whatsapp", conversation("Contact $index", listOf("message $index")))
        }
        assertEquals(2, tracker.trackedConversations)

        now += 10_001L
        tracker.newCaptures("whatsapp", conversation("Contact 2", listOf("message 2")))
        assertEquals(1, tracker.trackedConversations)
    }

    @Test
    fun `opting out releases all conversations for that app`() {
        val tracker = ConversationCapturePolicy.SeenTracker()
        tracker.newCaptures("whatsapp", conversation("Alex", listOf("one")))
        tracker.newCaptures("discord", conversation("Sam", listOf("two")))

        tracker.forgetApp("whatsapp")

        assertEquals(1, tracker.trackedConversations)
        assertEquals(1, tracker.newCaptures("whatsapp", conversation("Alex", listOf("one"))).size)
    }

    @Test
    fun `occurrence signatures are opaque and deterministic`() {
        val first = ConversationCapturePolicy.occurrenceSignature("sensitive message text")
        val second = ConversationCapturePolicy.occurrenceSignature("sensitive message text")

        assertEquals(first, second)
        assertEquals(64, first.length)
        assertTrue(!first.contains("sensitive message text"))
    }

    @Test
    fun `conversation lines preserve document order`() {
        val conversation = ConversationCapturePolicy.parse(conversation("Alex", listOf("first", "second", "third")))

        assertEquals(listOf("first", "second", "third"), conversation?.messages)
        assertTrue(conversation?.messages?.isNotEmpty() == true)
    }

    private fun measuredBubble(
        text: String,
        rowKey: String,
        outgoing: Boolean,
        boundsLeft: Int? = if (outgoing) 520 else 40,
        boundsRight: Int? = if (outgoing) 960 else 460,
    ): List<ConversationCapturePolicy.VisibleNode> = buildList {
        add(bubble(text).copy(conversationRowKey = rowKey, boundsLeft = boundsLeft, boundsRight = boundsRight))
        add(node("18:42", "com.whatsapp:id/date").copy(conversationRowKey = rowKey))
        if (outgoing) {
            add(node(null, "com.whatsapp:id/status", "android.widget.ImageView").copy(conversationRowKey = rowKey))
        }
    }

    @Test
    fun `measured status and start-aligned geometry assign both directions (#1708)`() {
        val nodes = listOf(header(), row()) +
            measuredBubble("received", "row-in", outgoing = false) +
            measuredBubble("sent", "row-out", outgoing = true)

        val parsed = ConversationCapturePolicy.parse(nodes, containerLeft = 0, containerRight = 1000, isRtl = false)

        assertEquals(listOf("received", "sent"), parsed?.messages)
        assertEquals(listOf(Direction.INBOUND, Direction.OUTBOUND), parsed?.directions)
    }

    @Test
    fun `missing status without geometry bounds never assumes INBOUND (#1708)`() {
        // Mutant (#1708 MIUI regression): returning INBOUND whenever `status` is absent mislabels
        // the child's own sent WhatsApp messages as Received when MIUI hides the tick ImageView.
        val nodes = listOf(header(), row()) +
            measuredBubble("sent without tick", "row-miui", outgoing = false, boundsLeft = null, boundsRight = null)

        val parsed = ConversationCapturePolicy.parse(nodes)

        assertEquals(listOf("sent without tick"), parsed?.messages)
        assertEquals(listOf(Direction.UNKNOWN), parsed?.directions)
    }

    @Test
    fun `missing source layout keeps geometry-only bubbles UNKNOWN while status-tick rows stay OUTBOUND and anchor LTR or RTL (#1708)`() {
        // Mutant 1 (osra-security#148): defaulting isRtl=null to LTR mislabels a single unanchored
        // geometry bubble as INBOUND/OUTBOUND when WhatsApp's own layout direction is unknown.
        val unanchoredNodes = listOf(header(), row()) +
            measuredBubble("left aligned no anchor", "row-unanchored", outgoing = false, boundsLeft = 40, boundsRight = 460)
        val parsedUnanchored = ConversationCapturePolicy.parse(unanchoredNodes, containerLeft = 0, containerRight = 1000, isRtl = null)!!
        assertEquals(listOf(Direction.UNKNOWN), parsedUnanchored.directions)

        // Status-tick bubble with NO bounds and NO layout direction STILL stays OUTBOUND.
        val tickOnlyNodes = listOf(header(), row()) +
            measuredBubble("sent with tick only", "row-tick", outgoing = true, boundsLeft = null, boundsRight = null)
        assertEquals(listOf(Direction.OUTBOUND), ConversationCapturePolicy.parse(tickOnlyNodes)?.directions)

        // Mutant 2: ignoring WhatsApp's own status-tick anchor fails to infer LTR (right-aligned tick)
        // or RTL (left-aligned tick) for Arabic/English chats without consulting OSRA's app locale.
        val ltrAnchoredNodes = listOf(header(), row()) +
            measuredBubble("ltr incoming", "row-ltr-in", outgoing = false, boundsLeft = 40, boundsRight = 460) +
            measuredBubble("ltr outgoing no tick", "row-ltr-out", outgoing = false, boundsLeft = 540, boundsRight = 960) +
            measuredBubble("ltr outgoing anchor", "row-ltr-anchor", outgoing = true, boundsLeft = 540, boundsRight = 960) +
            measuredBubble("ltr full width ambiguous", "row-ltr-wide", outgoing = false, boundsLeft = 60, boundsRight = 940)
        val parsedLtr = ConversationCapturePolicy.parse(ltrAnchoredNodes, containerLeft = 0, containerRight = 1000, isRtl = null)!!
        assertEquals(listOf(Direction.INBOUND, Direction.OUTBOUND, Direction.OUTBOUND, Direction.UNKNOWN), parsedLtr.directions)

        // In Arabic/Urdu RTL WhatsApp: status-tick outgoing bubble sits on the LEFT, proving RTL from WhatsApp itself.
        val rtlAnchoredNodes = listOf(header(), row()) +
            measuredBubble("rtl incoming", "row-rtl-in", outgoing = false, boundsLeft = 540, boundsRight = 960) +
            measuredBubble("rtl outgoing no tick", "row-rtl-out", outgoing = false, boundsLeft = 40, boundsRight = 460) +
            measuredBubble("rtl outgoing anchor", "row-rtl-anchor", outgoing = true, boundsLeft = 40, boundsRight = 460)
        val parsedRtl = ConversationCapturePolicy.parse(rtlAnchoredNodes, containerLeft = 0, containerRight = 1000, isRtl = null)!!
        assertEquals(listOf(Direction.INBOUND, Direction.OUTBOUND, Direction.OUTBOUND), parsedRtl.directions)
    }

    /**
     * One message as WhatsApp draws it: the text, and beside or below it the time and, on the child's own message, the
     * tick. The numbers are thousandths of the width, given for a screen that reads from left to right.
     */
    private fun drawn(
        text: String, left: Int, right: Int, time: IntRange, tick: IntRange? = null, rtl: Boolean = false,
        packageId: String = "com.whatsapp", from: Int = 0, width: Int = 1000,
    ): List<ConversationCapturePolicy.VisibleNode> {
        val key = "row-$text"
        fun ConversationCapturePolicy.VisibleNode.at(l: Int, r: Int): ConversationCapturePolicy.VisibleNode {
            val (a, b) = if (rtl) 1000 - r to 1000 - l else l to r
            return copy(
                conversationRowKey = key, boundsLeft = from + a * width / 1000, boundsRight = from + b * width / 1000,
                rowBoundsLeft = from, rowBoundsRight = from + width,
            )
        }
        return listOfNotNull(
            bubble(text, packageId).at(left, right),
            node("18:42", resource("date", packageId)).at(time.first, time.last),
            tick?.let { node(null, resource("status", packageId), "android.widget.ImageView").at(it.first, it.last) },
        )
    }

    private fun directions(vararg rows: List<ConversationCapturePolicy.VisibleNode>, packageId: String = "com.whatsapp") =
        ConversationCapturePolicy.parse(listOf(header(packageId = packageId), row(packageId)) + rows.toList().flatten(), packageId)?.directions

    /** Mutant (#1708, Redmi, 30 December 2026): measure the text only, and a short sent text ends too far from the edge. */
    @Test
    fun `a short sent message says which side is the child's, although time and tick stand beside its text`() {
        for (packageId in listOf("com.whatsapp", "com.whatsapp.w4b")) for (rtl in listOf(false, true)) {
            for ((from, width) in listOf(0 to 1080, 540 to 540)) {
                assertEquals(
                    "$packageId rtl=$rtl from=$from",
                    listOf(Direction.INBOUND, Direction.OUTBOUND, Direction.OUTBOUND),
                    directions(
                        drawn("in", 45, 120, 140..230, rtl = rtl, packageId = packageId, from = from, width = width),
                        drawn("out", 650, 760, 780..870, tick = 880..940, rtl = rtl, packageId = packageId, from = from, width = width),
                        // The phone hides the tick of this one. Its time still stands on the child's side.
                        drawn("hidden", 650, 760, 780..870, rtl = rtl, packageId = packageId, from = from, width = width),
                        packageId = packageId,
                    ),
                )
            }
        }
    }

    /**
     * The places read from a Redmi, 1080 wide, on 31 December 2026: every text of the child's ends 257 before the edge,
     * more than a fifth of the width, and every tick 68 before it.
     */
    @Test
    fun `the places measured on a Redmi tell both sides`() {
        fun measured(text: String, left: Int, right: Int, time: IntRange, tick: IntRange? = null) =
            drawn(text, left, right, time, tick).map { it.copy(rowBoundsRight = 1080) }
        val received = measured("received", 79, 195, 217..340)
        for (left in listOf(244, 358, 551, 580, 606, 777)) {
            assertEquals(
                "a sent text from $left",
                listOf(Direction.INBOUND, Direction.OUTBOUND),
                directions(received, measured("sent", left, 823, 834..957, tick = 957..1012)),
            )
        }
        // Three full lines, in English and in Arabic at the same places: the time stands under the text.
        val longReceived = measured("long received", 79, 897, 774..897)
        val longSent = measured("long sent", 183, 1012, 834..957, tick = 957..1012)
        assertEquals(listOf(Direction.INBOUND, Direction.OUTBOUND), directions(longReceived, longSent))
        assertEquals(
            listOf(Direction.OUTBOUND, Direction.INBOUND),
            directions(measured("sent", 777, 823, 834..957, tick = 957..1012), longReceived),
        )
    }

    /** Mutants: no comparison with the sent ones; the bubble's side alone decides the layout direction. */
    @Test
    fun `a long received message ends before the child's own ones and is received`() {
        for (rtl in listOf(false, true)) {
            assertEquals(
                "rtl=$rtl",
                listOf(Direction.INBOUND, Direction.OUTBOUND),
                directions(
                    drawn("long in", 45, 830, 740..830, rtl = rtl),
                    drawn("long out", 170, 950, 790..880, tick = 890..950, rtl = rtl),
                ),
            )
            // In a group the picture of the sender stands before the bubble.
            assertEquals(
                listOf(Direction.INBOUND, Direction.OUTBOUND),
                directions(drawn("group", 130, 835, 745..835, rtl = rtl), drawn("out", 650, 760, 790..880, tick = 890..950, rtl = rtl)),
            )
        }
    }

    /**
     * A wrong side is worse than none. Mutants: compare with the tick instead of the time; no distance needed; one of the
     * sent ones is enough although they disagree; count a message without a measured time.
     */
    @Test
    fun `what the screen does not clearly say stays unknown`() {
        val out = drawn("out", 170, 950, 790..880, tick = 890..950)
        fun first(vararg rows: List<ConversationCapturePolicy.VisibleNode>) = directions(*rows)?.first()
        assertEquals("the child's own long message whose tick the phone hides", Direction.UNKNOWN, first(drawn("hidden", 170, 880, 790..880), out))
        assertEquals("the same with the text a little shorter", Direction.UNKNOWN, first(drawn("hidden", 170, 850, 760..850), out))
        assertEquals("nothing sent on the screen", Direction.UNKNOWN, first(drawn("alone", 45, 830, 740..830)))
        assertEquals("a bubble over the whole width", Direction.UNKNOWN, first(drawn("wide", 45, 950, 860..950), out))
        val elsewhere = drawn("elsewhere", 170, 900, 700..790, tick = 800..860)
        assertEquals("the sent ones do not end together", Direction.UNKNOWN, first(drawn("long in", 45, 830, 740..830), elsewhere, out))
        val left = drawn("other side", 650, 760, 780..870, tick = 880..940, rtl = true)
        assertEquals("the sent ones stand on two sides", Direction.UNKNOWN, first(drawn("in", 45, 120, 140..230), left, out))
        val noTime = drawn("no time", 45, 830, 740..830).map { if (it.viewIdResourceName.endsWith("date")) it.copy(boundsLeft = null, boundsRight = null) else it }
        assertEquals("its time was not measured", Direction.UNKNOWN, first(noTime, out))
    }

    /** Codex on #2644. Mutant: leave out a sent one whose time was not measured, and go by the others. */
    @Test
    fun `one sent message without a measured time leaves a long message unknown`() {
        for (rtl in listOf(false, true)) {
            val long = drawn("long in", 45, 830, 740..830, rtl = rtl)
            val out = drawn("out", 170, 950, 790..880, tick = 890..950, rtl = rtl)
            val noTime = drawn("no time", 170, 950, 790..880, tick = 890..950, rtl = rtl)
                .map { if (it.viewIdResourceName.endsWith("date")) it.copy(boundsLeft = null, boundsRight = null) else it }
            assertEquals(listOf(Direction.INBOUND, Direction.OUTBOUND), directions(long, out))
            assertEquals(listOf(Direction.UNKNOWN, Direction.OUTBOUND, Direction.OUTBOUND), directions(long, out, noTime))
        }
    }

    /** Codex on #2644: 40 thousandths of 1080 are 43.2, and 20 are 21.6. Mutant: round the shares before they are compared. */
    @Test
    fun `the two limits are not rounded`() {
        fun at(text: String, left: Int, right: Int, time: IntRange, tick: IntRange? = null, rtl: Boolean): List<ConversationCapturePolicy.VisibleNode> {
            fun side(edge: Int) = if (rtl) 1080 - edge else edge
            return drawn(text, 0, 1, 0..1, tick?.let { 0..1 }).map {
                val span = when {
                    it.viewIdResourceName.endsWith("date") -> time
                    it.viewIdResourceName.endsWith("status") -> tick!!
                    else -> left..right
                }
                it.copy(
                    boundsLeft = minOf(side(span.first), side(span.last)), boundsRight = maxOf(side(span.first), side(span.last)),
                    rowBoundsLeft = 0, rowBoundsRight = 1080,
                )
            }
        }
        for (rtl in listOf(false, true)) {
            val sent = at("sent", 183, 1012, 834..957, 957..1012, rtl)
            fun received(end: Int) = at("received", 79, end, end - 123..end, null, rtl)
            assertEquals("43 before, rtl=$rtl", Direction.UNKNOWN, directions(received(914), sent)?.first())
            assertEquals("44 before, rtl=$rtl", Direction.INBOUND, directions(received(913), sent)?.first())
            fun other(end: Int) = at("other", 183, 1012, end - 123..end, end..1012, rtl)
            assertEquals("21 apart, rtl=$rtl", Direction.INBOUND, directions(received(880), sent, other(936))?.first())
            assertEquals("22 apart, rtl=$rtl", Direction.UNKNOWN, directions(received(870), sent, other(935))?.first())
        }
    }

    @Test
    fun `partial rows keep scoring but have no staged direction`() {
        val nodes = listOf(header(), row()) + bubble("unverified").let { listOf(it) }

        val parsed = ConversationCapturePolicy.parse(nodes)

        assertEquals(listOf("unverified"), parsed?.messages)
        assertEquals(listOf(null), parsed?.directions)
    }

    @Test
    fun `seen tracker preserves measured direction and suppresses redraw`() {
        val nodes = listOf(header(), row()) + measuredBubble("sent once", "row-out", outgoing = true)
        val tracker = ConversationCapturePolicy.SeenTracker()

        val first = tracker.newCaptures("whatsapp", ConversationCapturePolicy.parse(nodes)!!)

        assertEquals(listOf(Direction.OUTBOUND), first.map { it.direction })
        assertEquals(0, tracker.newCaptures("whatsapp", ConversationCapturePolicy.parse(nodes)!!).size)
    }

    @Test
    fun `multi-line bubbles preserve screen order and row direction per line`() {
        // Mutant: keep each multiline bubble whole and the expected four lines and four directions collapse to two.
        val nodes = listOf(header(), row()) +
            measuredBubble("received safe\nreceived harmful", "row-in", outgoing = false) +
            measuredBubble("sent safe\r\nsent harmful", "row-out", outgoing = true)
        val parsed = ConversationCapturePolicy.parse(nodes, containerLeft = 0, containerRight = 1000)!!

        assertEquals(
            listOf("received safe", "received harmful", "sent safe", "sent harmful"),
            parsed.messages,
        )
        assertEquals(
            listOf(Direction.INBOUND, Direction.INBOUND, Direction.OUTBOUND, Direction.OUTBOUND),
            parsed.directions,
        )
        val tracker = ConversationCapturePolicy.SeenTracker()
        val first = tracker.newCaptures("whatsapp", parsed)
        assertEquals(4, first.size)
        assertEquals(parsed.directions, first.map { it.direction })
        assertEquals(0, tracker.newCaptures("whatsapp", ConversationCapturePolicy.parse(nodes, containerLeft = 0, containerRight = 1000)!!).size)
    }

    @Test
    fun `capture cap keeps newest lines after splitting a long bubble`() {
        // Mutant: cap before splitting or take the first 20 lines and the fresh bottom line is lost.
        val longBlock = (1..25).joinToString("\n") { "line $it" }

        val parsed = ConversationCapturePolicy.parse(conversation("Alex", listOf(longBlock)))

        assertEquals(ConversationCapturePolicy.MAX_MESSAGES_PER_EVENT, parsed?.messages?.size)
        assertEquals((6..25).map { "line $it" }, parsed?.messages)
    }

    // #1476 (Kimi Code): viewport-transition evidence. `count` is the list's adapter item count and
    // `positions` the adapter position of each visible message row, as the accessibility tree exposes them.
    private fun live(messages: List<String>, positions: List<Int?>, count: Int?) = ConversationCapturePolicy.Conversation(
        contact = "Alex",
        messages = messages,
        directions = messages.map { Direction.OUTBOUND },
        listItemCount = count,
        itemIndexes = positions,
    )

    @Test
    fun `a reduced live viewport that repeats a seen line still captures the child's new message (#1476 Kimi)`() {
        // Fail-first: before #1476 the #1453 history check returned emptyList() here (no scan).
        val tracker = ConversationCapturePolicy.SeenTracker()
        assertEquals(listOf("old", "ok"), tracker.newCaptures("whatsapp", live(listOf("old", "ok"), listOf(0, 1), 2)).map { it.text })
        assertEquals(listOf("new"), tracker.newCaptures("whatsapp", live(listOf("old", "ok", "new"), listOf(0, 1, 2), 3)).map { it.text })
        // The child sends another "ok"; the reduced live viewport is just ["ok"] at the new last position.
        val third = tracker.newCaptures("whatsapp", live(listOf("ok"), listOf(3), 4))
        assertEquals(listOf("ok"), third.map { it.text })
        assertEquals(listOf(Direction.OUTBOUND), third.map { it.direction })
        // The same reduced viewport redrawn is not new again.
        assertEquals(0, tracker.newCaptures("whatsapp", live(listOf("ok"), listOf(3), 4)).size)
    }

    @Test
    fun `repeated multi-line reduced live viewports capture every appended row (#1476 Kimi)`() {
        val tracker = ConversationCapturePolicy.SeenTracker()
        tracker.newCaptures("whatsapp", live(listOf("old", "ok"), listOf(0, 1), 2))
        tracker.newCaptures("whatsapp", live(listOf("old", "ok", "new"), listOf(0, 1, 2), 3))
        val repeated = tracker.newCaptures("whatsapp", live(listOf("ok", "new"), listOf(3, 4), 5))
        assertEquals(listOf("ok", "new"), repeated.map { it.text })
        assertEquals(2, repeated.map { it.occurrenceId }.toSet().size)
        // A date divider appended with the message grows the count by two but captures only the message row.
        val afterDivider = tracker.newCaptures("whatsapp", live(listOf("new"), listOf(6), 7))
        assertEquals(listOf("new"), afterDivider.map { it.text })
    }

    @Test
    fun `static redraws, keyboard resizes and scroll-back with an unchanged list capture nothing (#1476 control)`() {
        val tracker = ConversationCapturePolicy.SeenTracker()
        tracker.newCaptures("whatsapp", live(listOf("old", "ok"), listOf(0, 1), 2))
        tracker.newCaptures("whatsapp", live(listOf("old", "ok", "new"), listOf(0, 1, 2), 3))
        // Static redraw of the full viewport.
        assertEquals(0, tracker.newCaptures("whatsapp", live(listOf("old", "ok", "new"), listOf(0, 1, 2), 3)).size)
        // Keyboard opens: the viewport shrinks to the last rows, the list does not grow.
        assertEquals(0, tracker.newCaptures("whatsapp", live(listOf("ok", "new"), listOf(1, 2), 3)).size)
        assertEquals(0, tracker.newCaptures("whatsapp", live(listOf("new"), listOf(2), 3)).size)
        // Scroll back up to an earlier row, then down to the tail.
        assertEquals(0, tracker.newCaptures("whatsapp", live(listOf("old"), listOf(0), 3)).size)
        assertEquals(0, tracker.newCaptures("whatsapp", live(listOf("ok", "new"), listOf(1, 2), 3)).size)
    }

    @Test
    fun `older pages loaded while scrolled up never count as new rows at the tail (#1476 control)`() {
        val tracker = ConversationCapturePolicy.SeenTracker()
        tracker.newCaptures("whatsapp", live(listOf("old", "ok", "new"), listOf(0, 1, 2), 3))
        // Scrolled to the top: WhatsApp prepends 20 older items, every position shifts by 20.
        assertEquals(0, tracker.newCaptures("whatsapp", live(listOf("old"), listOf(20), 23)).size)
        // Back at the tail: the count grew by 20 but nothing was appended, so nothing is captured.
        assertEquals(0, tracker.newCaptures("whatsapp", live(listOf("ok", "new"), listOf(21, 22), 23)).size)
        // The next real message at the tail is still captured, even though it repeats "ok".
        assertEquals(listOf("ok"), tracker.newCaptures("whatsapp", live(listOf("ok"), listOf(23), 24)).map { it.text })
    }

    @Test
    fun `without list positions the tracker keeps the #1453 text-only behaviour`() {
        val tracker = ConversationCapturePolicy.SeenTracker()
        tracker.newCaptures("whatsapp", live(listOf("old", "ok"), listOf(null, null), null))
        tracker.newCaptures("whatsapp", live(listOf("old", "ok", "new"), listOf(null, null, null), null))
        assertEquals(0, tracker.newCaptures("whatsapp", live(listOf("old", "ok", "new"), listOf(null, null, null), null)).size)
    }

    @Test
    fun `headerless closing snapshot on the same OS window does not re-emit already seen sent or received lines (#1721)`() {
        // Mutant (#1721 narrow fix): dropping `activeNamedByWindow` lookup creates a fresh anonymous bucket when
        // `conversation_contact_name` disappears on chat close / MIUI transition, re-emitting all 4 lines.
        var nowMs = 1_000L
        val tracker = ConversationCapturePolicy.SeenTracker(clock = { nowMs }, monotonicClock = { nowMs })
        val namedNodes = listOf(
            header("Alex Rivera").copy(windowId = 42),
            row().copy(windowId = 42),
            bubble("line one").copy(windowId = 42),
            bubble("line two").copy(windowId = 42),
            bubble("line three").copy(windowId = 42),
            bubble("flagged line").copy(windowId = 42),
        )
        val initial = tracker.newCaptures("whatsapp", namedNodes, windowGeneration = 1L)
        assertEquals(4, initial.size)
        assertEquals("Alex Rivera", initial.last().contact)

        // Exiting window / keyboard dismissal snapshot within 5 s of named header, same generation: no duplicate.
        nowMs = 2_500L
        val headerlessSameWindow = listOf(
            row().copy(windowId = 42),
            bubble("line one").copy(windowId = 42),
            bubble("line two").copy(windowId = 42),
            bubble("line three").copy(windowId = 42),
            bubble("flagged line").copy(windowId = 42),
        )
        assertEquals(0, tracker.newCaptures("whatsapp", headerlessSameWindow, windowGeneration = 1L).size)

        // A genuinely new line appearing on the same window while header is absent is NOT dropped.
        nowMs = 3_000L
        val headerlessWithNewLine = headerlessSameWindow + bubble("genuinely new fifth line").copy(windowId = 42)
        val emitted = tracker.newCaptures("whatsapp", headerlessWithNewLine, windowGeneration = 1L)
        assertEquals(listOf("genuinely new fifth line"), emitted.map { it.text })
    }

    @Test
    fun `two separately identified anonymous windows keep independent state (#1721)`() {
        // Mutant: collapsing all unlinked headerless windows into one shared anonymous bucket drops
        // identical lines captured from a second distinct anonymous OS window (windowId=72).
        var nowMs = 1_000L
        val tracker = ConversationCapturePolicy.SeenTracker(clock = { nowMs }, monotonicClock = { nowMs })
        val anonWindowA = listOf(
            row().copy(windowId = 71),
            bubble("same anonymous words").copy(windowId = 71),
        )
        val anonWindowB = listOf(
            row().copy(windowId = 72),
            bubble("same anonymous words").copy(windowId = 72),
        )
        assertEquals(1, tracker.newCaptures("whatsapp", anonWindowA, windowGeneration = 1L).size)
        // Redraw of anonymous window A is deduped within window A.
        nowMs = 2_000L
        assertEquals(0, tracker.newCaptures("whatsapp", anonWindowA, windowGeneration = 1L).size)
        // Distinct anonymous window B with the exact same text MUST still emit (independent state).
        nowMs = 2_500L
        assertEquals(1, tracker.newCaptures("whatsapp", anonWindowB, windowGeneration = 1L).size)
    }

    @Test
    fun `named window link uses monotonic elapsed time, ignores wall-clock rollback, and blocks straddling reads (#1721)`() {
        // Mutant 1: using wall clock instead of monotonic elapsed time lets wall-clock rollback extend the 5 s bridge.
        // Mutant 2: letting headerless snapshots refresh `namedSeenAtMonoMs` keeps the link alive at mono=6_500ms.
        // Mutant 3: ignoring `allowWindowLink = false` creates or consumes a link during a straddling visit change.
        var wallMs = 1_000_000L
        var monoMs = 1_000L
        val tracker = ConversationCapturePolicy.SeenTracker(clock = { wallMs }, monotonicClock = { monoMs })
        val namedNodes = listOf(
            header("Alex").copy(windowId = 42),
            row().copy(windowId = 42),
            bubble("flagged line").copy(windowId = 42),
        )
        val headerlessNodes = listOf(
            row().copy(windowId = 42),
            bubble("flagged line").copy(windowId = 42),
        )
        assertEquals(1, tracker.newCaptures("whatsapp", namedNodes, windowGeneration = 1L).size)

        // At mono=4_000ms (3 s since named header): bridged, and MUST NOT refresh namedSeenAtMonoMs.
        monoMs = 4_000L
        wallMs = 1_003_000L
        assertEquals(0, tracker.newCaptures("whatsapp", headerlessNodes, windowGeneration = 1L).size)

        // Wall clock rolls back 10 minutes, while monotonic clock advances to 6_500ms (5.5 s > 5 s bridge):
        // bridge MUST expire because monotonic elapsed time passed 5 s regardless of wall-clock rollback.
        monoMs = 6_500L
        wallMs = 400_000L
        assertEquals(1, tracker.newCaptures("whatsapp", headerlessNodes, windowGeneration = 1L).size)

        // Straddling read (`allowWindowLink = false`) on a named snapshot processes independently
        // without installing a continuity link for subsequent headerless snapshots.
        val straddleTracker = ConversationCapturePolicy.SeenTracker(clock = { wallMs }, monotonicClock = { monoMs })
        monoMs = 10_000L
        assertEquals(1, straddleTracker.newCaptures("whatsapp", namedNodes, windowGeneration = null, allowWindowLink = false).size)
        monoMs = 10_100L
        assertEquals(1, straddleTracker.newCaptures("whatsapp", headerlessNodes, windowGeneration = 2L, allowWindowLink = true).size)

        // Fresh named capture on generation 2, followed 100 ms later by window generation bump to 3:
        // even within 100 ms, a window state transition drops the link immediately.
        val tracker2 = ConversationCapturePolicy.SeenTracker(clock = { wallMs }, monotonicClock = { monoMs })
        monoMs = 20_000L
        assertEquals(1, tracker2.newCaptures("whatsapp", namedNodes, windowGeneration = 2L).size)
        monoMs = 20_100L
        assertEquals(1, tracker2.newCaptures("whatsapp", headerlessNodes, windowGeneration = 3L).size)

        // Explicit invalidateWindowLinks (called on TYPE_WINDOW_STATE_CHANGED) also drops the link immediately.
        val tracker3 = ConversationCapturePolicy.SeenTracker(clock = { wallMs }, monotonicClock = { monoMs })
        monoMs = 30_000L
        assertEquals(1, tracker3.newCaptures("whatsapp", namedNodes, windowGeneration = 5L).size)
        tracker3.invalidateWindowLinks("com.whatsapp", userId = 0)
        monoMs = 30_100L
        assertEquals(1, tracker3.newCaptures("whatsapp", headerlessNodes, windowGeneration = 5L).size)
    }

    @Test
    fun `same text in a different named chat or Dual Apps profile is never swallowed (#1721)`() {
        var nowMs = 1_000L
        val tracker = ConversationCapturePolicy.SeenTracker(clock = { nowMs }, monotonicClock = { nowMs })
        val chatA = listOf(
            header("Alex").copy(windowId = 42),
            row().copy(windowId = 42),
            bubble("same flagged words").copy(windowId = 42),
        )
        assertEquals(1, tracker.newCaptures("whatsapp", chatA, windowGeneration = 1L).size)

        // Switching to another named chat on the same OS window immediately updates window ownership and emits.
        val chatB = listOf(
            header("Sam").copy(windowId = 42),
            row().copy(windowId = 42),
            bubble("same flagged words").copy(windowId = 42),
        )
        assertEquals(1, tracker.newCaptures("whatsapp", chatB, windowGeneration = 1L).size)

        // Dual Apps second copy (userId=999) on the same windowId does not share named window continuity with primary (userId=0).
        val secondCopyHeaderless = listOf(
            row().copy(windowId = 42),
            bubble("same flagged words").copy(windowId = 42),
        )
        assertEquals(1, tracker.newCaptures("whatsapp", secondCopyHeaderless, userId = 999, windowGeneration = 1L).size)
    }
}
