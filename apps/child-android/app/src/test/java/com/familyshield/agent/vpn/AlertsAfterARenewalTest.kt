package com.familyshield.agent.vpn

import android.app.Application
import android.content.pm.PackageInfo
import com.familyshield.agent.data.ConsentPolicy
import com.familyshield.agent.data.ConsentState
import com.familyshield.agent.data.PairedPhone
import com.familyshield.agent.data.RowOwner
import com.familyshield.agent.data.WaitingData
import com.familyshield.agent.data.WaitingGate
import com.familyshield.agent.network.ApiService
import com.familyshield.agent.network.dto.AlertDto
import com.familyshield.agent.receivers.InstallAlertDelivery
import com.familyshield.agent.receivers.InstallCatchUp
import com.familyshield.agent.setup.AppInfoSharing
import com.familyshield.agent.telemetry.CapturedAt
import java.io.IOException
import kotlinx.coroutines.awaitCancellation
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import okhttp3.ResponseBody.Companion.toResponseBody
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.mockito.Mockito
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.Shadows
import org.robolectric.annotation.Config
import retrofit2.HttpException
import retrofit2.Response

/**
 * A visit to a help service and a new app wait while the phone is offline, name the settings period they happened in and
 * say how long ago that was, so the server can take them right after a renewal the phone has not heard of.
 */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34], application = Application::class)
class AlertsAfterARenewalTest {
    private val context = RuntimeEnvironment.getApplication()
    private val phone = PairedPhone(context)
    private val sent = mutableListOf<AlertDto>()
    private val numbers = mutableListOf<Int?>()
    private var clock = CapturedAt(1_000_000, bootCount = 7)
    private var answer: suspend () -> Unit = {}

    private val api = object : ApiService by Mockito.mock(ApiService::class.java) {
        override suspend fun postInternalAlert(alert: AlertDto, planVersion: Int?) {
            sent += alert
            numbers += planVersion
            answer()
        }
    }

    private fun refuse(code: Int): suspend () -> Unit = { throw HttpException(Response.error<Any>(code, "".toResponseBody())) }
    private fun later(ms: Long) { clock = clock.copy(elapsedMs = clock.elapsedMs + ms) }

    // ---- the clock ----

    @Test
    fun `only the same start of the phone can say how long ago something was`() {
        val at = CapturedAt(5_000, bootCount = 7)
        assertEquals(0L, at.agoMs(at))
        assertEquals(1_000L, at.agoMs(CapturedAt(6_000, 7)))
        assertNull("restarted, and the new clock is ahead again", at.agoMs(CapturedAt(6_000, 8)))
        assertNull(at.agoMs(CapturedAt(4_000, 7)))
        assertNull("no counter on this phone", CapturedAt(5_000, null).agoMs(CapturedAt(6_000, null)))
        assertNull(at.agoMs(CapturedAt(6_000, null)))
    }

    // ---- help services ----

    private val raised = mutableListOf<HelplineVisit>()
    private fun consent() = ConsentState(phone.settings, context)
    private fun reporter(consent: ConsentState = consent()) = HelplineAlertReporter(phone.settings, consent, { clock }, { waited }, { raised += it })
    private var waited = 5_000_000L
    private suspend fun deliver(visit: HelplineVisit, consent: ConsentState = consent()) =
        HelplineAlertDelivery(api, phone.settings, { clock }, gate(consent)).deliver(visit)
    private fun gate(consent: ConsentState) = WaitingGate({ waited }, consent::isPaused, consent::removalReleased)

    @Test
    fun `a visit is raised once a day and period, and survives a restart of the app as it was`() = runBlocking {
        phone.pair("A")
        phone.settings.saveConsentPeriod("p1")
        val reporter = reporter()
        repeat(2) { reporter.report(" Service-1 ", "2026-12-26") }
        phone.settings.saveConsentPeriod("p2")
        reporter.report("service-1", "2026-12-26")
        assertEquals(listOf(RowOwner("child-A:A", "p1"), RowOwner("child-A:A", "p2")), raised.map { it.owner })
        for (visit in raised + raised[0].copy(at = CapturedAt(1, null), owner = RowOwner("s", null, planVersion = 4))) {
            assertEquals(visit, HelplineAlertWorker.read(HelplineAlertWorker.write(visit)))
        }
    }

    @Test
    fun `a visit waits until it arrives, with its own period and a new age at every try`() = runBlocking {
        phone.pair("A")
        phone.settings.saveConsentPeriod("p1")
        reporter().report("service-1", "2026-12-26")
        phone.settings.saveConsentPeriod("p2")
        for (fault in listOf<suspend () -> Unit>({ throw IOException() }, refuse(503), refuse(401), refuse(428), refuse(429))) {
            answer = fault
            later(60_000)
            assertEquals(HelplineAlertDelivery.Outcome.LATER, deliver(raised[0]))
        }
        answer = {}
        later(60_000)
        assertEquals(HelplineAlertDelivery.Outcome.SETTLED, deliver(raised[0]))
        assertEquals(List(6) { "p1" }, sent.map { it.consentPeriod })
        assertEquals((1..6).map { it * 60_000L }, sent.map { it.capturedAgoMs })
        assertEquals(1, sent.map { it.dedupeKey }.toSet().size)
        clock = CapturedAt(clock.elapsedMs + 60_000, bootCount = 8)
        deliver(raised[0])
        assertNull("after a restart nobody knows", sent.last().capturedAgoMs)
    }

    @Test
    fun `a visit keeps the plan number it was made with, and without one it names none`() = runBlocking {
        phone.pair("A")
        reporter().report("service-1", "2026-12-26")
        phone.settings.hearPlan("running", 4)
        reporter().report("service-2", "2026-12-26")
        phone.settings.hearPlan("paused", 5)
        phone.settings.hearPlan("running", 6)
        for (visit in raised) deliver(HelplineAlertWorker.read(HelplineAlertWorker.write(visit))!!)
        assertEquals(listOf(null, 4), numbers)
    }

    @Test
    fun `a try ends before its age is out of date`() = runBlocking {
        phone.pair("A")
        reporter().report("service-1", "2026-12-26")
        answer = { awaitCancellation() }
        val delivery = HelplineAlertDelivery(api, phone.settings, { clock }, gate(consent()), timeoutMs = 50)
        assertEquals(HelplineAlertDelivery.Outcome.LATER, withTimeout(5_000) { delivery.deliver(raised[0]) })
        assertTrue("the server allows two minutes", CapturedAt.SEND_TIMEOUT_MS <= 60_000)
    }

    @Test
    fun `a visit ends with the server's refusal, a final end, a new pairing or after its time`() = runBlocking {
        phone.pair("A")
        reporter().report("service-1", "2026-12-26")
        val visit = raised[0]
        for (code in listOf(400, 403, 404)) {
            answer = refuse(code)
            assertEquals("$code", HelplineAlertDelivery.Outcome.SETTLED, deliver(visit))
        }
        sent.clear()
        answer = {}
        waited += WaitingData.MAX_AGE_MS
        assertEquals(HelplineAlertDelivery.Outcome.SETTLED, deliver(visit))
        waited = visit.readAt
        phone.pair("B")
        assertEquals(HelplineAlertDelivery.Outcome.SETTLED, deliver(visit))
        reporter().report("service-1", "2026-12-26")
        val ended = consent().apply { onReadRefused(428, """{"error":"parental_consent_required","protectionEnded":true,"endKind":"final"}""") }
        assertTrue(ended.removalReleased())
        assertEquals(HelplineAlertDelivery.Outcome.SETTLED, deliver(raised[1], ended))
        assertEquals(emptyList<AlertDto>(), sent)
    }

    @Test
    fun `a visit waits through a pause and goes out when protection is back, up to seven days`() = runBlocking {
        phone.pair("A")
        reporter().report("service-1", "2026-12-26")
        val consent = consent().apply { onCommand(ConsentPolicy.COMMAND_REVOKED) }
        waited += WaitingData.MAX_AGE_MS - 1
        assertEquals(HelplineAlertDelivery.Outcome.LATER, deliver(raised[0], consent))
        assertEquals(emptyList<AlertDto>(), sent)
        consent.onCommand(ConsentPolicy.COMMAND_GRANTED)
        assertEquals(HelplineAlertDelivery.Outcome.SETTLED, deliver(raised[0], consent))
        assertEquals(1, sent.size)
    }

    // ---- new apps ----

    private fun install(id: String, at: Long) = Shadows.shadowOf(context.packageManager).installPackage(
        PackageInfo().apply { packageName = id; firstInstallTime = at; lastUpdateTime = at },
    )

    private suspend fun scan(vararg found: String) = InstallCatchUp(
        context, api, phone.settings, bootCount = { 7 }, sdkInt = 34,
        feed = { InstallCatchUp.FeedSnapshot.Changed(it + 1L, found.toList()) },
        clock = { clock },
    ).scan()

    private suspend fun heard(id: String) =
        InstallAlertDelivery(context, api, phone.settings, clock = { clock }).deliverFromBroadcast(id, replacing = false)

    private suspend fun pairWithApps(id: String, period: String) {
        phone.pair(id)
        AppInfoSharing.agree(context, minutesToday = 0)
        phone.settings.saveConsentPeriod(period)
    }

    @Test
    fun `a new app keeps the period and the moment it was heard of`() = runBlocking {
        pairWithApps("C", "p1")
        scan()
        install("test.heard", System.currentTimeMillis())
        answer = { throw IOException() }
        assertEquals(InstallAlertDelivery.Outcome.RETRYABLE, heard("test.heard"))
        phone.settings.saveConsentPeriod("p2")
        later(90_000)
        answer = {}
        scan("test.heard")
        assertEquals(listOf("p1", "p1"), sent.map { it.consentPeriod })
        assertEquals("measured again for the second try", listOf(0L, 90_000L), sent.map { it.capturedAgoMs })
    }

    @Test
    fun `an app the scan finds later names the last period a scan knew, and a refusal holds up nobody`() = runBlocking {
        pairWithApps("D", "p1")
        scan()
        val consent = consent()
        consent.onCommand(ConsentPolicy.COMMAND_REVOKED)
        phone.settings.storeConsentPeriod()
        scan()
        install("test.pause", System.currentTimeMillis())
        consent.onCommand(ConsentPolicy.COMMAND_GRANTED)
        phone.settings.saveConsentPeriod("p2")
        answer = refuse(403)
        scan("test.pause")
        assertEquals(listOf("p1" to null), sent.map { it.consentPeriod to it.capturedAgoMs })
        answer = {}
        install("test.after", System.currentTimeMillis() + 1)
        scan("test.after")
        assertEquals("p2", sent.last().consentPeriod)
    }

    @Test
    fun `an app from before a new pairing is not reported to it`() = runBlocking {
        pairWithApps("E", "p1")
        scan()
        install("test.between", System.currentTimeMillis())
        pairWithApps("F", "p2")
        scan("test.between")
        assertEquals(emptyList<AlertDto>(), sent)
    }
}
