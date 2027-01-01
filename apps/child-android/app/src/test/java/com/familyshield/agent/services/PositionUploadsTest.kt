package com.familyshield.agent.services

import com.familyshield.agent.data.db.PendingPingDao
import com.familyshield.agent.data.db.PendingPingEntity
import com.familyshield.agent.location.FixPoint
import com.familyshield.agent.location.LocationFreshnessPolicy
import com.familyshield.agent.network.dto.LocationPingBatchDto
import com.familyshield.agent.network.dto.LocationPingDto
import com.familyshield.agent.services.PositionUploads.Outcome
import java.io.IOException
import java.time.Instant
import kotlinx.coroutines.awaitCancellation
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeoutOrNull
import kotlinx.coroutines.yield
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * #1867, #2166 review: positions go up only in the pairing and the consent they were collected in. Synthetic positions;
 * the phone's clock and the time since boot run together from [BOOT_WALL_MS].
 */
class PositionUploadsTest {

    private class Rows : PendingPingDao {
        val rows = mutableListOf<PendingPingEntity>()
        var failClear = false
        private var nextId = 1L
        override suspend fun insertAll(pings: List<PendingPingEntity>) { pings.forEach { rows += it.copy(id = nextId++) } }
        override suspend fun all() = rows.sortedBy { it.timestamp }
        override suspend fun clear() { if (failClear) throw IOException("disk") else rows.clear() }
        override suspend fun deleteByIds(ids: List<Long>) { rows.removeAll { it.id in ids } }
    }

    private class Owner : StoredPingOwner { override var name: String? = null }

    private var pairing: String? = "pairing-1"
    private var epoch = 0L
    private var paused = false
    private var resumedAt = 0L
    private var now = 1_000_000L
    private var wallShift = 0L
    private val rows = Rows()
    private val owner = Owner()
    private val sent = mutableListOf<List<LocationPingDto>>()
    private var onPost: (Int) -> Unit = {}

    /** The phone went back to sleep: no answer comes. */
    private var asleep = false
    private var holds = 0
    private var released = 0

    private fun wall() = BOOT_WALL_MS + now + wallShift

    /** A new one is what a restart of the app gives. */
    private fun newUploads() = PositionUploads(
        period = { CollectionPeriod(pairing, epoch) },
        ownerName = { pairing?.let { "$it/$epoch" } },
        paused = { paused },
        resumedAtMs = { resumedAt },
        dao = rows,
        storedOwner = owner,
        post = { batch: LocationPingBatchDto ->
            onPost(sent.size + 1)
            if (asleep) awaitCancellation()
            sent += batch.pings
        },
        nowMs = { now },
        nowWallMs = ::wall,
        log = {},
        keepAwake = { holds++; { released++ } },
        awakeUploadMs = 100L,
    )

    private var uploads = newUploads()

    /** Asked and answered at once, unless [askedIn] was noted earlier. */
    private fun add(takenAtMs: Long = now, lat: Double = 1.0, askedIn: CollectionPeriod? = uploads.periodForRequest()) = uploads.add(
        askedIn,
        FixPoint(takenAtMs, lat, 2.0, 10f),
        LocationPingDto(lat, 2.0, 10f, Instant.ofEpochMilli(BOOT_WALL_MS + takenAtMs).toString()),
    )

    private fun flush(): Outcome = runBlocking { uploads.flush() }
    private fun pause() { paused = true; epoch++ }
    private fun grant() { resumedAt = wall(); paused = false }

    /** [count] positions, 30 s apart, that could not be sent. */
    private fun store(count: Int) {
        repeat(count) { now += 30_000L; add() }
        onPost = { throw IOException("offline") }
        assertEquals(Outcome.FAILED, flush())
        assertEquals(count, rows.rows.size)
        onPost = {}
    }

    /** Ahmed's row. Mutant: compare only the pause counter in `withMemory`, and the second pairing gets nothing, but an "ok". */
    @Test
    fun `a position sent for one pairing is sent once more for the next, and only then counts as there`() {
        val cached = now
        add(cached)
        assertEquals(Outcome.UPLOADED, flush())
        assertTrue(uploads.isOnServer(cached))
        pairing = "pairing-2"
        assertFalse(uploads.isOnServer(cached))
        assertNull(uploads.lastUploadMs())
        assertTrue(add(cached).queued)
        assertFalse(uploads.isOnServer(cached))
        assertEquals(Outcome.UPLOADED, flush())
        assertTrue(uploads.isOnServer(cached))
        assertFalse(add(cached).queued)
        assertEquals(listOf(1, 1), sent.map { it.size })
    }

    /** Mutants: keep the motion across pairings; keep the positions that wait in memory. */
    @Test
    fun `a new pairing starts at rest and with nothing waiting`() {
        add()
        now += 60_000L
        assertTrue(add(lat = 1.01).moving)
        pairing = "pairing-2"
        now += 60_000L
        assertFalse(add(lat = 1.02).moving)
        flush()
        assertEquals(listOf(1.02), sent.single().map { it.lat })
    }

    /** Mutant: send the stored rows without asking whose they are. */
    @Test
    fun `positions stored in one pairing are never sent in another, also after a restart`() {
        store(3)
        pairing = "pairing-2"
        uploads = newUploads()
        assertEquals(Outcome.NOTHING, flush())
        assertEquals(0, rows.rows.size)
        assertEquals(0, sent.size)
    }

    @Test
    fun `positions stored before a restart are sent after it`() {
        store(3)
        uploads = newUploads()
        assertEquals(Outcome.UPLOADED, flush())
        assertEquals(listOf(3), sent.map { it.size })
    }

    /**
     * Seen on a simulated phone: without a server, each start of the app stored the last position once more.
     * Mutant: leave out the `drop` of what is stored already, and it is stored and sent twice.
     */
    @Test
    fun `the same position given again after a restart is stored and sent once`() {
        val last = now
        add(last)
        onPost = { throw IOException("offline") }
        assertEquals(Outcome.FAILED, flush())
        uploads = newUploads()
        assertTrue(add(last).queued)
        assertEquals(Outcome.FAILED, flush())
        assertEquals(1, rows.rows.size)
        uploads = newUploads()
        add(last)
        now += 60_000L
        add()
        onPost = {}
        assertEquals(Outcome.UPLOADED, flush())
        assertEquals(listOf(now, last).map { Instant.ofEpochMilli(BOOT_WALL_MS + it).toString() }, sent.single().map { it.timestamp })
        assertTrue(uploads.isOnServer(last))
        assertTrue(rows.rows.isEmpty())
    }

    /** Mutant: compare only the time, and the second place is lost. */
    @Test
    fun `another place with the same time is another position`() {
        add(lat = 1.0)
        onPost = { throw IOException("offline") }
        flush()
        uploads = newUploads()
        add(lat = 1.5)
        onPost = {}
        flush()
        assertEquals(setOf(1.0, 1.5), sent.single().map { it.lat }.toSet())
    }

    /** The lead's decision, osra-security#250. Mutants: count them as ours; send them when deleting them fails. */
    @Test
    fun `rows of an older app version, without a name, are never sent`() {
        rows.rows += PendingPingEntity(9, 1.0, 2.0, 10f, wall())
        rows.failClear = true
        assertThrows(IOException::class.java) { flush() }
        assertThrows(IOException::class.java) { flush() }
        rows.failClear = false
        now += 30_000L
        add(lat = 1.5)
        assertEquals(Outcome.UPLOADED, flush())
        assertEquals(listOf(1.5), sent.single().map { it.lat })
        store(2)
        assertEquals(Outcome.UPLOADED, flush())
        assertEquals(listOf(1, 2), sent.map { it.size })
    }

    /** The lead's and Codex's row. Mutant: take the period when the answer comes instead of when it was asked. */
    @Test
    fun `after a new pairing a late answer is dropped and a new request sends the same position`() {
        val cached = now
        val before = uploads.periodForRequest()
        pairing = "pairing-2"
        assertFalse(add(cached, askedIn = before).queued)
        assertEquals(Outcome.NOTHING, flush())
        assertTrue(add(cached, askedIn = uploads.periodForRequest()).queued)
        assertEquals(Outcome.UPLOADED, flush())
        assertEquals(1, sent.size)
    }

    /** Mutants: compare the pairing only; hand out a period during the pause. The position itself is new each time. */
    @Test
    fun `an answer to a request from before or during a pause is dropped after it`() {
        val before = uploads.periodForRequest()
        pause()
        val during = uploads.periodForRequest()
        assertNull(during)
        grant()
        now += 30_000L
        assertFalse(add(askedIn = before).queued)
        assertFalse(add(askedIn = during).queued)
        assertTrue(add().queued)
    }

    /** Codex's row, osra-security#250. Mutant: drop `mayGoOn` and the rest goes up while consent is paused. */
    @Test
    fun `a pause after the first part stops the upload and discards the rest`() {
        store(700)
        onPost = { if (it == 1) pause() }
        assertEquals(Outcome.DISCARDED, flush())
        assertEquals(listOf(500), sent.map { it.size })
        assertEquals(0, rows.rows.size)
        grant()
        assertEquals(Outcome.NOTHING, flush())
    }

    /** Mutant: ask only for the flag, and the rest of the time before the pause goes up after it. */
    @Test
    fun `a pause and a grant during one part still end the upload`() {
        store(700)
        onPost = { if (it == 1) { pause(); grant() } }
        assertEquals(Outcome.DISCARDED, flush())
        assertEquals(1, sent.size)
        assertEquals(0, rows.rows.size)
    }

    /** Mutant: save the rest without looking, and a failure hides the pause. */
    @Test
    fun `a request that fails because of the pause keeps nothing`() {
        repeat(3) { now += 30_000L; add() }
        onPost = { pause(); throw IOException("428") }
        assertEquals(Outcome.DISCARDED, flush())
        assertEquals(0, rows.rows.size)
        grant()
        onPost = {}
        assertEquals(Outcome.NOTHING, flush())
    }

    /** Mutant: answer UPLOADED for it, and "Locate now" of the new pairing gets an "ok" for the old one's position; or note the upload for the new pairing. */
    @Test
    fun `a new pairing during the last part isn't a finished upload`() {
        add()
        onPost = { pairing = "pairing-2" }
        assertEquals(Outcome.DISCARDED, flush())
        assertFalse(uploads.isOnServer(now))
        assertNull(uploads.lastUploadMs())
    }

    /** Mutant: only [PositionUploads.flush] looks at the pause, and one that no flush saw leaves everything in place. */
    @Test
    fun `a short pause nobody looked at still empties the buffer and the store`() {
        store(2)
        now += 30_000L
        add()
        pause()
        grant()
        assertNull(uploads.bufferedSinceMs())
        assertEquals(Outcome.NOTHING, flush())
        assertEquals(0, rows.rows.size)
    }

    /** Mutant: don't look at the flag in `add`, or not at the time consent came back. */
    @Test
    fun `a position from the pause is refused, whenever it arrives`() {
        pause()
        now += 60_000L
        val taken = now
        assertFalse(add(taken).queued)
        now += 10_000L
        grant()
        now += 5_000L
        assertFalse(add(taken).queued)
        assertTrue(add(now).queued)
    }

    /** Mutant: compare the clock times, and a child who sets the clock back stops the positions. */
    @Test
    fun `a clock that was set back doesn't stop new positions`() {
        pause()
        grant()
        now += 600_000L
        for (back in listOf(300_000L, 3_600_000L)) {
            wallShift = -back
            now += 30_000L
            assertTrue(add().queued)
        }
    }

    /** Mutant: when the clearing fails, lose track of it, and the rows go up after the grant. */
    @Test
    fun `rows that could not be deleted during a pause are deleted before the next upload`() {
        store(2)
        pause()
        rows.failClear = true
        assertEquals(Outcome.DISCARDED, flush())
        assertEquals(2, rows.rows.size)
        grant()
        rows.failClear = false
        assertEquals(Outcome.NOTHING, flush())
        assertEquals(0, sent.size)
    }

    /** Mutant: save everything again, or nothing. */
    @Test
    fun `an ordinary failure in the second part keeps exactly the rest`() {
        store(650)
        repeat(50) { now += 30_000L; add() }
        onPost = { if (it == 2) throw IOException("offline") }
        assertEquals(Outcome.FAILED, flush())
        assertEquals(200, rows.rows.size)
        assertNull(uploads.bufferedSinceMs())
        onPost = {}
        assertEquals(Outcome.UPLOADED, flush())
        assertEquals(700, sent.flatten().map { it.timestamp }.toSet().size)
        assertEquals(700, sent.sumOf { it.size })
    }

    /** Ahmed's small point. Mutant: note it after the last part only. */
    @Test
    fun `the newest position counts as there even when an old part keeps failing`() {
        store(700)
        now += 30_000L
        add()
        onPost = { if (it == 2) throw IOException("offline") }
        assertEquals(Outcome.FAILED, flush())
        assertTrue(uploads.isOnServer(now))
        assertFalse(uploads.isOnServer(now + 1))
    }

    /** Mutant: never set it for a stored row, and "Locate now" stays open once the worker has sent the position. */
    @Test
    fun `a position that went up from the store counts as there`() {
        store(1)
        assertFalse(uploads.isOnServer(now))
        assertEquals(Outcome.UPLOADED, flush())
        assertTrue(uploads.isOnServer(now))
    }

    /** Mutant: treat it as nothing to do, or send without a pairing. */
    @Test
    fun `without a pairing nothing is sent and nothing is lost`() {
        val readable = pairing
        add()
        val uploadsWithoutKeys = PositionUploads(
            { CollectionPeriod(readable, epoch) }, { null }, { false }, { 0L }, rows, owner,
            { sent += it.pings }, { now }, ::wall, {},
        )
        uploadsWithoutKeys.add(uploadsWithoutKeys.periodForRequest(), FixPoint(now, 1.0, 2.0, 10f), LocationPingDto(1.0, 2.0, 10f, Instant.ofEpochMilli(wall()).toString()))
        assertEquals(Outcome.FAILED, runBlocking { uploadsWithoutKeys.flush() })
        assertEquals(now, uploadsWithoutKeys.bufferedSinceMs())
        assertEquals(0, sent.size)
    }

    /** #353. Mutant: stamp it on every ping, and a phone at rest never reaches the 10 minutes. */
    @Test
    fun `the batch age starts with the first position into an empty buffer`() {
        add()
        val first = now
        now += 300_000L
        add()
        assertEquals(first, uploads.bufferedSinceMs())
    }

    /**
     * The Redmi on 25 Dec 2026: a still phone, and Android answers every request with the position it already gave. The
     * loop of the service, one tick a minute, with the real rules. Mutants: take the same fix again in `add`, and the
     * server gets it every 5 minutes; ignore the failed requests in `retryAfterMs`, and the phone asks every 5
     * minutes all day; never ask, and the new position is not noticed.
     */
    @Test
    fun `the same old position again and again goes up once, and the phone keeps asking until a new one comes`() {
        val minute = 60_000L
        val started = now
        val old = started
        val freshAt = started + 131 * minute
        val askedAtMinute = mutableListOf<Long>()
        var lastAsk: Long? = null
        var failed = 0
        fun answer() = if (now >= freshAt) add() else add(old)

        assertTrue(answer().queued)
        for (tick in 1L..132L) {
            now = started + tick * minute
            // The regular updates, every 5 minutes; Android stops giving them once the new position is there.
            if (tick % 5 == 0L && now < freshAt) assertFalse(answer().queued)
            if (IdleCadence.shouldFlushPings(false, false, uploads.bufferedSinceMs(), rows.rows.isNotEmpty(), uploads.lastUploadMs(), now)) flush()
            if (LocationFreshnessPolicy.refreshDue(uploads.newestTakenMs(), started, lastAsk, failed, now)) {
                lastAsk = now
                askedAtMinute += tick
                failed = if (answer().queued) 0 else failed + 1
            }
            if (tick == 130L) assertEquals("the old position went up once", listOf(1), sent.map { it.size })
        }
        assertEquals(listOf(6L, 11L, 21L, 41L, 71L, 101L, 131L), askedAtMinute)
        assertEquals("the new one goes up at the next tick", listOf(1, 1), sent.map { it.size })
        assertTrue(uploads.isOnServer(freshAt))
    }

    /** Mutant: queue every fix again, and one cached fix is sent ten times. */
    @Test
    fun `the same or an older fix isn't queued again`() {
        assertTrue(add(now).queued)
        assertFalse(add(now).queued)
        assertFalse(add(now - 1).queued)
    }

    private fun flushIfDue(): Outcome? = runBlocking { uploads.flushIfDue() }

    /**
     * #2335, the night on the Redmi: the loop stands still, so nothing here calls [flush]. A position every 10 minutes, a
     * few seconds early or late. Mutant: drop the early minute, and one that comes 9:58 after the last upload waits
     * until the next, 20 minutes in all.
     */
    @Test
    fun `with the loop standing still every position that is due goes up when it arrives`() {
        add()
        assertEquals(Outcome.UPLOADED, flushIfDue())
        for (gap in listOf(598_000L, 602_000L, 595_000L, 1_002_000L)) {
            now += gap
            add()
            assertEquals(Outcome.UPLOADED, flushIfDue())
            assertTrue(uploads.isOnServer(now))
        }
        assertEquals(5, sent.size)
    }

    /** #2335, #353. Mutant: upload at every position, and a phone at rest sends twice as often. */
    @Test
    fun `at rest a position that comes after five minutes waits for the next`() {
        add()
        flushIfDue()
        now += 300_000L
        add()
        assertNull(flushIfDue())
        now += 300_000L
        add()
        assertEquals(Outcome.UPLOADED, flushIfDue())
        assertEquals(listOf(1, 2), sent.map { it.size })
    }

    /** #2335. Mutant: decide only for a position that was just queued. */
    @Test
    fun `a contact without a new position sends what waits, and nothing when nothing waits`() {
        add()
        flushIfDue()
        now += 300_000L
        add()
        assertNull(flushIfDue())
        now += 300_000L
        assertEquals(Outcome.UPLOADED, flushIfDue())
        now += 3_600_000L
        assertNull(flushIfDue())
        assertEquals(2, sent.size)
    }

    /**
     * #2335. The second cause comes while the first upload is under way, the third right after it. Mutants: wait for the
     * running upload without an end (this test then ends in its timeout) or send after it; forget when the last try was, and a failed
     * upload is tried again at once.
     */
    @Test(timeout = 10_000L)
    fun `two causes at once send once, also when the upload fails`() {
        for (fails in listOf(false, true)) {
            var posts = 0
            now += 600_000L
            add()
            onPost = {
                posts++
                assertNull(flushIfDue())
                if (fails) throw IOException("offline")
            }
            assertEquals(if (fails) Outcome.FAILED else Outcome.UPLOADED, flushIfDue())
            assertNull(flushIfDue())
            assertEquals(1, posts)
        }
        onPost = {}
        now += 60_000L
        assertEquals("the failed one goes with the next chance", Outcome.UPLOADED, flushIfDue())
    }

    /**
     * #2335, Ahmed's row. Mutants: give the upload no end, and it keeps every later one out (this test then ends in its
     * timeout); let the end pass for a success, or lose what waited.
     */
    @Test(timeout = 10_000L)
    fun `the phone goes back to sleep during the upload, and the positions go up next time, once`() {
        store(2)
        now += 60_000L
        add()
        asleep = true
        assertEquals(Outcome.FAILED, flushIfDue())
        assertEquals(0, sent.size)
        assertFalse(uploads.isOnServer(now))
        assertEquals(3, rows.rows.size)
        asleep = false
        now += 60_000L
        assertEquals(Outcome.UPLOADED, flushIfDue())
        now += 600_000L
        assertNull(flushIfDue())
        assertEquals(listOf(3), sent.map { it.size })
    }

    /** #1867. Mutant: ignore the caller's limit, and the caller's own end comes first and nothing is saved. */
    @Test(timeout = 10_000L)
    fun `a caller with less time gets its positions saved within it`() {
        add()
        asleep = true
        runBlocking { withTimeoutOrNull(80L) { PositionUploads.afterContact(uploads, limitMs = 20L) {} } }
        assertEquals(1, rows.rows.size)
    }

    /** #2335. Mutant: give up all parts together, and what arrived is sent twice. */
    @Test(timeout = 10_000L)
    fun `sleep in the second part keeps only what had not arrived`() {
        store(700)
        now += 60_000L
        onPost = { if (it == 2) asleep = true }
        assertEquals(Outcome.FAILED, flushIfDue())
        assertEquals(200, rows.rows.size)
        asleep = false
        onPost = {}
        now += 60_000L
        assertEquals(Outcome.UPLOADED, flushIfDue())
        assertEquals(listOf(500, 200), sent.map { it.size })
    }

    /**
     * #2335, "released in every case": sent, not due, failed, stood still, a disk error, cancelled, another one running.
     * Mutant: let go only after a good upload.
     */
    @Test(timeout = 10_000L)
    fun `the phone is let go however the upload ends`() {
        fun check(step: Int) { assertEquals(step, holds); assertEquals(step, released) }
        add()
        flushIfDue(); check(1)
        flushIfDue(); check(2)
        now += 600_000L; add(); onPost = { throw IOException("offline") }
        flushIfDue(); check(3)
        now += 600_000L; onPost = {}; asleep = true
        flushIfDue(); check(4)
        now += 600_000L; owner.name = "someone else"; rows.failClear = true
        assertThrows(IOException::class.java) { flushIfDue() }; check(5)
        rows.failClear = false; now += 600_000L; add()
        runBlocking {
            val running = launch { uploads.flushIfDue() }
            yield()
            assertEquals("awake while it runs", 5, released)
            running.cancel()
        }
        check(6)
        now += 600_000L
        onPost = { flushIfDue(); assertEquals(7, released) }
        flushIfDue(); check(8)
    }

    /** #2335. Mutant: let an error of the wake lock out. */
    @Test
    fun `a phone that can't be kept awake still sends`() {
        val plain = PositionUploads(
            { CollectionPeriod(pairing, epoch) }, { "$pairing/$epoch" }, { false }, { 0L }, rows, owner,
            { sent += it.pings }, { now }, ::wall, {}, keepAwake = { throw SecurityException("no") },
        )
        plain.add(plain.periodForRequest(), FixPoint(now, 1.0, 2.0, 10f), LocationPingDto(1.0, 2.0, 10f, Instant.ofEpochMilli(wall()).toString()))
        assertEquals(Outcome.UPLOADED, runBlocking { plain.flushIfDue() })
    }

    /** #2335. Mutant: leave out the gap, and a walk sends every 30 seconds instead of once a minute. */
    @Test
    fun `on the move the arriving positions still go up once a minute`() {
        repeat(20) { step ->
            now += 30_000L
            add(lat = 1.0 + step * 0.001)
            flushIfDue()
        }
        assertEquals(10, sent.size)
        assertEquals(19, sent.sumOf { it.size })
    }

    /** #2335, ADR-0008. Mutants: send what waited; hold it until after the pause. */
    @Test
    fun `during a pause a contact sends nothing and deletes what waits`() {
        store(2)
        now += 600_000L
        add()
        sent.clear()
        pause()
        assertEquals(Outcome.DISCARDED, flushIfDue())
        assertEquals(0, rows.rows.size)
        grant()
        now += 600_000L
        assertNull(flushIfDue())
        assertEquals(0, sent.size)
    }

    /** #2335. Mutants: let the failure out, and a good poll is repeated; note an upload that did not happen. */
    @Test
    fun `after a contact a failing store or upload stays quiet, and only an upload is noted`() {
        var noted = 0
        fun contact() = runBlocking { PositionUploads.afterContact(uploads) { noted++ } }
        add()
        onPost = { throw IOException("offline") }
        contact()
        assertEquals(0, noted)
        onPost = {}
        now += 60_000L
        owner.name = "someone else"
        rows.failClear = true
        contact()
        assertEquals(0, noted)
        rows.failClear = false
        now += 60_000L
        add()
        contact()
        assertEquals(1, noted)
    }

    private companion object {
        const val BOOT_WALL_MS = 1_800_000_000_000L
    }
}
