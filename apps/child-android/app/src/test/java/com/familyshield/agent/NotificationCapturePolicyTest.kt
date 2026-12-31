package com.familyshield.agent.social

import android.app.Notification
import android.os.Bundle
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import org.mockito.Mockito.mock
import org.mockito.Mockito.`when`

/**
 * Plan 2.6, second half — the notification-capture decisions, one case per thing Android actually
 * delivers: an update, a group summary, a "3 new messages" placeholder, a removal, a non-monitored
 * app, and a MessagingStyle thread. The [NotificationCapturePolicy.Snapshot] stands in for a
 * `StatusBarNotification`; the adapter's field mapping is the only line these cannot reach.
 */
class NotificationCapturePolicyTest {

    private fun snap(
        pkg: String = "com.whatsapp",
        key: String = "0|com.whatsapp|1|null|10123",
        summary: Boolean = false,
        category: String? = null,
        title: String? = "Mum",
        text: String? = "where are you?",
        bigText: String? = null,
        messages: List<String?> = emptyList(),
        messageTimesMs: List<Long?> = emptyList(),
        messageSenders: List<String?> = emptyList(),
        conversationTitle: String? = null,
        selfPersonId: String? = null,
        messageSenderIds: List<String?> = emptyList(),
        messageExplicitSelf: List<Boolean> = emptyList(),
        hasMessagingSelf: Boolean = false,
        removed: Boolean = false,
        postedAtMs: Long = 1000L,
    ) = NotificationCapturePolicy.Snapshot(
        packageId = pkg, key = key, isGroupSummary = summary, groupKey = "group-1", category = category,
        title = title, text = text, bigText = bigText, messages = messages,
        messageTimesMs = messageTimesMs, messageSenders = messageSenders,
        conversationTitle = conversationTitle, selfPersonId = selfPersonId,
        messageSenderIds = messageSenderIds, messageExplicitSelf = messageExplicitSelf,
        hasMessagingSelf = hasMessagingSelf, isRemoved = removed, postedAtMs = postedAtMs,
    )

    @Test
    fun `a whatsapp message with text is captured with the sender and the text`() {
        val c = NotificationCapturePolicy.decide(snap())
        assertNotNull(c)
        assertEquals("whatsapp", c!!.appKey)
        assertEquals("Mum", c.contact)
        assertEquals("where are you?", c.text)
        assertEquals("0|com.whatsapp|1|null|10123", c.key)
        assertEquals(1000L, c.postedAtMs)
    }

    @Test
    fun `whatsapp known non-message categories capture nothing and leave no tracker state`() {
        // Mutant: omitting the category rejection turns status, progress and call notices into message scans.
        val categories = listOf(
            Notification.CATEGORY_CALL,
            Notification.CATEGORY_MISSED_CALL,
            Notification.CATEGORY_PROGRESS,
            Notification.CATEGORY_SERVICE,
            Notification.CATEGORY_STATUS,
            Notification.CATEGORY_SYSTEM,
            Notification.CATEGORY_TRANSPORT,
        )
        categories.forEach { category ->
            val tracker = NotificationCapturePolicy.BurstTracker()
            val captures = NotificationCapturePolicy.capturesFor(
                snap(category = category),
                tracker,
            ) { _, _ -> true }
            assertTrue("$category captured", captures.isEmpty())
            assertEquals("$category retained tracker state", 0, tracker.trackedKeys)
            assertNull("$category reached decide", NotificationCapturePolicy.decide(snap(category = category)))
        }
    }

    @Test
    fun `whatsapp message and missing categories still capture`() {
        // Mutant: rejecting every categorized notice, rather than known non-message ones, drops real messages.
        listOf(Notification.CATEGORY_MESSAGE, null).forEach { category ->
            val captures = NotificationCapturePolicy.capturesFor(
                snap(category = category),
                NotificationCapturePolicy.BurstTracker(),
            ) { _, _ -> true }
            assertEquals("category $category", listOf("where are you?"), captures.map { it.text })
            assertEquals("category $category", listOf("Mum"), captures.map { it.contact })
        }
    }

    @Test
    fun `non-whatsapp status notification still captures`() {
        // Mutant: applying WhatsApp's category rejection globally drops Discord's status-classified chat.
        val captures = NotificationCapturePolicy.capturesFor(
            snap(pkg = "com.discord", key = "0|com.discord|1|null|1", category = Notification.CATEGORY_STATUS),
            NotificationCapturePolicy.BurstTracker(),
        ) { _, _ -> true }
        assertEquals(listOf("discord"), captures.map { it.appKey })
        assertEquals(listOf("where are you?"), captures.map { it.text })
    }

    @Test
    fun `a whatsapp presence notice never becomes a message from online`() {
        // Mutant: removing the presence guard produces Capture("online", "Sender name") and retains tracker state.
        val tracker = NotificationCapturePolicy.BurstTracker()
        val captures = NotificationCapturePolicy.capturesFor(
            snap(title = "online", text = "Sender name"),
            tracker,
        ) { _, _ -> true }
        assertTrue(captures.isEmpty())
        assertEquals(0, tracker.trackedKeys)
    }

    @Test
    fun `a real chat message uses its conversation title instead of a presence-like notification title`() {
        // Mutant: treating "online" as unconditional presence, or ignoring EXTRA_CONVERSATION_TITLE, fails this row.
        val captures = NotificationCapturePolicy.capturesFor(
            snap(title = "online", text = "Actual message", conversationTitle = "Actual chat"),
            NotificationCapturePolicy.BurstTracker(),
        ) { _, _ -> true }
        assertEquals(listOf("Actual chat"), captures.map { it.contact })
        assertEquals(listOf("Actual message"), captures.map { it.text })
    }

    @Test
    fun `seven locale presence labels are rejected without chat identity`() {
        // Mutant: matching only English online, or dropping the prefix rules, leaves non-English presence rows.
        val labelsByLocale = mapOf(
            "en" to listOf("online", "typing…", "recording audio…"),
            "ar" to listOf("متصل", "يكتب…", "يسجل مقطعًا صوتيًا…"),
            "tr" to listOf("çevrimiçi", "yazıyor…", "ses kaydediyor…"),
            "id" to listOf("online", "mengetik…", "merekam audio…"),
            "ms" to listOf("dalam talian", "menaip…", "merakam audio…"),
            "fr" to listOf("en ligne", "écrit…", "enregistre un audio…"),
            "ur" to listOf("آن لائن", "لکھ رہا ہے…", "آڈیو ریکارڈ کر رہا ہے…"),
        )
        labelsByLocale.forEach { (locale, labels) ->
            labels.forEach { label ->
                val tracker = NotificationCapturePolicy.BurstTracker()
                val captures = NotificationCapturePolicy.capturesFor(
                    snap(title = label, text = "Sender name"),
                    tracker,
                ) { _, _ -> true }
                assertTrue("$locale presence label captured: $label", captures.isEmpty())
                assertEquals("$locale presence retained tracker state: $label", 0, tracker.trackedKeys)
            }
        }
    }

    @Test
    fun `a real chat following localized presence captures once with its sender`() {
        // Mutant: rejecting presence without the chat-identity guard drops the actual MessagingStyle line.
        val onlineLabels = listOf("online", "متصل", "çevrimiçi", "online", "dalam talian", "en ligne", "آن لائن")
        onlineLabels.forEach { label ->
            val tracker = NotificationCapturePolicy.BurstTracker()
            assertTrue(NotificationCapturePolicy.capturesFor(
                snap(title = label, text = "Alice"),
                tracker,
            ) { _, _ -> true }.isEmpty())
            val chat = snap(
                title = label,
                text = null,
                messages = listOf("Actual message"),
                messageTimesMs = listOf(1_000L),
                messageSenders = listOf("Alice"),
            )
            val captures = NotificationCapturePolicy.capturesFor(chat, tracker) { _, _ -> true }
            assertEquals("chat after $label", listOf("Actual message"), captures.map { it.text })
            assertEquals("sender after $label", listOf("Alice"), captures.map { it.contact })
            assertTrue("redelivery after $label", NotificationCapturePolicy.capturesFor(chat, tracker) { _, _ -> true }.isEmpty())
        }
    }

    @Test
    fun `messaging style senders outrank conversation and notification titles per line`() {
        // Mutant: ignoring messageSenders falls back to "Actual chat" for both captures.
        val captures = NotificationCapturePolicy.capturesFor(
            snap(
                title = "Fallback title",
                text = null,
                messages = listOf("first", "second"),
                messageTimesMs = listOf(1_000L, 2_000L),
                messageSenders = listOf("Sender one", "Sender two"),
                conversationTitle = "Actual chat",
            ),
            NotificationCapturePolicy.BurstTracker(),
        ) { _, _ -> true }
        assertEquals(listOf("Sender one", "Sender two"), captures.map { it.contact })
    }

    @Test
    fun `conversation scope authorizes every line while sender attribution is retained`() {
        // Mutant: authorizing only the latest sender rejects the approved conversation and emits nothing.
        val asked = mutableListOf<String?>()
        val captures = NotificationCapturePolicy.capturesFor(
            snap(
                title = "Fallback title",
                text = null,
                messages = listOf("first", "second"),
                messageTimesMs = listOf(1_000L, 2_000L),
                messageSenders = listOf("Sender one", "Sender two"),
                conversationTitle = "Approved chat",
            ),
            NotificationCapturePolicy.BurstTracker(),
        ) { _, contact ->
            asked += contact
            contact == "Approved chat"
        }
        assertEquals(listOf("Approved chat", "Approved chat"), asked)
        assertEquals(listOf("first", "second"), captures.map { it.text })
        assertEquals(listOf("Sender one", "Sender two"), captures.map { it.contact })
    }

    @Test
    fun `conversation scope cannot be bypassed by approving only a sender`() {
        // Mutant: accepting either the conversation or latest sender emits lines outside the approved scope.
        val tracker = NotificationCapturePolicy.BurstTracker()
        val captures = NotificationCapturePolicy.capturesFor(
            snap(
                text = null,
                messages = listOf("first", "second"),
                messageTimesMs = listOf(1_000L, 2_000L),
                messageSenders = listOf("Sender one", "Sender two"),
                conversationTitle = "Family chat",
            ),
            tracker,
        ) { _, contact -> contact == "Sender two" }
        assertTrue(captures.isEmpty())
        assertEquals(0, tracker.trackedKeys)
    }

    @Test
    fun `timestamped sender scope filters lines before tracking and redelivery stays deduped`() {
        // Mutant: one notification-level admission emits both the approved and unapproved sender lines.
        val tracker = NotificationCapturePolicy.BurstTracker()
        val snapshot = snap(
            title = "Fallback title",
            text = null,
            messages = listOf("other line", "approved line"),
            messageTimesMs = listOf(1_000L, 2_000L),
            messageSenders = listOf("Other sender", "Approved sender"),
        )
        val captures = NotificationCapturePolicy.capturesFor(snapshot, tracker) { _, contact ->
            contact == "Approved sender"
        }
        assertEquals(listOf("approved line"), captures.map { it.text })
        assertEquals(listOf("Approved sender"), captures.map { it.contact })
        assertEquals(1, tracker.trackedKeys)
        assertTrue(NotificationCapturePolicy.capturesFor(snapshot, tracker) { _, contact ->
            contact == "Approved sender"
        }.isEmpty())
    }

    @Test
    fun `fallback sender scope filters lines before tracking`() {
        // Mutant: filtering only the emitted captures still lets the tracker retain the unapproved line.
        val tracker = NotificationCapturePolicy.BurstTracker()
        val snapshot = snap(
            title = "Fallback title",
            text = null,
            messages = listOf("other line", "approved line"),
            messageSenders = listOf("Other sender", "Approved sender"),
        )
        val captures = NotificationCapturePolicy.capturesFor(snapshot, tracker) { _, contact ->
            contact == "Approved sender"
        }
        assertEquals(listOf("approved line"), captures.map { it.text })
        assertEquals(listOf("Approved sender"), captures.map { it.contact })
        assertEquals(1, tracker.trackedKeys)
        assertTrue(NotificationCapturePolicy.capturesFor(snapshot, tracker) { _, contact ->
            contact == "Approved sender"
        }.isEmpty())
        val newlyApproved = NotificationCapturePolicy.capturesFor(snapshot, tracker) { _, contact ->
            contact == "Other sender"
        }
        assertEquals(listOf("other line"), newlyApproved.map { it.text })
    }

    @Test
    fun `structured sender scope does not authorize the notification summary fallback`() {
        // Mutant: carrying text/bigText through the authorized snapshot emits a summary outside the approved scope.
        val tracker = NotificationCapturePolicy.BurstTracker()
        val captures = NotificationCapturePolicy.capturesFor(
            snap(
                title = "Other chat",
                text = "summary text",
                bigText = "summary line",
                messages = listOf(" "),
                messageSenders = listOf("Approved sender"),
            ),
            tracker,
        ) { _, contact -> contact == "Approved sender" }
        assertTrue(captures.isEmpty())
        assertEquals(0, tracker.trackedKeys)
    }

    @Test
    fun `partially allowed matching entry does not authorize a mixed notification summary`() {
        // Mutant: accepting any allowed entry with the title scope preserves an aggregate that also represents Other sender.
        val tracker = NotificationCapturePolicy.BurstTracker()
        val captures = NotificationCapturePolicy.capturesFor(
            snap(
                title = "Approved chat",
                text = "summary text",
                bigText = "summary line",
                messages = listOf(" ", "other structured line"),
                messageSenders = listOf("Approved chat", "Other sender"),
            ),
            tracker,
        ) { _, contact -> contact == "Approved chat" }
        assertTrue(captures.isEmpty())
        assertEquals(0, tracker.trackedKeys)
    }

    @Test
    fun `legacy title scope keeps its authorized notification summary fallback`() {
        // Mutant: disabling every structured-message summary fallback drops this legacy title-scoped capture.
        val captures = NotificationCapturePolicy.capturesFor(
            snap(
                title = "Approved chat",
                text = "summary text",
                bigText = "summary line",
                messages = listOf(" "),
            ),
            NotificationCapturePolicy.BurstTracker(),
        ) { _, contact -> contact == "Approved chat" }
        assertEquals(listOf("summary line"), captures.map { it.text })
        assertEquals(listOf("Approved chat"), captures.map { it.contact })
    }

    @Test
    fun `whatsapp business is the same app key`() {
        assertEquals("whatsapp", NotificationCapturePolicy.decide(snap(pkg = "com.whatsapp.w4b"))?.appKey)
    }

    @Test
    fun `facebook and facebook lite are separate keys on the notification path`() {
        // #1358/#1470: the notification path derives its app key from MonitoredApps, so this is the
        // witness that a Facebook or Lite notification reaches the scanner under its own key.
        val c = NotificationCapturePolicy.decide(
            snap(pkg = "com.facebook.katana", title = "Sara", text = "are you coming on friday?"),
        )
        assertEquals("facebook", c?.appKey)
        assertEquals("Sara", c?.contact)
        assertEquals("are you coming on friday?", c?.text)
        // #1470: Lite uses the same MessagingStyle/extras layout as Facebook; the shared parser reads it.
        val lite = NotificationCapturePolicy.decide(
            snap(pkg = "com.facebook.lite", title = "Sara", text = "are you coming on friday?"),
        )
        assertEquals("facebook_lite", lite?.appKey)
        assertEquals("Sara", lite?.contact)
        assertEquals("are you coming on friday?", lite?.text)
        // A package nobody added is still refused.
        assertNull(NotificationCapturePolicy.decide(snap(pkg = "com.facebook.lite2")))
    }

    @Test
    fun `an app that is not monitored is never captured`() {
        assertNull(NotificationCapturePolicy.decide(snap(pkg = "com.android.systemui", title = "USB", text = "charging")))
        assertNull(NotificationCapturePolicy.decide(snap(pkg = "com.spotify.music")))
    }

    @Test
    fun `a group summary is skipped so one message is not scanned twice`() {
        // The summary repeats the children's text; the child notification is the one to keep.
        assertNull(NotificationCapturePolicy.decide(snap(summary = true)))
    }

    @Test
    fun `a collapsed placeholder is not a message`() {
        assertNull(NotificationCapturePolicy.decide(snap(title = "WhatsApp", text = "3 new messages")))
        assertNull(NotificationCapturePolicy.decide(snap(title = "Work", text = "12 new messages from Work")))
    }

    @Test
    fun `a removed notification is not captured`() {
        assertNull(NotificationCapturePolicy.decide(snap(removed = true)))
    }

    @Test
    fun `a messaging style thread uses the newest line`() {
        val c = NotificationCapturePolicy.decide(
            snap(title = "Dad", text = "2 messages", messages = listOf("are you coming?", "call me")),
        )
        assertEquals("call me", c?.text)
        assertEquals("Dad", c?.contact)
    }

    @Test
    fun `big text beats the shortened text`() {
        val c = NotificationCapturePolicy.decide(snap(text = "Mum: are you…", bigText = "Mum: are you coming home?"))
        assertEquals("Mum: are you coming home?", c?.text)
    }

    @Test
    fun `a notification with no body is not captured`() {
        assertNull(NotificationCapturePolicy.decide(snap(text = null, bigText = null, messages = emptyList())))
        assertNull(NotificationCapturePolicy.decide(snap(text = "   ")))
    }

    @Test
    fun `an incoming call notification is not a message`() {
        assertNull(NotificationCapturePolicy.decide(snap(title = "Mum", text = "Incoming voice call")))
    }

    @Test
    fun `one messages style line with a real body still wins over the noise check`() {
        val c = NotificationCapturePolicy.decide(snap(title = "Mum", text = "new messages", messages = listOf("see you at 6")))
        assertEquals("see you at 6", c?.text)
    }

    // Issue #1027: a WhatsApp burst updates ONE notification. Karim sent ~20 messages and four reached the server,
    // because the capture path scanned only the newest line. These rows pin the fix and name their mutants.

    private fun burst(times: List<Long>, texts: List<String> = times.map { "line ${it}" }) =
        snap(title = "Work group", text = texts.last(), messages = texts, messageTimesMs = times.map { it as Long? })

    @Test
    fun `a five message burst on one notification produces five scans, oldest first`() {
        // Mutant: take messages.lastOrNull() again -> this row reports one capture and goes red.
        val tracker = NotificationCapturePolicy.BurstTracker()
        val captures = tracker.newCaptures(burst(listOf(1_000, 2_000, 3_000, 4_000, 5_000)))
        assertEquals(5, captures.size)
        assertEquals(listOf("line 1000", "line 2000", "line 3000", "line 4000", "line 5000"), captures.map { it.text })
        assertEquals(listOf(1_000L, 2_000L, 3_000L, 4_000L, 5_000L), captures.map { it.postedAtMs })
        assertEquals("Work group", captures.first().contact)
    }

    @Test
    fun `re-posting the same notification adds no scans`() {
        // Mutant: drop the seen-map entirely -> the second post returns five captures and this row goes red.
        val tracker = NotificationCapturePolicy.BurstTracker()
        val snapshot = burst(listOf(1_000, 2_000))
        assertEquals(2, tracker.newCaptures(snapshot).size)
        assertEquals(0, tracker.newCaptures(snapshot).size)
    }

    @Test
    fun `only the new lines of a growing notification are scanned`() {
        val tracker = NotificationCapturePolicy.BurstTracker()
        assertEquals(2, tracker.newCaptures(burst(listOf(1_000, 2_000))).size)
        val grown = tracker.newCaptures(burst(listOf(1_000, 2_000, 3_000, 4_000)))
        assertEquals(listOf("line 3000", "line 4000"), grown.map { it.text })
    }

    @Test
    fun `without timestamps a re-post is deduped by occurrence`() {
        // The legacy CharSequence entries carry no time; the tracker must still not scan them twice.
        val tracker = NotificationCapturePolicy.BurstTracker()
        val snapshot = snap(title = "Mum", text = "call me", messages = listOf("are you there?", "call me"))
        assertEquals(2, tracker.newCaptures(snapshot).size)
        assertEquals(0, tracker.newCaptures(snapshot).size)
    }

    @Test
    fun `a burst whose newest line is a placeholder still scans the real messages`() {
        // The old path read the newest line; when WhatsApp's newest line is "3 new messages" the real ones were
        // hidden behind it. Per-line cleaning is what makes this case pass.
        val tracker = NotificationCapturePolicy.BurstTracker()
        val captures = tracker.newCaptures(
            snap(
                title = "Work group",
                text = "3 new messages",
                messages = listOf("lunch at 1?", "bring the keys", "3 new messages"),
                messageTimesMs = listOf(1_000L, 2_000L, 3_000L),
            ),
        )
        assertEquals(listOf("lunch at 1?", "bring the keys"), captures.map { it.text })
    }

    // Issue #1027 review (Codex, #1032): the policy rows above inject lines that are already decoded, so they
    // cannot show that the device adapter produces any. The platform fills EXTRA_MESSAGES with a Parcelable[]
    // of Bundle (text under "text", time under "time"); NotificationCompat fills an ArrayList of the same
    // Bundle; older senders put plain CharSequence in. These rows come through the same decoder the service
    // calls, so a container shape nobody handles fails here instead of on the handset.

    /** The service's own snapshotOf, minus the Android StatusBarNotification it cannot build on the JVM. */
    private fun snapFromExtras(raw: Any?, key: String = "0|com.whatsapp|1|null|10123") =
        NotificationCapturePolicy.entriesOf(raw).let { entries ->
            snap(key = key, title = "Work group", text = null, bigText = null, messages = entries.map { it.text?.toString() }, messageTimesMs = entries.map { it.atMs })
        }

    private fun messageBundle(text: String, atMs: Long): Bundle {
        val b = mock(Bundle::class.java)
        `when`(b.getCharSequence("text")).thenReturn(text)
        `when`(b.getLong("time")).thenReturn(atMs)
        return b
    }

    private fun message(text: String, atMs: Long): Notification.MessagingStyle.Message {
        val m = mock(Notification.MessagingStyle.Message::class.java)
        `when`(m.text).thenReturn(text)
        `when`(m.timestamp).thenReturn(atMs)
        return m
    }

    @Test
    fun `the platform's Parcelable array of bundles carries a five message burst and its redelivery adds none`() {
        // The documented platform shape, and the one the old adapter dropped on the floor: every line lost,
        // the snapshot fell back to bigText, and a burst scanned once instead of five times.
        val raw: Any = arrayOf(
            messageBundle("lunch at 1?", 1_000L),
            messageBundle("bring the keys", 2_000L),
            messageBundle("on my way", 3_000L),
            messageBundle("park outside", 4_000L),
            messageBundle("call me when", 5_000L),
        )
        val tracker = NotificationCapturePolicy.BurstTracker()
        val first = tracker.newCaptures(snapFromExtras(raw))
        assertEquals(5, first.size)
        assertEquals(listOf("lunch at 1?", "bring the keys", "on my way", "park outside", "call me when"), first.map { it.text })
        assertEquals(listOf(1_000L, 2_000L, 3_000L, 4_000L, 5_000L), first.map { it.postedAtMs })
        assertEquals(0, tracker.newCaptures(snapFromExtras(raw)).size)
    }

    @Test
    fun `a NotificationCompat list of bundles decodes the same as the platform array`() {
        val compat = arrayListOf(messageBundle("are you there?", 1_000L), messageBundle("call me", 2_000L))
        assertEquals(listOf("are you there?", "call me"), NotificationCapturePolicy.entriesOf(compat).map { it.text?.toString() })
        assertEquals(listOf(1_000L, 2_000L), NotificationCapturePolicy.entriesOf(compat).map { it.atMs })
    }

    @Test
    fun `a list of MessagingStyle messages keeps each line and its own time`() {
        val raw = arrayListOf(message("first", 1_000L), message("second", 2_000L))
        val entries = NotificationCapturePolicy.entriesOf(raw)
        assertEquals(listOf("first", "second"), entries.map { it.text?.toString() })
        assertEquals(listOf(1_000L, 2_000L), entries.map { it.atMs })
    }

    @Test
    fun `legacy CharSequence entries decode without times and still dedupe on redelivery`() {
        val raw: Any = arrayOf<Any>("are you there?", "call me")
        val tracker = NotificationCapturePolicy.BurstTracker()
        assertEquals(2, tracker.newCaptures(snapFromExtras(raw)).size)
        assertEquals(0, tracker.newCaptures(snapFromExtras(raw)).size)
    }

    @Test
    fun `extras that are not one of the known shapes decode to nothing rather than throwing`() {
        assertEquals(emptyList<NotificationCapturePolicy.Entry>(), NotificationCapturePolicy.entriesOf(null))
        assertEquals(emptyList<NotificationCapturePolicy.Entry>(), NotificationCapturePolicy.entriesOf("not a list"))
        assertEquals(emptyList<NotificationCapturePolicy.Entry>(), NotificationCapturePolicy.entriesOf(listOf(42)))
    }

    // Issue #1027 security review (osra-security#73): the tracker holds message text, so an ineligible chat must
    // never reach it, state must be releaseable, and its lifetime and size must be bounded. Every row below fails
    // if the ordering or the bound is dropped, which is the point: a comment cannot hold that.

    @Test
    fun `the gate is asked about the app key and the sender before any state exists`() {
        val asked = mutableListOf<Pair<String, String?>>()
        val tracker = NotificationCapturePolicy.BurstTracker()
        val captures = NotificationCapturePolicy.capturesFor(
            snap(title = "Work group", messages = listOf("a"), messageTimesMs = listOf(1L)),
            tracker,
        ) { appKey, contact ->
            asked += appKey to contact
            false
        }
        assertEquals(listOf("whatsapp" to "Work group"), asked)
        assertEquals(0, captures.size)
        assertEquals(0, tracker.trackedKeys)
    }

    @Test
    fun `an ineligible chat leaves the tracker empty and a later eligible one starts from scratch`() {
        val tracker = NotificationCapturePolicy.BurstTracker()
        val burst = snap(title = "Work group", messages = listOf("a", "b", "c"), messageTimesMs = listOf(1L, 2L, 3L))
        assertEquals(0, NotificationCapturePolicy.capturesFor(burst, tracker) { _, _ -> false }.size)
        assertEquals(0, tracker.trackedKeys)
        // Now the parent designates it: all three lines are new, none were remembered from the refused pass.
        assertEquals(3, NotificationCapturePolicy.capturesFor(burst, tracker) { _, _ -> true }.size)
        assertEquals(1, tracker.trackedKeys)
    }

    @Test
    fun `an eligible burst is tracked once and its redelivery adds nothing`() {
        val tracker = NotificationCapturePolicy.BurstTracker()
        val snapshot = snap(title = "Work group", messages = listOf("a", "b"), messageTimesMs = listOf(1_000L, 2_000L))
        assertEquals(2, NotificationCapturePolicy.capturesFor(snapshot, tracker) { _, _ -> true }.size)
        assertEquals(1, tracker.trackedKeys)
        assertEquals(0, NotificationCapturePolicy.capturesFor(snapshot, tracker) { _, _ -> true }.size)
    }

    @Test
    fun `a removal releases what the notification produced`() {
        val tracker = NotificationCapturePolicy.BurstTracker()
        val allowAll = { _: String, _: String? -> true }
        NotificationCapturePolicy.capturesFor(
            snap(messages = listOf("a"), messageTimesMs = listOf(1_000L)),
            tracker,
            eligible = allowAll,
        )
        assertEquals(1, tracker.trackedKeys)
        assertEquals(0, NotificationCapturePolicy.capturesFor(snap(removed = true), tracker, eligible = allowAll).size)
        assertEquals(0, tracker.trackedKeys)
    }

    @Test
    fun `state expires after its lifetime instead of outliving the dedupe window`() {
        var clock = 1_000L
        val tracker = NotificationCapturePolicy.BurstTracker(ttlMs = 10_000L, clock = { clock })
        val snapshot = snap(messages = listOf("a"), messageTimesMs = listOf(1_000L))
        assertEquals(1, tracker.newCaptures(snapshot).size)
        assertEquals(1, tracker.trackedKeys)
        clock += 10_001L
        // The next access prunes, so the same line is new again — the state was dropped, not merely ignored.
        assertEquals(1, tracker.newCaptures(snapshot).size)
        assertEquals(1, tracker.trackedKeys)
    }

    @Test
    fun `the tracker bounds how many notifications it holds and evicts the least recently touched`() {
        val tracker = NotificationCapturePolicy.BurstTracker(maxKeys = 2)
        repeat(3) { i ->
            tracker.newCaptures(
                snap(key = "k$i", messages = listOf("m$i"), messageTimesMs = listOf((i + 1).toLong() * 1_000L)),
            )
        }
        assertEquals(2, tracker.trackedKeys)
        // k0 was evicted, so its line is new again; k2 is still held and deduped.
        assertEquals(1, tracker.newCaptures(snap(key = "k0", messages = listOf("m0"), messageTimesMs = listOf(1_000L))).size)
        assertEquals(0, tracker.newCaptures(snap(key = "k2", messages = listOf("m2"), messageTimesMs = listOf(3_000L))).size)
    }

    // Issue #1035: a parent's per-app OFF must stop the scan before anything is kept, and must release what the
    // app's notifications already left behind — the Accessibility path already stops (SocialCapture.kt:34), and
    // the notification path did not.

    @Test
    fun `a per-app off scans nothing and keeps no state`() {
        val tracker = NotificationCapturePolicy.BurstTracker()
        val burst = snap(title = "Work group", messages = listOf("a", "b", "c"), messageTimesMs = listOf(1_000L, 2_000L, 3_000L))
        val captures = NotificationCapturePolicy.capturesFor(
            burst,
            tracker,
            monitoringEnabled = { false },
            eligible = { _, _ -> true },
        )
        assertEquals(0, captures.size)
        assertEquals(0, tracker.trackedKeys)
    }

    @Test
    fun `turning an app off releases what its notifications already left in the tracker`() {
        val tracker = NotificationCapturePolicy.BurstTracker()
        val burst = snap(title = "Work group", messages = listOf("a", "b"), messageTimesMs = listOf(1_000L, 2_000L))
        assertEquals(2, NotificationCapturePolicy.capturesFor(burst, tracker, monitoringEnabled = { true }) { _, _ -> true }.size)
        assertEquals(1, tracker.trackedKeys)
        // The parent turns the app off; the next notification from it must not scan, and must not keep the old text.
        assertEquals(0, NotificationCapturePolicy.capturesFor(burst, tracker, monitoringEnabled = { false }) { _, _ -> true }.size)
        assertEquals(0, tracker.trackedKeys)
    }

    @Test
    fun `an app that is on or unmentioned still scans`() {
        val on = NotificationCapturePolicy.capturesFor(
            snap(messages = listOf("a"), messageTimesMs = listOf(1_000L)),
            NotificationCapturePolicy.BurstTracker(),
            monitoringEnabled = { true },
        ) { _, _ -> true }
        assertEquals(1, on.size)
        // The absent-key default is the repository's, not this lambda's: a missing key reads as enabled.
        assertEquals(true, com.familyshield.agent.data.RuleRepository.socialMonitoringEnabled(null, "whatsapp"))
        assertEquals(true, com.familyshield.agent.data.RuleRepository.socialMonitoringEnabled(emptyMap(), "whatsapp"))
    }

    @Test
    fun `an explicit false in the rule set is the only thing that turns an app off`() {
        assertEquals(
            false,
            com.familyshield.agent.data.RuleRepository.socialMonitoringEnabled(mapOf("whatsapp" to false), "whatsapp"),
        )
        assertEquals(
            true,
            com.familyshield.agent.data.RuleRepository.socialMonitoringEnabled(mapOf("whatsapp" to true), "whatsapp"),
        )
        // Another app's flag does not leak across apps.
        assertEquals(
            true,
            com.familyshield.agent.data.RuleRepository.socialMonitoringEnabled(mapOf("instagram" to false), "whatsapp"),
        )
        // Issue #1036: the legacy "x" key still turns Twitter off, and the canonical key wins.
        assertEquals(
            false,
            com.familyshield.agent.data.RuleRepository.socialMonitoringEnabled(mapOf("x" to false), "twitter"),
        )
        assertEquals(
            true,
            com.familyshield.agent.data.RuleRepository.socialMonitoringEnabled(mapOf("twitter" to true, "x" to false), "twitter"),
        )
    }

    @Test
    fun `multi-line big text fallback isolates each line and dedupes per line`() {
        // Mutant: keep one cleaned bigText block and this returns one diluted row instead of separate lines.
        val tracker = NotificationCapturePolicy.BurstTracker()
        val snapshot = snap(
            title = "Work group",
            text = "preview",
            bigText = "safe context\r\nharmful line\n\n3 new messages",
            postedAtMs = 42_000L,
        )
        val first = tracker.newCaptures(snapshot)
        assertEquals(listOf("safe context", "harmful line"), first.map { it.text })
        assertEquals(listOf(42_000L, 42_000L), first.map { it.postedAtMs })
        assertEquals(0, tracker.newCaptures(snapshot).size)

        val grown = snap(
            title = "Work group",
            text = "preview",
            bigText = "safe context\r\nharmful line\nnewest safe line",
            postedAtMs = 43_000L,
        )
        val additions = tracker.newCaptures(grown)
        assertEquals(listOf("newest safe line"), additions.map { it.text })
        assertEquals(listOf(43_000L), additions.map { it.postedAtMs })
    }

    @Test
    fun `multi-line text fallback is used when big text has no scannable lines`() {
        // Mutant: clean the whole text block once and the two real lines remain one queue row.
        val tracker = NotificationCapturePolicy.BurstTracker()
        val captures = tracker.newCaptures(
            snap(bigText = "3 new messages", text = "first safe\nsecond safe"),
        )

        assertEquals(listOf("first safe", "second safe"), captures.map { it.text })
    }

    @Test
    fun `messaging style multiline entries split and repeat their timestamp`() {
        // Mutant: clean each MessagingStyle entry whole and one diluted row carries both lines.
        val tracker = NotificationCapturePolicy.BurstTracker()
        val snapshot = snap(
            title = "Work group",
            text = "preview",
            messages = listOf("safe context\nharmful line"),
            messageTimesMs = listOf(1_000L),
        )
        val first = tracker.newCaptures(snapshot)
        assertEquals(listOf("safe context", "harmful line"), first.map { it.text })
        assertEquals(listOf(1_000L, 1_000L), first.map { it.postedAtMs })
        assertEquals(0, tracker.newCaptures(snapshot).size)
    }

    @Test
    fun `a rolling timestamped window captures only its new line`() {
        // Mutant: key timestamped identity by position and the shifted window suppresses "new".
        val tracker = NotificationCapturePolicy.BurstTracker()
        val initial = burst(listOf(1_000, 1_000), listOf("old", "repeat"))
        val rolled = burst(listOf(1_000, 1_000), listOf("repeat", "new"))

        assertEquals(listOf("old", "repeat"), tracker.newCaptures(initial).map { it.text })
        assertEquals(listOf("new"), tracker.newCaptures(rolled).map { it.text })
        assertEquals(0, tracker.newCaptures(rolled).size)
    }

    @Test
    fun `a rolling timestamped window with duplicate messages captures only its new line`() {
        // Mutant: key identity by timestamp and text and the initial duplicate collapses; key it by
        // position and the shifted window suppresses "new".
        val tracker = NotificationCapturePolicy.BurstTracker()
        val initial = burst(listOf(1_000, 1_000), listOf("repeat", "repeat"))
        val rolled = burst(listOf(1_000, 1_000), listOf("repeat", "new"))

        assertEquals(listOf("repeat", "repeat"), tracker.newCaptures(initial).map { it.text })
        assertEquals(listOf("new"), tracker.newCaptures(rolled).map { it.text })
        assertEquals(0, tracker.newCaptures(rolled).size)
    }

    @Test
    fun `an appended repeat with the same timestamp captures once with a distinct occurrence id`() {
        // Mutant: filter timestamped lines only by atMs > lastAtMs and the appended repeat disappears.
        val tracker = NotificationCapturePolicy.BurstTracker()
        val first = tracker.newCaptures(
            snap(messages = listOf("repeat"), messageTimesMs = listOf(1_000L)),
        )
        val grown = snap(
            messages = listOf("repeat", "repeat"),
            messageTimesMs = listOf(1_000L, 1_000L),
        )

        val appended = tracker.newCaptures(grown)

        assertEquals(listOf("repeat"), first.map { it.text })
        assertEquals(listOf("repeat"), appended.map { it.text })
        assertNotEquals(first.single().occurrenceId, appended.single().occurrenceId)
        assertEquals(0, tracker.newCaptures(grown).size)
    }

    @Test
    fun `same text and timestamp from a replacement sender captures Bob`() {
        // Mutant: sender-blind suffix/prefix overlap treats Bob's replacement as Alice's redelivery.
        val tracker = NotificationCapturePolicy.BurstTracker()
        val alice = snap(
            text = null,
            messages = listOf("same"),
            messageTimesMs = listOf(1_000L),
            messageSenders = listOf("Alice"),
        )
        val bob = alice.copy(messageSenders = listOf("Bob"))

        val first = tracker.newCaptures(alice)
        assertEquals(listOf("Alice"), first.map { it.contact })
        val replacement = tracker.newCaptures(bob)
        assertEquals(listOf("same"), replacement.map { it.text })
        assertEquals(listOf("Bob"), replacement.map { it.contact })
    }

    @Test
    fun `same sender redelivery adds zero after an appended different sender captures once`() {
        // Mutant: identity-only occurrence matching loses stable IDs on repeated delivery; text-only matching drops Bob.
        val tracker = NotificationCapturePolicy.BurstTracker()
        val alice = snap(
            text = null,
            messages = listOf("same"),
            messageTimesMs = listOf(1_000L),
            messageSenders = listOf("Alice"),
        )
        val grown = alice.copy(
            messages = listOf("same", "same"),
            messageTimesMs = listOf(1_000L, 1_000L),
            messageSenders = listOf("Alice", "Bob"),
        )

        val first = tracker.newCaptures(alice)
        assertEquals(0, tracker.newCaptures(alice).size)
        val appended = tracker.newCaptures(grown)
        assertEquals(listOf("Bob"), appended.map { it.contact })
        assertNotEquals(first.single().occurrenceId, appended.single().occurrenceId)
        assertEquals(0, tracker.newCaptures(grown).size)
    }

    @Test
    fun `rolled same-text window distinguishes a replacement sender`() {
        // Mutant: matching only time and text suppresses Bob when Alice's line leaves the rolling window replaced.
        val tracker = NotificationCapturePolicy.BurstTracker()
        val initial = snap(
            text = null,
            messages = listOf("old", "same"),
            messageTimesMs = listOf(900L, 1_000L),
            messageSenders = listOf("Alice", "Alice"),
        )
        val rolled = snap(
            text = null,
            messages = listOf("same"),
            messageTimesMs = listOf(1_000L),
            messageSenders = listOf("Bob"),
        )

        assertEquals(listOf("Alice", "Alice"), tracker.newCaptures(initial).map { it.contact })
        assertEquals(listOf("Bob"), tracker.newCaptures(rolled).map { it.contact })
    }

    @Test
    fun `stable sender identity distinguishes equal display names without display-name comparison`() {
        // Mutant: resolved contact alone cannot distinguish two people whose display labels are equal.
        val tracker = NotificationCapturePolicy.BurstTracker()
        val first = snap(
            text = null,
            messages = listOf("same"),
            messageTimesMs = listOf(1_000L),
            messageSenders = listOf("Same Name"),
            selfPersonId = "key:child",
            messageSenderIds = listOf("key:alice"),
            hasMessagingSelf = true,
        )
        val replacement = first.copy(messageSenderIds = listOf("key:bob"))

        assertEquals(listOf(Direction.INBOUND), tracker.newCaptures(first).map { it.direction })
        val captures = tracker.newCaptures(replacement)
        assertEquals(listOf("Same Name"), captures.map { it.contact })
        assertEquals(listOf(Direction.INBOUND), captures.map { it.direction })
    }

    @Test
    fun `explicit-self direction distinguishes a same-contact replacement`() {
        // Mutant: dropping direction evidence conflates an inbound line with the child's explicit-self reply.
        val tracker = NotificationCapturePolicy.BurstTracker()
        val inbound = snap(
            text = null,
            conversationTitle = "Mum",
            messages = listOf("same"),
            messageTimesMs = listOf(1_000L),
            messageSenders = listOf("Mum"),
            selfPersonId = "key:child",
            messageSenderIds = listOf("key:mum"),
            hasMessagingSelf = true,
        )
        val outbound = inbound.copy(
            messageSenders = listOf(null),
            messageSenderIds = listOf(null),
            messageExplicitSelf = listOf(true),
        )

        assertEquals(listOf(Direction.INBOUND), tracker.newCaptures(inbound).map { it.direction })
        val captures = tracker.newCaptures(outbound)
        assertEquals(listOf("Mum"), captures.map { it.contact })
        assertEquals(listOf(Direction.OUTBOUND), captures.map { it.direction })
    }

    @Test
    fun `adjacent identical lines keep distinct occurrence ids`() {
        // Mutant: use only notification key + postedAtMs and the real queue drops the second line.
        val first = NotificationCapturePolicy.BurstTracker().newCaptures(
            snap(bigText = "repeat\nrepeat", postedAtMs = 1_000L),
        )
        assertEquals(2, first.size)
        assertEquals(2, first.map { it.occurrenceId }.toSet().size)
        val dedupe = ScanDedupeTracker()
        assertTrue(dedupe.canEnqueue("whatsapp", "Mum", "repeat", 1_000L, ScanQueuePolicy.SOURCE_NOTIFICATION, first[0].occurrenceId))
        dedupe.record("whatsapp", "Mum", "repeat", 1_000L, ScanQueuePolicy.SOURCE_NOTIFICATION, first[0].occurrenceId)
        assertTrue(dedupe.canEnqueue("whatsapp", "Mum", "repeat", 1_000L, ScanQueuePolicy.SOURCE_NOTIFICATION, first[1].occurrenceId))
        dedupe.record("whatsapp", "Mum", "repeat", 1_000L, ScanQueuePolicy.SOURCE_NOTIFICATION, first[1].occurrenceId)
        assertFalse(dedupe.canEnqueue("whatsapp", "Mum", "repeat", 1_001L, ScanQueuePolicy.SOURCE_NOTIFICATION, first[0].occurrenceId))
        assertFalse(dedupe.canEnqueue("whatsapp", "Mum", "repeat", 1_001L, ScanQueuePolicy.SOURCE_NOTIFICATION, first[1].occurrenceId))
    }

    @Test
    fun `notification adapter feeds fresh redacted lines with positive-only direction into context and queue (#1708)`() {
        // Mutant: omitting the common recorder, reverting to hardcoded direction, or dropping the uncertainty flag
        // breaks direction forwarding or presents notification identity as verified.
        val service = java.io.File("src/full/java/com/familyshield/agent/services/NotificationCaptureService.kt").readText()
        // Context is recorded by the queue after the store confirmed a new line (NotificationReplayTest).
        assertTrue("notification capture must hand its lines to the queue", service.contains("queue.enqueueNotification("))
        assertFalse("only the queue may record context", service.contains("recordContextLine("))
        assertTrue(service.contains("redactedText = TextRedaction.redact(capture.text)"))
        assertTrue(service.contains("continuesTracked = capture.continuesTracked"))
        assertTrue(service.contains("direction = capture.direction"))
        assertTrue(service.contains("sourceIdentity = \"notification:\${capture.key}\""))
        val queue = java.io.File("src/main/java/com/familyshield/agent/social/SocialScanQueue.kt").readText()
        assertTrue(queue.substringAfter("fun enqueueNotification(").substringBefore("suspend fun enqueueDurable(").contains("contactUncertain = true"))
    }

    @Test
    fun `positive-only direction across all 14 monitored apps on notification path (#1708)`() {
        // Mutant: comparing display names instead of stable Person key/uri or documented MessagingStyle
        // null-sender self signal breaks display-name-only / incomparable-scheme neutrality.
        val packageByAppKey = mapOf(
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
            "facebook" to "com.facebook.katana",
            "facebook_lite" to "com.facebook.lite",
            "messenger" to "com.facebook.orca",
        )
        assertEquals(MonitoredApps.APP_KEYS, packageByAppKey.keys)
        for ((appKey, pkg) in packageByAppKey) {
            // 1. Comparable stable Person.key: sender key != self key -> INBOUND.
            val inboundKey = NotificationCapturePolicy.capturesFor(
                snap(
                    pkg = pkg,
                    key = "0|$pkg|1|null|1",
                    text = null,
                    messages = listOf("hurtful incoming"),
                    messageTimesMs = listOf(1_000L),
                    messageSenders = listOf("Other Person"),
                    selfPersonId = "key:child-self-id",
                    messageSenderIds = listOf("key:other-person-id"),
                    hasMessagingSelf = true,
                ),
                NotificationCapturePolicy.BurstTracker(),
            ) { _, _ -> true }
            assertEquals(appKey, listOf(Direction.INBOUND), inboundKey.map { it.direction })

            // 2. Comparable stable Person.key: sender key == self key -> OUTBOUND.
            val outboundKey = NotificationCapturePolicy.capturesFor(
                snap(
                    pkg = pkg,
                    key = "0|$pkg|2|null|2",
                    text = null,
                    messages = listOf("child inline reply"),
                    messageTimesMs = listOf(2_000L),
                    messageSenders = listOf("Child User"),
                    selfPersonId = "key:child-self-id",
                    messageSenderIds = listOf("key:child-self-id"),
                    hasMessagingSelf = true,
                ),
                NotificationCapturePolicy.BurstTracker(),
            ) { _, _ -> true }
            assertEquals(appKey, listOf(Direction.OUTBOUND), outboundKey.map { it.direction })

            // 3. Documented Android MessagingStyle.Message null-sender self signal -> OUTBOUND.
            val explicitSelf = NotificationCapturePolicy.capturesFor(
                snap(
                    pkg = pkg,
                    key = "0|$pkg|3|null|3",
                    text = null,
                    conversationTitle = "Other Person",
                    messages = listOf("documented null-sender self reply"),
                    messageTimesMs = listOf(3_000L),
                    messageSenders = listOf(null),
                    messageSenderIds = listOf(null),
                    messageExplicitSelf = listOf(true),
                    hasMessagingSelf = true,
                ),
                NotificationCapturePolicy.BurstTracker(),
            ) { _, _ -> true }
            assertEquals(appKey, listOf(Direction.OUTBOUND), explicitSelf.map { it.direction })

            // 4. Display-name-only sender (no stable key/uri, not explicit null-sender) -> UNKNOWN, still scanned.
            val displayNameOnly = NotificationCapturePolicy.capturesFor(
                snap(
                    pkg = pkg,
                    key = "0|$pkg|4|null|4",
                    text = null,
                    messages = listOf("display name only message"),
                    messageTimesMs = listOf(4_000L),
                    messageSenders = listOf("Same Name"),
                    selfPersonId = null,
                    messageSenderIds = listOf(null),
                    messageExplicitSelf = listOf(false),
                    hasMessagingSelf = true,
                ),
                NotificationCapturePolicy.BurstTracker(),
            ) { _, _ -> true }
            assertEquals(appKey, listOf("display name only message"), displayNameOnly.map { it.text })
            assertEquals(appKey, listOf(Direction.UNKNOWN), displayNameOnly.map { it.direction })

            // 5. Incomparable stable ID schemes (`key:` vs `uri:`) -> UNKNOWN, still scanned.
            val incomparableScheme = NotificationCapturePolicy.capturesFor(
                snap(
                    pkg = pkg,
                    key = "0|$pkg|5|null|5",
                    text = null,
                    messages = listOf("incomparable id scheme"),
                    messageTimesMs = listOf(5_000L),
                    messageSenders = listOf("Other Person"),
                    selfPersonId = "key:child-self-id",
                    messageSenderIds = listOf("uri:tel:+15550000"),
                    hasMessagingSelf = true,
                ),
                NotificationCapturePolicy.BurstTracker(),
            ) { _, _ -> true }
            assertEquals(appKey, listOf(Direction.UNKNOWN), incomparableScheme.map { it.direction })

            // 6. Plain notification without MessagingStyle -> UNKNOWN, still scanned.
            val plain = NotificationCapturePolicy.capturesFor(
                snap(
                    pkg = pkg,
                    key = "0|$pkg|6|null|6",
                    title = "Other Person",
                    text = "plain notification line",
                ),
                NotificationCapturePolicy.BurstTracker(),
            ) { _, _ -> true }
            assertEquals(appKey, listOf(Direction.UNKNOWN), plain.map { it.direction })
        }
    }

    @Test
    fun `durable identity accepts timestamped notifications but not fallback or screen ids`() {
        // Mutant: accepting every nonblank occurrence ID permanently suppresses position/text fallbacks.
        val timestamped = NotificationCapturePolicy.BurstTracker().newCaptures(
            snap(messages = listOf("repeat"), messageTimesMs = listOf(1_000L)),
        ).single().occurrenceId
        val fallback = NotificationCapturePolicy.BurstTracker().newCaptures(
            snap(messages = listOf("repeat")),
        ).single().occurrenceId

        assertTrue(ScanQueuePolicy.hasDurableOccurrenceIdentity(ScanQueuePolicy.SOURCE_NOTIFICATION, timestamped))
        assertFalse(ScanQueuePolicy.hasDurableOccurrenceIdentity(ScanQueuePolicy.SOURCE_NOTIFICATION, fallback))
        assertFalse(ScanQueuePolicy.hasDurableOccurrenceIdentity(ScanQueuePolicy.SOURCE_NOTIFICATION, "key:0:0:${"a".repeat(64)}"))
        assertFalse(ScanQueuePolicy.hasDurableOccurrenceIdentity(ScanQueuePolicy.SOURCE_NOTIFICATION, "key:0:${"a".repeat(64)}:i:o0"))
        assertTrue("marks of earlier builds", ScanQueuePolicy.hasDurableOccurrenceIdentity(ScanQueuePolicy.SOURCE_NOTIFICATION, "key:1000:1:${"a".repeat(64)}"))
        assertTrue(ScanQueuePolicy.hasDurableOccurrenceIdentity(ScanQueuePolicy.SOURCE_SMS, "sms:1"))
        assertFalse(ScanQueuePolicy.hasDurableOccurrenceIdentity(ScanQueuePolicy.SOURCE_SMS, " "))
        assertFalse(ScanQueuePolicy.hasDurableOccurrenceIdentity(ScanQueuePolicy.SOURCE_SCREEN, timestamped))
    }
}