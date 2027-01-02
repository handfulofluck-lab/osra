package com.familyshield.agent.social

import android.content.Context
import com.familyshield.agent.data.AgentSettings
import com.familyshield.agent.data.ConsentState
import com.familyshield.agent.data.RuleRepository
import com.familyshield.agent.data.db.PendingScanDao
import com.familyshield.agent.data.db.PendingScanEntity
import com.familyshield.agent.data.db.SmsHarvestOccurrenceEntity
import com.familyshield.agent.network.ApiService
import com.familyshield.agent.social.NotificationCapturePolicy.BurstTracker
import com.familyshield.agent.setup.ManagedDecision
import com.familyshield.agent.setup.PairingDecision
import com.familyshield.agent.setup.PairingLifecycleState
import com.familyshield.agent.setup.ScanScopeDecision
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import org.mockito.Mockito

/**
 * A notification that Android shows again after a restart, whole or without its older lines, must add neither a
 * scan nor context, and a new message must always be scanned. Every row runs the real tracker and the real queue
 * against one store that survives the restarts, so the counts are what the phone would send.
 */
class NotificationReplayTest {

    /** The marks and rows that stay on the phone across a restart. Marks are never pruned here, as on a phone without SMS access. */
    private class Store : PendingScanDao {
        val marks = sortedSetOf<String>()
        val rows = mutableListOf<PendingScanEntity>()
        var beforeInsert: (suspend () -> Unit)? = null
        var failReads = 0

        override suspend fun insert(scan: PendingScanEntity): Long {
            beforeInsert?.invoke()
            rows += scan.copy(id = rows.size + 1L)
            return rows.size.toLong()
        }
        override suspend fun insertOccurrenceMarker(marker: SmsHarvestOccurrenceEntity): Long =
            if (marks.add(marker.occurrenceId)) 1L else -1L
        override suspend fun scanMarksBetween(from: String, until: String): List<String> {
            if (failReads-- > 0) throw IllegalStateException("synthetic read failure")
            return marks.filter { it >= from && it < until }
        }
        override suspend fun pruneOccurrenceMarkers(stage: String, keep: Int, maxPrunableTs: Long) {}
        override suspend fun oldest(limit: Int): List<PendingScanEntity> = emptyList()
        override suspend fun oldestForScope(scope: String, limit: Int): List<PendingScanEntity> = emptyList()
        override suspend fun newestForScope(scope: String, notAfter: Long, limit: Int): List<PendingScanEntity> = emptyList()
        override suspend fun countForScope(scope: String): Int = rows.size
        override suspend fun deleteOtherScopes(scope: String): Int = 0
        override suspend fun deleteForApp(app: String): Int = 0
        override suspend fun deleteForAppUpTo(app: String, upTo: Long): Int = 0
        override suspend fun deleteAll(): Int = 0
        override suspend fun deleteOldestOfFullestChat(): Int = 0
        override suspend fun newestOf(app: String): Long? = null
        override suspend fun apps(): List<String> = emptyList()
        override suspend fun delete(id: Long) {}
        override suspend fun bumpAttempts(id: Long) {}
        override suspend fun setEventId(id: Long, eventId: String) {}
        override suspend fun count(): Int = rows.size
        override suspend fun purge(olderThanMs: Long, maxAttempts: Int): Int = 0
    }

    private data class Line(val text: String, val atMs: Long, val dir: Direction = Direction.UNKNOWN, val sender: String = "Alex")

    /** One run of the app: tracker, duplicate memory and context are new, the store is kept. */
    private class Phone(val store: Store, var period: String? = "p1") {
        private val tracker = BurstTracker()
        val queue: SocialScanQueue

        init {
            val settings = Mockito.mock(AgentSettings::class.java)
            Mockito.`when`(settings.baseUrlSync()).thenReturn("https://api.staging.osratech.com")
            Mockito.`when`(settings.mayCollectSync(Mockito.anyBoolean(), Mockito.anyBoolean())).thenReturn(true)
            Mockito.`when`(settings.pairingGenerationSync()).thenReturn("generation")
            Mockito.`when`(settings.consentPeriodSync()).thenAnswer { period }
            val paired = PairingDecision(
                state = PairingLifecycleState.PAIRED,
                canSignAndUpload = true,
                managed = ManagedDecision.MANAGED,
                mayCollect = true,
                scanScopeDecision = ScanScopeDecision.Value("child:device"),
                collectScope = "child:device",
            )
            runBlocking { Mockito.`when`(settings.classifyPairingState(Mockito.any(), Mockito.any())).thenReturn(paired) }
            val rules = Mockito.mock(RuleRepository::class.java)
            Mockito.`when`(rules.socialMonitoringEnabled(Mockito.anyString())).thenReturn(true)
            queue = SocialScanQueue(
                Mockito.mock(ApiService::class.java), settings, rules, store,
                Mockito.mock(Context::class.java), Mockito.mock(ConsentState::class.java),
            )
            queue.contextEnabled = true
            queue.elapsedClock = { 1_000L }
        }

        fun capture(lines: List<Line>, userId: Int = 0): List<NotificationCapturePolicy.Capture> = tracker.newCaptures(
            NotificationCapturePolicy.Snapshot(
                packageId = "com.whatsapp",
                key = KEY,
                title = "Chat",
                messages = lines.map { it.text },
                messageTimesMs = lines.map { it.atMs },
                messageSenders = lines.map { it.sender },
                selfPersonId = "key:me",
                messageSenderIds = lines.map {
                    when (it.dir) {
                        Direction.INBOUND -> "key:other"
                        Direction.OUTBOUND -> "key:me"
                        Direction.UNKNOWN -> null
                    }
                },
                userId = userId,
            ),
        )

        fun post(captures: List<NotificationCapturePolicy.Capture>) = queue.enqueueNotification(
            captures.map {
                SocialScanQueue.NotificationLine(
                    app = it.appKey, appPackage = "com.whatsapp", contact = it.contact, text = it.text,
                    redactedText = it.text, atMs = it.postedAtMs, occurrenceId = NotificationCapturePolicy.occurrenceIdOf(it),
                    sourceIdentity = "notification:${it.key}", continuesTracked = it.continuesTracked,
                    userId = it.userId, direction = it.direction,
                )
            },
            isConsentPaused = { false },
        )

        /** Shows one notification; returns how many scans and how many context lines it added. */
        fun show(vararg lines: Line, userId: Int = 0): Pair<Int, Int> = runBlocking {
            val scans = store.rows.size
            val context = queue.contextBuffer.trackedOccurrenceCount
            post(capture(lines.toList(), userId)).join()
            store.rows.size - scans to queue.contextBuffer.trackedOccurrenceCount - context
        }
    }

    private fun restarts(store: Store, times: Int = 3, vararg lines: Line) =
        repeat(times) { assertEquals("restart ${it + 1}", 0 to 0, Phone(store).show(*lines)) }

    // Mutant: noticing the new settings period only at the first line drops the second one from the context.
    @Test
    fun `all lines of the first notification of a settings period are context`() {
        val phone = Phone(Store())
        assertEquals(2 to 2, phone.show(Line("one", 1_000L), Line("two", 1_001L)))
        phone.period = "p2"
        assertEquals("only the two new ones are left", 2 to 0, phone.show(Line("three", 2_000L), Line("four", 2_001L)))
        assertEquals(2, phone.queue.contextBuffer.trackedOccurrenceCount)
    }

    @Test
    fun `a line of the period before is stored, but it is no context of the present one`() = runBlocking {
        val phone = Phone(Store())
        assertEquals(1 to 1, phone.show(Line("one", 1_000L)))
        val under = phone.queue.readUnder()
        phone.period = "p2"
        var context = 0
        assertTrue(phone.queue.enqueueDurable("whatsapp", "Alex", "two", occurrenceId = "t", readUnder = under, onNewContextLine = { context++ }))
        assertEquals(listOf("p1", "p1"), phone.store.rows.map { it.consentPeriod })
        assertEquals(0, context)
    }

    // Mutant: numbering lines by their position in the whole notification makes every shortened one new.
    @Test
    fun `every shortened notification after a restart adds nothing`() {
        for (length in listOf(2, 3, 5, 9)) {
            val lines = List(length) { Line("same words", 1_000L + it) }
            val store = Store()
            // The context buffer keeps the last three lines of a chat.
            assertEquals(length, Phone(store).show(*lines.toTypedArray()).first)
            for (from in 0 until length) restarts(store, times = 3, lines = lines.drop(from).toTypedArray())
            assertEquals(length, store.rows.size)
        }
    }

    // Mutant: recording context before the store has confirmed the line fills the new run's context with old lines.
    @Test
    fun `a full replay leaves the context of the new run empty`() {
        val store = Store()
        val lines = arrayOf(Line("first line", 1_000L), Line("second line", 2_000L))
        assertEquals(2 to 2, Phone(store).show(*lines))
        restarts(store, lines = lines)
    }

    // Mutant: matching on text alone, or holding a whole notification, loses a later message with the same words.
    @Test
    fun `a later message with the same words is scanned and used as context`() {
        val store = Store()
        Phone(store).show(Line("same", 1_000L))
        assertEquals(1 to 1, Phone(store).show(Line("same", 1_000L), Line("same", 2_000L)))
    }

    @Test
    fun `equal lines at one time are all scanned once`() {
        val store = Store()
        val twice = arrayOf(Line("same", 1_000L), Line("same", 1_000L))
        assertEquals(2 to 2, Phone(store).show(*twice))
        restarts(store, lines = twice)
        restarts(store, lines = arrayOf(twice[0]))
    }

    // Mutant: letting one stored mark stand for both lines loses the second message.
    @Test
    fun `a line more than the stored marks explain is scanned but is not context`() {
        val store = Store()
        Phone(store).show(Line("same", 1_000L))
        val grown = arrayOf(Line("same", 1_000L), Line("same", 1_000L))
        assertEquals(1 to 0, Phone(store).show(*grown))
        restarts(store, lines = grown)
    }

    // Mutant: storing the line under the ID it came with finds the mark of another line, and the message is lost.
    @Test
    fun `a further line whose number is taken gets the next one`() {
        val store = Store()
        Phone(store).show(Line("same", 1_000L, Direction.OUTBOUND), Line("same", 1_000L, Direction.INBOUND))
        val shown = arrayOf(Line("same", 1_000L, Direction.INBOUND), Line("same", 1_000L, Direction.INBOUND))
        assertEquals(1 to 0, Phone(store).show(*shown))
        assertEquals(3, store.rows.size)
        restarts(store, lines = shown)
    }

    @Test
    fun `two texts at one time are kept apart`() {
        val store = Store()
        val lines = arrayOf(Line("one", 1_000L), Line("two", 1_000L))
        assertEquals(2 to 2, Phone(store).show(*lines))
        restarts(store, lines = lines)
        restarts(store, lines = arrayOf(lines[1]))
    }

    // Mutant: resetting the ordinal for a replaced single line gives the second sender the first one's mark.
    @Test
    fun `while the app runs a second sender with the same words is a new line`() {
        val store = Store()
        val phone = Phone(store)
        assertEquals(1 to 1, phone.show(Line("same", 1_000L, sender = "Alex")))
        assertEquals(1 to 1, phone.show(Line("same", 1_000L, sender = "Sam")))
        assertEquals(0 to 0, phone.show(Line("same", 1_000L, sender = "Sam")))
    }

    @Test
    fun `a changed direction is new while a missing one is not, also after a restart`() {
        val (i, o, u) = listOf(Direction.INBOUND, Direction.OUTBOUND, Direction.UNKNOWN).map { Line("same", 1_000L, it) }
        fun steps(vararg lines: Line, restart: Boolean): String {
            val store = Store()
            var phone = Phone(store)
            return lines.joinToString("") {
                if (restart) phone = Phone(store)
                phone.show(it).first.toString()
            }
        }
        val expected = listOf(
            Triple(listOf(i, u, o), "101", "101"),
            Triple(listOf(u, i, o), "100", "100"),
            Triple(listOf(i, o, i), "111", "110"),
            Triple(listOf(i, o, i, o), "1111", "1100"),
            Triple(listOf(u, i), "10", "10"),
            Triple(listOf(i, u), "10", "10"),
            Triple(listOf(o, u), "10", "10"),
            Triple(listOf(u, o), "10", "10"),
            Triple(listOf(i, o), "11", "11"),
        )
        for ((lines, live, cold) in expected) {
            val name = lines.joinToString("") { it.dir.name.take(1) }
            assertEquals("$name while running", live, steps(*lines.toTypedArray(), restart = false))
            assertEquals("$name with restarts", cold, steps(*lines.toTypedArray(), restart = true))
        }
    }

    // Mutant: taking compatible marks in input order reports a replay as new.
    @Test
    fun `definite directions are matched before unknown ones`() {
        val i = Direction.INBOUND
        val o = Direction.OUTBOUND
        val u = Direction.UNKNOWN
        assertEquals(emptySet<Int>(), NotificationLineMarks.unmatched(stored = listOf(u, o), lines = listOf(u, i)))
        assertEquals(emptySet<Int>(), NotificationLineMarks.unmatched(stored = listOf(i, o), lines = listOf(i)))
        assertEquals(setOf(2), NotificationLineMarks.unmatched(stored = listOf(i, o), lines = listOf(i, o, i)))
    }

    @Test
    fun `the match is the largest possible one for all lists up to four lines`() {
        val all = Direction.values().toList()
        fun lists(max: Int): List<List<Direction>> =
            generateSequence(all.map { listOf(it) }) { p -> p.flatMap { l -> all.map { l + it } } }.take(max).flatten().toList()
        fun fits(a: Direction, b: Direction) = a == b || a == Direction.UNKNOWN || b == Direction.UNKNOWN
        fun best(lines: List<Direction>, marks: List<Direction>): Int {
            val line = lines.firstOrNull() ?: return 0
            val without = best(lines.drop(1), marks)
            return marks.indices.filter { fits(line, marks[it]) }
                .maxOfOrNull { k -> 1 + best(lines.drop(1), marks.filterIndexed { n, _ -> n != k }) }?.let { maxOf(it, without) } ?: without
        }
        val lists = lists(4)
        assertEquals(120, lists.size)
        for (lines in lists) for (marks in lists) {
            assertEquals("$lines against $marks", lines.size - best(lines, marks), NotificationLineMarks.unmatched(marks, lines).size)
        }
    }

    private fun earlierMark(line: Line, position: Int) =
        "$KEY:${line.atMs}:$position:${ConversationCapturePolicy.occurrenceSignature(line.text)}"

    // Mutant: ignoring marks of the earlier build scans every old notification once more after the update.
    @Test
    fun `a line with a mark of an earlier build is held, also after three restarts`() {
        for (length in listOf(1, 2, 3, 5, 9)) {
            val lines = List(length) { Line("same words", 1_000L + it) }
            val store = Store().apply { lines.forEachIndexed { n, line -> marks += earlierMark(line, n) } }
            for (from in 0 until length) restarts(store, lines = lines.drop(from).toTypedArray())
            assertEquals("held lines leave no new mark", length, store.marks.size)
        }
    }

    @Test
    fun `an earlier mark holds a repeat at its own time and nothing else`() {
        val old = Line("same", 1_000L)
        val store = Store().apply { marks += earlierMark(old, 0); marks += earlierMark(old, 1) }
        assertEquals(0 to 0, Phone(store).show(old, old))
        assertEquals("a later time is always new", 1 to 1, Phone(store).show(old, Line("same", 1_001L)))
        assertEquals("another text at that time is new", 1 to 1, Phone(store).show(old, Line("other", 1_000L)))
    }

    // Mutant: matching an earlier mark one to one, as a present mark is.
    @Test
    fun `one earlier mark holds every equal line of its time, a present mark stands for one line`() {
        val lines = Array(3) { Line("same", 1_000L) }
        val later = Array(3) { Line("same", 1_001L) }
        val earlier = Store().apply { marks += earlierMark(lines[0], 0) }
        assertEquals(0 to 0, Phone(earlier).show(*lines))
        assertEquals("a millisecond later all are new", 3 to 3, Phone(earlier).show(*later))
        val present = Store()
        assertEquals(1 to 1, Phone(present).show(lines[0]))
        assertEquals("the other two are scanned", 2 to 0, Phone(present).show(*lines))
    }

    // Mutant: recording a held line as sent swallows the same words when the child opens the chat.
    @Test
    fun `a held line is still scanned when the open chat shows it`() = runBlocking {
        val old = Line("same", 1_000L)
        val phone = Phone(Store().apply { marks += earlierMark(old, 0) })
        assertEquals(0 to 0, phone.show(old))
        assertTrue(phone.queue.enqueueDurable("whatsapp", "Alex", "same", nowMs = 2_000L, occurrenceId = "screen-1"))
        assertEquals(1, phone.store.rows.size)
    }

    // Mutant: a prefix check without the exact end treats a key that contains colons as another line's mark.
    @Test
    fun `keys with colons do not collide`() {
        val line = Line("same", 1_000L)
        val signature = ConversationCapturePolicy.occurrenceSignature("same")
        val store = Store().apply { marks += "$KEY:1000:7:2000:0:$signature"; marks += "x$KEY:1000:0:$signature" }
        assertEquals(1 to 1, Phone(store).show(line))
    }

    @Test
    fun `the second app copy keeps its own marks`() {
        val store = Store()
        Phone(store).show(Line("same", 1_000L))
        assertEquals(1 to 1, Phone(store).show(Line("same", 1_000L), userId = 999))
    }

    // Mutant: handing each update to its own job lets a later line in between two lines of the earlier update.
    @Test
    fun `updates are stored in the order in which they arrive`() = runBlocking {
        val store = Store()
        val gate = CompletableDeferred<Unit>()
        val reached = CompletableDeferred<Unit>()
        store.beforeInsert = { reached.complete(Unit); gate.await() }
        val phone = Phone(store)
        val start = listOf(Line("one", 1_000L), Line("two", 1_000L), Line("three", 1_000L))
        val first = phone.post(phone.capture(start))
        reached.await()
        val second = phone.post(phone.capture(start + Line("four", 2_000L)))
        // The later update has to be waiting before the first line is let through.
        kotlinx.coroutines.delay(200)
        gate.complete(Unit)
        listOf(first, second).forEach { it.join() }
        assertEquals(listOf("one", "two", "three", "four"), store.rows.map { it.text })
    }

    // Mutant: taking the time when the line is stored lets a waiting line outlive its seven days.
    @Test
    fun `a line is as old as the moment the phone handled it, however late it is stored`() = runBlocking {
        val store = Store()
        val reached = CompletableDeferred<Unit>()
        val gate = CompletableDeferred<Unit>()
        store.beforeInsert = { reached.complete(Unit); gate.await() }
        val phone = Phone(store)
        var clock = 5_000L
        phone.queue.waitingClock = { clock }
        val first = phone.post(phone.capture(listOf(Line("one", 1_000L))))
        reached.await()
        val second = phone.post(phone.capture(listOf(Line("two", 2_000L))))
        clock = 9_000L
        gate.complete(Unit)
        listOf(first, second).forEach { it.join() }
        assertEquals(listOf(5_000L, 5_000L), store.rows.map { it.createdAt })
    }

    // Mutant: using the time the notification carries, as before ADR-0073, scans the copy in the open chat as well.
    @Test
    fun `an old notification and the same message in the open chat are one scan`() = runBlocking {
        val phone = Phone(Store())
        assertEquals(1 to 1, phone.show(Line("same", 1_000L)))
        assertTrue(phone.queue.enqueueDurable("whatsapp", "Alex", "same", occurrenceId = "screen-1"))
        assertEquals(1, phone.store.rows.size)
    }

    // Mutant: ignoring that the context was cleared adds a line that was read before.
    @Test
    fun `a line that was read before the context was cleared is not added after it`() = runBlocking {
        val store = Store()
        val reached = CompletableDeferred<Unit>()
        val gate = CompletableDeferred<Unit>()
        store.beforeInsert = { reached.complete(Unit); gate.await() }
        val phone = Phone(store)
        val job = phone.post(phone.capture(listOf(Line("before", 1_000L))))
        reached.await()
        phone.queue.onAllContextInvalidated()
        gate.complete(Unit)
        job.join()
        assertEquals(0, phone.queue.contextBuffer.trackedOccurrenceCount)
        assertEquals(1 to 1, phone.show(Line("before", 1_000L), Line("after", 2_000L)))
    }

    // Mutant: treating a failed read as "no marks" scans an old line again.
    @Test
    fun `a failed read of the marks adds nothing and stores no mark`() {
        val line = Line("same", 1_000L)
        val store = Store().apply { marks += earlierMark(line, 0) }
        store.failReads = 1
        assertEquals(0 to 0, Phone(store).show(line))
        assertEquals(1, store.marks.size)
    }

    @Test
    fun `no mark names a sender or a contact`() {
        val store = Store()
        Phone(store).show(Line("hello", 1_000L, Direction.INBOUND, sender = "Alexandra"))
        val mark = store.marks.single()
        assertEquals("$KEY:1000:${ConversationCapturePolicy.occurrenceSignature("hello")}:i:o0", mark)
        assertFalse(store.marks.any { "Alexandra" in it || "other" in it || "hello" in it })
    }

    private companion object {
        const val KEY = "0|com.whatsapp|1|null|10123"
    }
}
