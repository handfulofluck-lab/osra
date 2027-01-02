package com.familyshield.agent.telemetry

import android.app.Application
import com.familyshield.agent.capabilities.CapabilityReporter
import com.familyshield.agent.data.ConsentPolicy
import com.familyshield.agent.data.ConsentState
import com.familyshield.agent.data.PairedPhone
import com.familyshield.agent.data.RuleRepository
import com.familyshield.agent.data.WaitingData
import com.familyshield.agent.data.WaitingRowsCleaner
import com.familyshield.agent.data.db.AgentStateEntity
import com.familyshield.agent.data.db.UsageEventEntity
import com.familyshield.agent.data.ownedBy
import com.familyshield.agent.network.ApiService
import com.familyshield.agent.network.dto.TelemetryDto
import com.familyshield.agent.network.dto.UsageWindowDto
import com.familyshield.agent.setup.AppInfoSharing
import java.io.IOException
import java.time.Instant
import java.time.LocalDate
import java.time.ZoneOffset
import java.util.TimeZone
import kotlinx.coroutines.delay
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.mockito.Mockito
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.annotation.Config

/** ADR-0094 for app use: seven days, a pause keeps what was counted before it, an end deletes it. */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34], application = Application::class)
class WaitingUsageTest {
    private val context = RuntimeEnvironment.getApplication()
    private val phone = PairedPhone(context)
    private val now = System.currentTimeMillis()
    private val zone: TimeZone = TimeZone.getDefault()
    private val events get() = phone.db.usageEventDao()

    private var clock = 1_000_000_000L
    private var offline = false
    private var onPost: () -> Unit = {}
    private val reports = mutableListOf<TelemetryDto>()
    private val numbers = mutableListOf<Int?>()

    /** Seconds left over at midnight are dropped on purpose (#1729), so these tests run at noon, whatever the hour. */
    @Before
    fun atNoon() {
        val offsetSec = 12 * 60 * 60 - (now / 60_000 % 1_440).toInt() * 60
        TimeZone.setDefault(TimeZone.getTimeZone(ZoneOffset.ofTotalSeconds(offsetSec)))
        runBlocking {
            phone.pair("A")
            phone.movePairedAt(ago(60))
            AppInfoSharing.agree(context, minutesToday = 0, nowMs = now - 24 * 60 * 60_000L)
        }
    }

    @After
    fun backToTheRealZone() = TimeZone.setDefault(zone)

    private fun ago(min: Int) = now - min * 60_000L

    private fun reporter(consent: ConsentState = ConsentState(phone.settings, context)): UsageReporter {
        val api = Mockito.mock(ApiService::class.java, Mockito.withSettings().defaultAnswer { inv ->
            if (inv.method.name != "postTelemetry") return@defaultAnswer Mockito.RETURNS_DEFAULTS.answer(inv)
            if (offline) throw IOException("offline")
            reports += inv.getArgument<TelemetryDto>(1)
            numbers += inv.arguments[2] as Int?
            onPost()
            Unit
        })
        return UsageReporter(
            context, phone.db, api, phone.settings, Mockito.mock(RuleRepository::class.java),
            consent, Mockito.mock(CapabilityReporter::class.java),
        ).also { it.waitingClock = { clock } }
    }

    /** [pkg] is in front for three minutes, [agoMin] minutes ago. */
    private suspend fun use(pkg: String, agoMin: Int) {
        row(pkg, ago(agoMin))
        row("end", ago(agoMin - 3))
    }

    private suspend fun row(pkg: String, atMs: Long) =
        events.insert(UsageEventEntity(packageId = pkg, timestamp = atMs).ownedBy(phone.settings.ownerForNewRowSync()!!, clock))

    private fun windows(): List<UsageWindowDto> = reports.flatMap { it.usageWindows.orEmpty() }

    private fun minutes(pkg: String) = windows().flatMap { it.appUsage }.filter { it.packageId == pkg }.sumOf { it.minutes }

    private fun UsageWindowDto.touches(fromMs: Long, toMs: Long) =
        Instant.parse(startedAt).toEpochMilli() < toMs && Instant.parse(endedAt).toEpochMilli() > fromMs

    /** The phone was paused from [from] to [to] minutes ago, and the server said yes again. */
    private suspend fun pausedBetween(from: Int, to: Int, marks: List<String> = listOf(WaitingUsage.PAUSED, WaitingUsage.RESUMED)) {
        if (WaitingUsage.PAUSED in marks) row(WaitingUsage.PAUSED, ago(from))
        if (WaitingUsage.RESUMED in marks) row(WaitingUsage.RESUMED, ago(to))
        phone.settings.saveConsentState(false, phone.settings.consentPauseEpochSync() + 1, ago(to))
    }

    @Test
    fun `app use waits seven days and not a millisecond longer`() = runBlocking {
        use("old", 40)
        clock += 1
        use("young", 30)
        clock += WaitingData.MAX_AGE_MS - 1
        reporter().aggregateAndUpload()
        assertEquals(0, minutes("old"))
        assertEquals(3, minutes("young"))
    }

    @Test
    fun `an upload that failed is repeated for seven days, then it and its events are gone, and later use still counts`() = runBlocking {
        phone.settings.setUsageRemainderMs(mapOf("sealed" to 59_000L), null)
        val reporter = reporter()
        use("sealed", 40)
        val sealedAt = clock
        clock += 1_000
        use("sealed with it", 30)
        offline = true
        reporter.aggregateAndUpload()
        assertTrue(phone.settings.pendingUsageBatchJson()!!.contains("sealed"))
        clock = sealedAt + WaitingData.MAX_AGE_MS - 1
        reporter.aggregateAndUpload()
        assertTrue(phone.settings.pendingUsageBatchJson()!!.contains("sealed"))
        events.insert(UsageEventEntity(packageId = "later", timestamp = System.currentTimeMillis() + 1, scanScope = "child-A:A", readAt = clock))
        clock = sealedAt + WaitingData.MAX_AGE_MS
        reporter.aggregateAndUpload()
        assertEquals(false, phone.settings.pendingUsageBatchJson().orEmpty().contains("sealed"))
        assertEquals(listOf("later"), events.since(0).map { it.packageId }.filter { it != "end" })
        offline = false
        reporter.aggregateAndUpload()
        assertEquals(0, minutes("sealed"))
    }

    @Test
    fun `a sealed window that is young goes out as it was sealed`() = runBlocking {
        val reporter = reporter()
        use("app", 40)
        offline = true
        reporter.aggregateAndUpload()
        val sealed = SealedUsageBatchCodec.decode(phone.settings.pendingUsageBatchJson())!!.windows
        clock += WaitingData.MAX_AGE_MS - 1
        offline = false
        reporter.aggregateAndUpload()
        assertEquals(sealed, windows().take(sealed.size))
        assertEquals(3, minutes("app"))
    }

    @Test
    fun `a report names the lowest plan number of what it counts, also when it is sent again later`() = runBlocking {
        phone.settings.hearPlan("running", 4)
        use("first", 40)
        phone.settings.hearPlan("running", 6)
        use("second", 30)
        offline = true
        reporter().aggregateAndUpload()
        assertEquals(4, SealedUsageBatchCodec.decode(phone.settings.pendingUsageBatchJson())!!.planVersion)
        phone.settings.hearPlan("running", 8)
        offline = false
        reporter().aggregateAndUpload()
        assertEquals(3, minutes("first"))
        assertEquals(4, numbers.first())
    }

    @Test
    fun `a report with use that nobody knows the number of names none`() = runBlocking {
        use("first", 40)
        phone.settings.hearPlan("running", 6)
        use("second", 30)
        reporter().aggregateAndUpload()
        assertEquals(6, minutes("first") + minutes("second"))
        assertNull(numbers.first())
    }

    @Test
    fun `use from before a pause goes out after it, and no window reaches into the pause`() = runBlocking {
        phone.settings.saveConsentPeriod("p1")
        row("before", ago(43))
        pausedBetween(40, 20)
        row("after", ago(13))
        row("end", ago(10))
        reporter().aggregateAndUpload()
        assertEquals("the pause ends the interval", 3, minutes("before"))
        assertEquals(3, minutes("after"))
        assertTrue(windows().none { it.touches(ago(40), ago(20)) })
        assertEquals(listOf("p1", "p1"), windows().map { it.consentPeriod })
        assertTrue("the marks never leave the phone", reports.none { "osra." in it.toString() })
        assertTrue(events.since(0).none { it.packageId.startsWith("osra.") })
    }

    /** #1865: minutes that Android counted and that wait for the next window of the day. */
    private suspend fun hasDeferred(day: LocalDate = LocalDate.now()) {
        reporter().aggregateAndUpload() // the first one of a pairing forgets what was there before
        phone.db.agentStateDao().set(AgentStateEntity(UsageReporter.KEY_WATERMARK, ago(59)))
        phone.settings.setDeferredBackfill(day.toString(), mapOf("missed" to 5))
    }

    @Test
    fun `minutes that wait for a window of the day outlast a pause, and go up once`() = runBlocking {
        phone.settings.saveConsentPeriod("p1")
        hasDeferred()
        pausedBetween(40, 20)
        use("after", 13)
        reporter().aggregateAndUpload()
        phone.db.agentStateDao().set(AgentStateEntity(UsageReporter.KEY_WATERMARK, ago(6)))
        use("later", 5)
        reporter().aggregateAndUpload()
        assertEquals(5, minutes("missed"))
        assertEquals(6, minutes("after") + minutes("later"))
    }

    /** Mutant: keep them after a pause although the server names no period, so consent may have been given anew. */
    @Test
    fun `without a settings period, minutes that wait for a window end with a pause`() = runBlocking {
        hasDeferred()
        pausedBetween(40, 20)
        use("after", 13)
        reporter().aggregateAndUpload()
        assertEquals(listOf(3, 0), listOf("after", "missed").map { minutes(it) })
    }

    /** Mutant: compare no period. */
    @Test
    fun `minutes that wait for a window never go into a new settings period`() = runBlocking {
        phone.settings.saveConsentPeriod("p1")
        hasDeferred()
        phone.settings.saveConsentPeriod("p2")
        use("after", 13)
        reporter().aggregateAndUpload()
        assertEquals(listOf(3, 0), listOf("after", "missed").map { minutes(it) })
    }

    /** Mutant: leave them to the next report, and a long pause keeps them for longer than seven days. */
    @Test
    fun `minutes that wait for a window are gone the next day, also in a pause`() = runBlocking {
        for ((day, left) in listOf(LocalDate.now().minusDays(1) to null, LocalDate.now() to LocalDate.now().toString())) {
            phone.settings.saveConsentState(false, 0, 0)
            phone.settings.saveConsentPeriod("p1")
            hasDeferred(day)
            // What a pause does: the phone knows no settings period until the next rules.
            phone.settings.saveConsentState(true, 1, 0)
            phone.settings.forgetConsentPeriod()
            phone.settings.storeConsentPeriod()
            reporter().aggregateAndUpload()
            assertEquals(left, phone.settings.deferredBackfillDay())
        }
        phone.settings.saveConsentPeriod("p1")
        assertEquals(mapOf("missed" to 5), phone.settings.deferredBackfillState().second)
    }

    @Test
    fun `two pauses in a row leave three windows`() = runBlocking {
        use("one", 58)
        pausedBetween(50, 45)
        use("two", 40)
        pausedBetween(30, 25)
        use("three", 20)
        reporter().aggregateAndUpload()
        assertEquals(listOf(3, 3, 3), listOf("one", "two", "three").map { minutes(it) })
        assertTrue(windows().none { it.touches(ago(50), ago(45)) || it.touches(ago(30), ago(25)) })
    }

    @Test
    fun `without marks, because the app died, nothing after the last event before the pause counts`() = runBlocking {
        for (marks in listOf(emptyList(), listOf(WaitingUsage.RESUMED), listOf(WaitingUsage.PAUSED))) {
            events.clear()
            reports.clear()
            phone.db.agentStateDao().set(AgentStateEntity(UsageReporter.KEY_WATERMARK, ago(59)))
            row("before", ago(43))
            row("open", ago(40))
            pausedBetween(40, 20, marks)
            use("after", 13)
            reporter().aggregateAndUpload()
            assertEquals("$marks", listOf(3, 0, 3), listOf("before", "open", "after").map { minutes(it) })
        }
    }

    @Test
    fun `a new settings period after the pause leaves out what was before it`() = runBlocking {
        phone.settings.saveConsentPeriod("p1")
        use("before", 45)
        pausedBetween(40, 20)
        phone.settings.saveConsentPeriod("p2")
        use("after", 13)
        reporter().aggregateAndUpload()
        assertEquals(0, minutes("before"))
        assertEquals(3, minutes("after"))
        assertTrue(windows().none { it.touches(0, ago(20)) })
    }

    @Test
    fun `the phone marks a pause and its end, sends nothing in between, and the seven days run on`() = runBlocking {
        val consent = ConsentState(phone.settings, context)
        val reporter = reporter(consent)
        use("before", 40)
        consent.onCommand(ConsentPolicy.COMMAND_REVOKED)
        reporter.aggregateAndUpload()
        assertEquals(0, reports.size)
        assertEquals(listOf("before", "end", WaitingUsage.PAUSED), events.since(0).map { it.packageId })
        clock += WaitingData.MAX_AGE_MS
        reporter.aggregateAndUpload()
        assertEquals(emptyList<String>(), events.since(0).map { it.packageId })
        consent.onCommand(ConsentPolicy.COMMAND_GRANTED)
        reporter.aggregateAndUpload()
        assertEquals(1, reports.size)
        assertEquals(emptyList<UsageWindowDto>(), windows())
        assertTrue(events.since(0).none { it.packageId.startsWith("osra.") })
    }

    @Test
    fun `the age is looked at again before the next request`() = runBlocking {
        use("before", 45)
        pausedBetween(40, 20)
        use("after", 13)
        val consent = ConsentState(phone.settings, context)
        onPost = { clock += WaitingData.MAX_AGE_MS }
        reporter(consent).aggregateAndUpload()
        assertEquals(1, windows().size)
        assertEquals(0, minutes("after"))
    }

    @Test
    fun `a pause during a request stops the one after it`() = runBlocking {
        use("before", 45)
        pausedBetween(40, 20)
        use("after", 13)
        val consent = ConsentState(phone.settings, context)
        onPost = { consent.onCommand(ConsentPolicy.COMMAND_REVOKED) }
        reporter(consent).aggregateAndUpload()
        assertEquals(1, reports.size)
        assertEquals(3, minutes("before"))
        assertTrue("it waits", events.since(0).any { it.packageId == "after" })
    }

    @Test
    fun `parts of a minute wait no longer than the rest`() = runBlocking {
        val reporter = reporter()
        row("app", ago(40))
        row("end", ago(40) + 59_000L)
        row(context.packageName, ago(39))
        reporter.aggregateAndUpload()
        assertEquals(59_000L, phone.settings.usageRemainderMs()["app"])
        offline = true
        clock += WaitingData.MAX_AGE_MS - 1
        reporter.aggregateAndUpload()
        assertEquals(59_000L, phone.settings.usageRemainderMs()["app"])
        clock += 1
        reporter.aggregateAndUpload()
        assertNull(phone.settings.usageRemainderMs()["app"])
    }

    @Test
    fun `a window that holds older parts of a minute gets as old as they are`() = runBlocking {
        phone.settings.setUsageRemainderMs(mapOf("app" to 59_000L), null)
        phone.db.agentStateDao().set(AgentStateEntity("telemetry_pairing", com.familyshield.agent.data.pairingMark("child-A:A")))
        phone.db.agentStateDao().set(AgentStateEntity("telemetry_remainder_read_at", clock - 1_000))
        phone.db.agentStateDao().set(AgentStateEntity(UsageReporter.KEY_WATERMARK, ago(50)))
        use("app", 40)
        offline = true
        reporter().aggregateAndUpload()
        assertTrue(phone.settings.pendingUsageBatchJson()!!.contains("app"))
        clock += WaitingData.MAX_AGE_MS - 1_000
        reporter().aggregateAndUpload()
        assertNull(phone.settings.pendingUsageBatchJson())
    }

    @Test
    fun `openings of the phone wait no longer than the rest`() = runBlocking {
        val reporter = reporter()
        reporter.aggregateAndUpload()
        reporter.recordForeground("one", ago(40))
        clock += 1
        reporter.recordForeground("two", ago(39))
        clock += WaitingData.MAX_AGE_MS - 1
        reporter.aggregateAndUpload()
        assertEquals(1, reports.sumOf { it.unlockCount })
    }

    @Test
    fun `a final end deletes the sealed batch and the parts of a minute too`() = runBlocking {
        val consent = ConsentState(phone.settings, context)
        WaitingRowsCleaner(phone.db, phone.settings, consent, this) {}.start()
        use("app", 40)
        offline = true
        reporter(consent).aggregateAndUpload()
        phone.settings.setUsageRemainderMs(mapOf("app" to 5L), "2026-12-26")
        consent.onReadRefused(428, """{"error":"parental_consent_required","protectionEnded":true,"endKind":"final"}""")
        withTimeout(5_000) {
            while (phone.settings.pendingUsageBatchJson() != null || events.since(0).any { it.packageId == "app" }) delay(5)
        }
        assertEquals(emptyMap<String, Long>(), phone.settings.usageRemainderMs())
        // An upload that was under way put something back.
        row("late", ago(1))
        phone.settings.setPendingUsageBatchJson("{}")
        offline = false
        reporter(consent).aggregateAndUpload()
        assertEquals(0, events.since(0).size)
        assertNull(phone.settings.pendingUsageBatchJson())
        assertEquals(0, reports.size)
    }
}
