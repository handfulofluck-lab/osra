package com.familyshield.agent.data

import android.app.Application
import com.familyshield.agent.capabilities.CapabilityReporter
import com.familyshield.agent.data.db.AgentStateEntity
import com.familyshield.agent.data.db.CommsEventEntity
import com.familyshield.agent.data.db.PendingPingEntity
import com.familyshield.agent.data.db.PendingSearchEntity
import com.familyshield.agent.data.db.UsageEventEntity
import com.familyshield.agent.network.ApiService
import com.familyshield.agent.network.dto.LocationPingBatchDto
import com.familyshield.agent.network.dto.LocationPingDto
import com.familyshield.agent.network.dto.TelemetryDto
import com.familyshield.agent.services.OwnedPing
import com.familyshield.agent.services.WaitingPings
import com.familyshield.agent.setup.AppInfoSharing
import com.familyshield.agent.telemetry.UsageReporter
import java.io.IOException
import java.time.Instant
import java.time.ZoneOffset
import java.util.TimeZone
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.joinAll
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import okhttp3.ResponseBody.Companion.toResponseBody
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.mockito.Mockito
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.annotation.Config
import retrofit2.HttpException
import retrofit2.Response

/** What waits on the phone goes only to the pairing and the settings period it was collected in. */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34], application = Application::class)
class WaitingRowsKnowTheirPairingTest {
    private val context = RuntimeEnvironment.getApplication()
    private val phone = PairedPhone(context)
    private val now = System.currentTimeMillis()
    private val zone: TimeZone = TimeZone.getDefault()

    /** Seconds left over at midnight are dropped on purpose (#1729), so these tests run at noon, whatever the hour. */
    @Before
    fun atNoon() {
        val offsetSec = 12 * 60 * 60 - (now / 60_000 % 1_440).toInt() * 60
        TimeZone.setDefault(TimeZone.getTimeZone(ZoneOffset.ofTotalSeconds(offsetSec)))
    }

    @After
    fun backToTheRealZone() = TimeZone.setDefault(zone)

    // ---- the settings period ----

    @Test
    fun `the period is remembered over a restart and forgotten with the pairing`() = runBlocking {
        phone.pair("A")
        phone.settings.saveConsentPeriod("p1")
        phone.restart()
        assertEquals(RowOwner("child-A:A", "p1"), phone.settings.ownerForNewRowSync())
        phone.pair("B")
        assertEquals(RowOwner("child-B:B", null), phone.settings.ownerForNewRowSync())
        phone.restart()
        assertEquals(RowOwner("child-B:B", null), phone.settings.ownerForNewRowSync())
    }

    // Mutant: no look at the pairing the rules were asked for.
    @Test
    fun `rules asked for by the pairing before change nothing in the new one`() = runBlocking {
        phone.pair("A")
        val askedIn = phone.settings.rulesPairing()
        phone.pair("B")
        phone.settings.saveConsentPeriod("p1", askedIn)
        phone.settings.hearPlan("running", 9, askedIn)
        assertEquals(RowOwner("child-B:B", null, null), phone.settings.ownerForNewRowSync())
        phone.restart()
        assertEquals(RowOwner("child-B:B", null, null), phone.settings.ownerForNewRowSync())
        phone.settings.saveConsentPeriod("p2", phone.settings.rulesPairing())
        phone.settings.hearPlan("running", 3, phone.settings.rulesPairing())
        assertEquals(RowOwner("child-B:B", "p2", 3), phone.settings.ownerForNewRowSync())
    }

    // Mutants: saving, or clearing, a pairing without waiting for a write of the rules that has begun.
    @Test
    fun `a write of the rules that a new pairing or a removal overtakes leaves nothing behind`() = runBlocking {
        val writes = listOf<suspend () -> Unit>({ phone.settings.hearPlan("running", 9) }, { phone.settings.saveConsentPeriod("p1") })
        for (write in writes) for (removal in listOf(true, false)) {
            phone.pair("A")
            if (!removal) phone.settings.clearPairing()
            val begun = CompletableDeferred<Unit>()
            val goOn = CompletableDeferred<Unit>()
            phone.beforeWrite = { phone.beforeWrite = {}; begun.complete(Unit); goOn.await() }
            val writing = launch(Dispatchers.IO) { write() }
            begun.await()
            val overtaking = launch(Dispatchers.IO) { if (removal) phone.settings.clearPairing() else phone.pair("B") }
            delay(300)
            goOn.complete(Unit)
            joinAll(writing, overtaking)
            repeat(2) {
                assertEquals(null to null, phone.settings.consentPeriodSync() to phone.settings.planVersionSync())
                phone.restart()
            }
        }
    }

    @Test
    fun `a pause forgets the period at once and on disk`() = runBlocking {
        phone.pair("A")
        phone.settings.saveConsentPeriod("p1")
        val consent = ConsentState(phone.settings, context)
        consent.onCommand(ConsentPolicy.COMMAND_REVOKED)
        assertNull(phone.settings.consentPeriodSync())
        consent.onCommand(ConsentPolicy.COMMAND_GRANTED)
        assertNull("the command does not say which period began", phone.settings.ownerForNewRowSync()!!.consentPeriod)
        phone.settings.storeConsentPeriod()
        phone.restart()
        assertNull(phone.settings.consentPeriodSync())
    }

    @Test
    fun `a late write of the forgetting does not remove a newer period`() = runBlocking {
        phone.pair("A")
        phone.settings.forgetConsentPeriod()
        phone.settings.saveConsentPeriod("p2")
        phone.settings.storeConsentPeriod()
        phone.restart()
        assertEquals("p2", phone.settings.consentPeriodSync())
    }

    @Test
    fun `nothing is collected for nobody`() = runBlocking {
        assertNull(phone.settings.ownerForNewRowSync())
        phone.pair("A")
        phone.settings.setUnlinkPending(true)
        assertNull("the removal has begun", phone.settings.ownerForNewRowSync())
        phone.settings.clearPairing()
        assertNull(phone.settings.ownerForNewRowSync())
    }

    // ---- the plan number (ADR-0099) ----

    @Test
    fun `the plan number is remembered over a restart, is missing after paused was heard and goes with the pairing`() = runBlocking {
        phone.pair("A")
        assertNull("nothing heard yet", phone.settings.planVersionSync())
        phone.settings.hearPlan("running", 4)
        phone.restart()
        assertEquals(4, phone.settings.ownerForNewRowSync()!!.planVersion)
        phone.settings.hearPlan("paused", 5)
        assertNull(phone.settings.planVersionSync())
        phone.restart()
        assertNull("also after a restart", phone.settings.ownerForNewRowSync()!!.planVersion)
        phone.settings.hearPlan("running", 6)
        assertEquals(6, phone.settings.planVersionSync())
        phone.pair("B")
        assertNull("another family counts for itself", phone.settings.planVersionSync())
        phone.restart()
        assertNull(phone.settings.planVersionSync())
        phone.settings.hearPlan("running", 2)
        assertEquals("a lower number than in the family before", 2, phone.settings.planVersionSync())
    }

    @Test
    fun `places go out with the number they were taken with, not the one the phone knows by then, and never mixed`() = runBlocking {
        phone.pair("A")
        val before = ping(1)
        phone.settings.hearPlan("running", 4)
        offline = true
        waitingPings().send(listOf(before, ping(2), ping(3)))
        phone.settings.hearPlan("paused", 5)
        phone.settings.hearPlan("running", 6)
        waitingPings().send(listOf(ping(4)))
        phone.settings.hearPlan("paused", 7)
        phone.restart()
        offline = false
        assertEquals(WaitingPings.Outcome.SENT, waitingPings().send(emptyList()))
        assertEquals(listOf(6, 4, null), pingNumbers)
        assertEquals(listOf(1, 2, 1), pingPosts.map { it.pings.size })
    }

    // ---- location ----

    @Test
    fun `of more than 25,000 waiting places the oldest go`() = runBlocking {
        phone.pair("A")
        val owner = phone.settings.ownerForNewRowSync()!!
        val dao = phone.db.pendingPingDao()
        fun place(i: Int) = PendingPingEntity(lat = i.toDouble(), lng = 1.0, accuracyM = 5f, timestamp = now + i).ownedBy(owner, clock + i)
        dao.insertAll((0 until 25_000).map(::place))
        offline = true
        waitingPings().send(emptyList())
        assertEquals("exactly 25,000 stay", 25_000, dao.count())
        assertEquals(0.0, dao.newestForScope(owner.scope, 25_000).last().lat, 0.0)
        clock += 30_000
        waitingPings().send(listOf(ping(1), ping(2)))
        assertEquals(25_000, dao.count())
        assertEquals(2.0, dao.newestForScope(owner.scope, 25_000).last { it.lat >= 1.0 }.lat, 0.0)
    }

    private val pingPosts = mutableListOf<LocationPingBatchDto>()
    private val pingNumbers = mutableListOf<Int?>()
    private var offline = false

    private fun waitingPings() = WaitingPings(
        dao = phone.db.pendingPingDao(),
        pairing = phone.settings::resolveScanScopeDecision,
        ids = { phone.settings.childId() to phone.settings.deviceId() },
        post = { batch, number ->
            if (offline) throw IOException("offline")
            pingPosts += batch
            pingNumbers += number
            duringPost()
        },
        gate = gate,
    )

    private var clock = 1_000_000_000L
    private var paused = false
    private var ended = false
    private var duringPost: () -> Unit = {}
    private val gate = WaitingGate({ clock }, { paused }, { ended })

    private fun ping(minute: Int, lat: Double = minute.toDouble() / 100) =
        OwnedPing(
            LocationPingDto(lat, 1.0, 5f, Instant.ofEpochMilli(now + minute * 60_000L).toString()),
            phone.settings.ownerForNewRowSync()!!,
            clock,
        )

    @Test
    fun `places of the pairing before are deleted and never sent`() = runBlocking {
        phone.pair("A")
        offline = true
        assertEquals(WaitingPings.Outcome.KEPT, waitingPings().send(listOf(ping(1), ping(2))))
        val stillInMemory = ping(3)
        phone.pair("B")
        offline = false
        assertEquals(WaitingPings.Outcome.SENT, waitingPings().send(listOf(stillInMemory, ping(4))))
        assertEquals(listOf(0.04), pingPosts.flatMap { it.pings }.map { it.lat })
        assertEquals("child-B" to "B", pingPosts.single().childId to pingPosts.single().deviceId)
        assertEquals(0, phone.db.pendingPingDao().count())
    }

    @Test
    fun `a place from before this version belongs to nobody`() = runBlocking {
        phone.pair("A")
        phone.db.pendingPingDao().insertAll(listOf(PendingPingEntity(lat = 9.0, lng = 9.0, accuracyM = 1f, timestamp = now)))
        assertEquals(WaitingPings.Outcome.NOTHING, waitingPings().send(emptyList()))
        assertTrue(pingPosts.isEmpty())
        assertEquals(0, phone.db.pendingPingDao().count())
    }

    @Test
    fun `places wait when the IDs already name another pairing`() = runBlocking {
        phone.pair("A")
        val outcome = WaitingPings(
            phone.db.pendingPingDao(), phone.settings::resolveScanScopeDecision, { "child-B" to "B" }, { batch, _ -> pingPosts += batch }, gate,
        ).send(listOf(ping(1)))
        assertEquals(WaitingPings.Outcome.KEPT, outcome)
        assertTrue(pingPosts.isEmpty())
        assertEquals(1, phone.db.pendingPingDao().count())
    }

    @Test
    fun `places wait while the pairing cannot be read`() = runBlocking {
        phone.pair("A")
        val taken = ping(1)
        phone.locked = true
        phone.restart()
        assertEquals(WaitingPings.Outcome.KEPT, waitingPings().send(listOf(taken)))
        phone.locked = false
        phone.restart()
        assertEquals(WaitingPings.Outcome.SENT, waitingPings().send(emptyList()))
        assertEquals(1, pingPosts.single().pings.size)
    }

    @Test
    fun `a long time offline goes out newest first in requests the server takes`() = runBlocking {
        phone.pair("A")
        phone.settings.saveConsentPeriod("p1")
        offline = true
        waitingPings().send((1..1_100).map { ping(it) })
        offline = false
        waitingPings().send(listOf(ping(1_101)))
        assertEquals(listOf(500, 500, 101), pingPosts.map { it.pings.size })
        val times = pingPosts.flatMap { it.pings }.map { Instant.parse(it.timestamp) }
        assertEquals(times.sortedDescending(), times)
        assertEquals(setOf<String?>("p1"), pingPosts.flatMap { it.pings }.map { it.consentPeriod }.toSet())
    }

    @Test
    fun `a place waits seven days, also through a pause, and not a millisecond longer`() = runBlocking {
        phone.pair("A")
        paused = true
        assertEquals(WaitingPings.Outcome.PAUSED, waitingPings().send(listOf(ping(1))))
        clock += 1
        waitingPings().send(listOf(ping(2)))
        clock += WaitingData.MAX_AGE_MS - 1
        waitingPings().send(emptyList())
        assertEquals("the older one went during the pause", 1, phone.db.pendingPingDao().count())
        assertTrue(pingPosts.isEmpty())
        paused = false
        assertEquals(WaitingPings.Outcome.SENT, waitingPings().send(emptyList()))
        assertEquals(listOf(0.02), pingPosts.single().pings.map { it.lat })
    }

    @Test
    fun `a final end deletes the places and those still in memory`() = runBlocking {
        phone.pair("A")
        offline = true
        waitingPings().send(listOf(ping(1)))
        offline = false
        ended = true
        assertEquals(WaitingPings.Outcome.NOTHING, waitingPings().send(listOf(ping(2))))
        assertEquals(0, phone.db.pendingPingDao().count())
        assertTrue(pingPosts.isEmpty())
    }

    @Test
    fun `a pause is looked at before each request`() = runBlocking {
        phone.pair("A")
        duringPost = { paused = true }
        assertEquals(WaitingPings.Outcome.PAUSED, waitingPings().send((1..501).map { ping(it) }))
        assertEquals(listOf(500), pingPosts.map { it.pings.size })
        assertEquals(1, phone.db.pendingPingDao().count())
    }

    @Test
    fun `a place that gets too old during the request before it is not sent`() = runBlocking {
        phone.pair("A")
        paused = true
        waitingPings().send((1..501).map { ping(it) })
        paused = false
        clock += WaitingData.MAX_AGE_MS - 1
        duringPost = { clock += 1 }
        waitingPings().send(emptyList())
        assertEquals(listOf(500), pingPosts.map { it.pings.size })
        assertEquals(0, phone.db.pendingPingDao().count())
    }

    @Test
    fun `a place that gets too old while a refused request is divided is not sent`() = runBlocking {
        phone.pair("A")
        paused = true
        waitingPings().send(listOf(ping(1), ping(2)))
        paused = false
        clock += WaitingData.MAX_AGE_MS - 1
        duringPost = { clock += 1; throw HttpException(Response.error<Any>(400, "".toResponseBody())) }
        waitingPings().send(emptyList())
        assertEquals(1, pingPosts.size)
        assertEquals(0, phone.db.pendingPingDao().count())
    }

    @Test
    fun `a week of moving goes out in 41 requests, once each, also when one breaks off and the app starts again`() = runBlocking {
        phone.pair("A")
        val week = WaitingData.MAX_AGE_MS / 30_000
        offline = true
        waitingPings().send((0 until week.toInt()).map { ping(it) })
        offline = false
        duringPost = { if (pingPosts.size == 7) offline = true }
        assertEquals(WaitingPings.Outcome.KEPT, waitingPings().send(emptyList()))
        phone.restart()
        offline = false
        duringPost = {}
        assertEquals(WaitingPings.Outcome.SENT, waitingPings().send(emptyList()))
        assertEquals(41, pingPosts.size)
        val times = pingPosts.flatMap { it.pings }.map { it.timestamp }
        assertEquals(week.toInt(), times.size)
        assertEquals(times.distinct(), times)
    }

    @Test
    fun `a place that arrives during a request is not deleted with it`() = runBlocking {
        phone.pair("A")
        val late = ping(9)
        duringPost = {
            duringPost = {}
            runBlocking {
                phone.db.pendingPingDao().insertAll(
                    listOf(PendingPingEntity(lat = 9.0, lng = 1.0, accuracyM = 5f, timestamp = now).ownedBy(late.owner, clock)),
                )
            }
        }
        waitingPings().send(listOf(ping(1)))
        assertEquals(listOf(0.01, 9.0), pingPosts.flatMap { it.pings }.map { it.lat })
    }

    // ---- what ends the waiting at once ----

    private suspend fun oneOfEach(owner: RowOwner) {
        phone.db.pendingPingDao().insertAll(listOf(PendingPingEntity(lat = 1.0, lng = 1.0, accuracyM = 5f, timestamp = now).ownedBy(owner, clock)))
        phone.db.usageEventDao().insert(UsageEventEntity(packageId = "app", timestamp = now).ownedBy(owner, clock))
        phone.db.commsEventDao().insert(CommsEventEntity(type = "call", number = "1", direction = "incoming", timestamp = now).ownedBy(owner, clock))
        phone.db.pendingSearchDao().insert(PendingSearchEntity(engine = "google", query = "q", readAt = clock, scanScope = owner.scope, eventId = "e"))
    }

    private suspend fun waitingNow() =
        listOf(phone.db.pendingPingDao().count(), phone.db.usageEventDao().since(0).size, phone.db.commsEventDao().all().size, phone.db.pendingSearchDao().count())

    private suspend fun becomes(expected: Int) {
        withTimeout(5_000) { while (waitingNow().any { it != expected }) delay(5) }
    }

    @Test
    fun `everything that waits goes at a final end, at once and after a restart, and stays through a pause`() = runBlocking {
        phone.pair("A")
        oneOfEach(phone.settings.ownerForNewRowSync()!!)
        val consent = ConsentState(phone.settings, context)
        var alertsCancelled = 0
        val cleaner = WaitingRowsCleaner(phone.db, phone.settings, consent, this) { alertsCancelled++ }
        cleaner.start()
        consent.onReadRefused(428, null)
        consent.onReadRefused(428, """{"error":"parental_consent_required","protectionEnded":true,"endKind":"pause"}""")
        delay(50)
        assertEquals(listOf(1, 1, 1, 1), waitingNow())
        assertEquals(0, alertsCancelled)
        consent.onReadRefused(428, """{"error":"parental_consent_required","protectionEnded":true,"endKind":"final"}""")
        becomes(0)
        assertEquals(1, alertsCancelled)
        // The app died before it had deleted them.
        oneOfEach(phone.settings.ownerForNewRowSync() ?: RowOwner("child-A:A", null))
        WaitingRowsCleaner(phone.db, phone.settings, ConsentState(phone.settings, context), this) {}.start()
        becomes(0)
    }

    @Test
    fun `everything that waits goes when the phone is unpaired, and the next pairing keeps its own`() = runBlocking {
        phone.pair("A")
        val before = phone.settings.ownerForNewRowSync()!!
        oneOfEach(before)
        val cleaner = WaitingRowsCleaner(phone.db, phone.settings, ConsentState(phone.settings, context), this) {}
        cleaner.start()
        phone.settings.clearPairing()
        becomes(0)
        phone.pair("B")
        oneOfEach(before)
        oneOfEach(phone.settings.ownerForNewRowSync()!!)
        cleaner.deleteNow()
        assertEquals(listOf(1, 1, 1, 1), waitingNow())
    }

    // ---- screen time ----

    private val reports = mutableListOf<TelemetryDto>()

    private fun reporter(): UsageReporter {
        val api = Mockito.mock(ApiService::class.java, Mockito.withSettings().defaultAnswer { inv ->
            if (inv.method.name != "postTelemetry") return@defaultAnswer Mockito.RETURNS_DEFAULTS.answer(inv)
            if (offline) throw IOException("offline")
            reports += inv.getArgument<TelemetryDto>(1)
            Unit
        })
        return UsageReporter(
            context, phone.db, api, phone.settings, Mockito.mock(RuleRepository::class.java),
            Mockito.mock(ConsentState::class.java), Mockito.mock(CapabilityReporter::class.java),
        )
    }

    /** [pkg] is in front for three minutes, [agoMin] minutes ago. */
    private suspend fun use(pkg: String, agoMin: Int, owner: RowOwner? = phone.settings.ownerForNewRowSync()) {
        for ((p, at) in listOf(pkg to agoMin, "end" to agoMin - 3)) {
            val row = UsageEventEntity(packageId = p, timestamp = now - at * 60_000L)
            phone.db.usageEventDao().insert(if (owner == null) row else row.ownedBy(owner, now))
        }
    }

    private fun minutes(pkg: String) =
        reports.flatMap { it.usageWindows.orEmpty() }.flatMap { it.appUsage }.filter { it.packageId == pkg }.sumOf { it.minutes }

    /** Pairing times come from the clock, so the tests move them back to make room for usage after it. */
    private suspend fun pairedMinutesAgo(id: String, min: Int) {
        phone.pair(id)
        phone.movePairedAt(now - min * 60_000L)
        AppInfoSharing.agree(context, minutesToday = 0, nowMs = now - 24 * 60 * 60_000L)
    }

    @Test
    fun `screen time of the pairing before is never reported for the next one`() = runBlocking {
        pairedMinutesAgo("A", 60)
        use("old.first", 55)
        reporter().aggregateAndUpload()
        assertEquals(3, minutes("old.first"))
        offline = true
        use("old.waiting", 40)
        reporter().aggregateAndUpload()
        val lateRow = phone.settings.ownerForNewRowSync()
        pairedMinutesAgo("B", 30)
        use("old.late", 20, lateRow)
        use("new", 10)
        offline = false
        reports.clear()
        reporter().aggregateAndUpload()
        assertEquals("the new child's app counts", 3, minutes("new"))
        assertEquals(0, minutes("old.waiting") + minutes("old.late"))
    }

    @Test
    fun `the parts that the upload before left behind do not reach the next pairing`() = runBlocking {
        pairedMinutesAgo("A", 60)
        use("old", 40)
        reporter().aggregateAndUpload()
        pairedMinutesAgo("B", 30)
        // An upload for A that ended after B was saved.
        phone.settings.setUsageRemainderMs(mapOf("old" to 59_000L), java.time.LocalDate.now().toString())
        phone.db.agentStateDao().set(AgentStateEntity("telemetry_watermark", now - 35 * 60_000L))
        use("new", 10)
        reports.clear()
        reporter().aggregateAndUpload()
        assertEquals(3, minutes("new"))
        assertEquals(0, minutes("old"))
        assertTrue(phone.settings.usageRemainderMs()["old"] == null)
    }

    @Test
    fun `a window carries the period it was counted in`() = runBlocking {
        pairedMinutesAgo("A", 60)
        phone.settings.saveConsentPeriod("p1")
        use("app", 10)
        reporter().aggregateAndUpload()
        assertEquals(setOf<String?>("p1"), reports.flatMap { it.usageWindows.orEmpty() }.map { it.consentPeriod }.toSet())
    }

    @Test
    fun `after a withdrawal the phone never saw, only the new period counts`() = runBlocking {
        pairedMinutesAgo("A", 60)
        phone.settings.saveConsentPeriod("p1")
        reporter().aggregateAndUpload()
        reports.clear()
        phone.db.agentStateDao().set(AgentStateEntity("telemetry_watermark", now - 60 * 60_000L))
        use("before", 40)
        phone.settings.saveConsentPeriod("p2")
        use("after", 10)
        reporter().aggregateAndUpload()
        assertEquals(3, minutes("after"))
        assertEquals(0, minutes("before"))
        assertEquals(setOf<String?>("p2"), reports.flatMap { it.usageWindows.orEmpty() }.map { it.consentPeriod }.toSet())
    }

    @Test
    fun `a window of known and unknown periods names none`() = runBlocking {
        pairedMinutesAgo("A", 60)
        use("early", 40)
        phone.settings.saveConsentPeriod("p1")
        use("later", 10)
        reporter().aggregateAndUpload()
        assertEquals(6, minutes("early") + minutes("later"))
        assertEquals(setOf<String?>(null), reports.flatMap { it.usageWindows.orEmpty() }.map { it.consentPeriod }.toSet())
    }

    @Test
    fun `two pairings never share a mark`() {
        assertNotEquals(pairingMark("child-A:A"), pairingMark("child-B:B"))
        assertEquals(pairingMark("child-A:A"), pairingMark("child-A:A"))
    }
}
