package com.familyshield.agent.escape

import android.app.Application
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import com.familyshield.agent.commands.CommandPoller
import com.familyshield.agent.data.ConsentState
import com.familyshield.agent.data.ProtectionEnd
import com.familyshield.agent.data.db.AgentStateEntity
import com.familyshield.agent.data.db.UsageEventEntity
import com.familyshield.agent.di.WorkerEntryPoint
import com.familyshield.agent.enforcement.LockState
import com.familyshield.agent.network.UnlinkPolicy
import com.familyshield.agent.network.dto.DeviceCommandDto
import com.familyshield.agent.security.TamperState
import com.familyshield.agent.services.LocationService
import com.familyshield.agent.setup.AppInfoSharing
import com.familyshield.agent.setup.SetupCompletionStore
import com.familyshield.agent.telemetry.UsageReporter
import dagger.hilt.android.EntryPointAccessors
import java.util.concurrent.TimeUnit
import kotlin.concurrent.thread
import kotlin.coroutines.Continuation
import kotlin.coroutines.intrinsics.suspendCoroutineUninterceptedOrReturn
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.async
import kotlinx.coroutines.delay
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeoutOrNull
import okhttp3.ResponseBody.Companion.toResponseBody
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import retrofit2.Response

/**
 * The phone asks, is paired again, and only then gets the answer. That answer belongs to the earlier pairing and must
 * change nothing: not the stored end, not the removal protection, not the rules, and none of its commands may run. Each
 * row then asks again with the current pairing, and the same answer takes effect.
 *
 * Mutant for every row but the last: leave out the comparison in `whilePairedAs`.
 */
@RunWith(AndroidJUnit4::class)
class LateAnswerInstrumentedTest {

    private val instrumentation = InstrumentationRegistry.getInstrumentation()
    private val targetContext = instrumentation.targetContext
    private val app: Application get() = targetContext.applicationContext as Application

    private lateinit var server: LocalRulesServer
    private lateinit var entry: WorkerEntryPoint
    private var version = 1
    private var adminUsed = false

    @Before
    fun setUp() {
        EscapeTestSupport.configureUiDevice(instrumentation)
        EscapeTestSupport.ensureAccessibilityMonitorBound(instrumentation, targetContext)
        EscapeTestSupport.clearLockAndDismiss(targetContext)
        server = LocalRulesServer()
        entry = EntryPointAccessors.fromApplication(app, WorkerEntryPoint::class.java)
        pair("test-device-late-1")
        readGoodRules()
    }

    @After
    fun tearDown() {
        runCatching { readGoodRules() }
        runCatching { EscapeTestSupport.clearLockAndDismiss(targetContext) }
        runCatching { if (adminUsed) removeAdmin() }
        runCatching { runBlocking { entry.ruleRepository().forgetRules() } }
        runCatching { runBlocking { entry.agentSettings().clearPairing() } }
        runCatching { server.close() }
    }

    private fun pair(deviceId: String) {
        // "Pair again" clears the old pairing first, as the app does; a phone that is still paired refuses a new one.
        runBlocking { entry.agentSettings().clearPairing() }
        assertTrue(runBlocking { entry.agentSettings().savePairing(server.baseUrl, "test-jwt-$deviceId", deviceId, CHILD_ID, "test-hmac") })
        SetupCompletionStore.markCompleted(app, deviceId)
    }

    private fun readGoodRules() {
        version += 1
        server.silent = false
        server.refusal = null
        server.rulesJsonBody = """{"id":"rules-late","rulesVersion":$version,"childId":"$CHILD_ID","appRules":[],""" +
            """"screenTime":{"dailyLimitMinutes":0,"weekendLimitMinutes":0,"bedtimeStart":"00:00","bedtimeEnd":"00:00"}}"""
        assertEquals(version, runBlocking { entry.ruleRepository().refresh() }?.rulesVersion)
    }

    private fun waitUntil(timeoutMs: Long, condition: () -> Boolean): Boolean = runBlocking {
        withTimeoutOrNull(timeoutMs) {
            while (!condition()) delay(100)
            true
        } ?: false
    }

    // --- removal protection -------------------------------------------------------------------------------------------

    private val adminOn: Boolean get() = entry.deviceAdminManager().isAdminActive()

    private fun allowAdmin() {
        adminUsed = true
        val component = entry.deviceAdminManager().adminComponent.flattenToString()
        val said = EscapeTestSupport.runShell(instrumentation, "dpm set-active-admin --user current $component")
        assertTrue("the removal protection must be on first: $said", waitUntil(10_000L) { adminOn })
    }

    /** Leaves no removal window open for the tests that follow. */
    private fun removeAdmin() {
        if (adminOn) entry.deviceAdminManager().removeAdmin()
        waitUntil(10_000L) { !adminOn && TamperState.wasAdminRemovedByParent(app) }
        TamperState.setAdminRemovedByParent(app, false)
        TamperState.markSanctionedRemoval(app, 0L)
    }

    // --- the three places that read an answer -------------------------------------------------------------------------

    private suspend fun readRules() {
        entry.ruleRepository().refresh()
    }

    private suspend fun pollInTheWorker() {
        runCatching { entry.commandPoller().pollOnce() } // it throws on a refusal, after the answer took effect
    }

    /** The running service's own poll. The service itself needs the location permission, which this suite must not grant. */
    private suspend fun pollInTheService() {
        val service = LocationService().also {
            it.settings = entry.agentSettings()
            it.commandPoller = entry.commandPoller()
            it.dispatcher = entry.commandDispatcher()
            it.consentState = entry.consentState()
        }
        val poll = LocationService::class.java.getDeclaredMethod("pollCommandsOnce", Continuation::class.java)
        poll.isAccessible = true
        suspendCoroutineUninterceptedOrReturn<Any?> { poll.invoke(service, it) }
    }

    /** [read] is on its way when the phone is paired again; its answer was decided before that and arrives after. */
    private fun answerArrivesLate(path: String, read: suspend () -> Unit) {
        val answer = server.holdNext(path)
        runBlocking {
            val reading = async(Dispatchers.IO) { read() }
            assertTrue("the phone must ask first", answer.asked.await(10, TimeUnit.SECONDS))
            // From here on nobody else gets an answer, so nothing but the late one can change the phone.
            server.silent = true
            pair("test-device-late-2")
            answer.release.countDown()
            reading.await()
        }
    }

    private fun aLateEndChangesNothingAndACurrentOneCounts(path: String, read: suspend () -> Unit) {
        allowAdmin()
        server.refusal = 428 to FINAL_END
        answerArrivesLate(path, read)
        val consent = entry.consentState()
        assertNull("the new pairing has not ended", consent.protectionEnd())
        assertFalse("and is not paused by the old answer", consent.isPaused())
        assertNull("and a restart agrees", entry.agentSettings().protectionEndSync())
        assertFalse("removal protection stays on", waitUntil(3_000L) { !adminOn })

        server.silent = false
        runBlocking { read() }
        assertEquals("the current answer counts", ProtectionEnd.Kind.FINAL, consent.protectionEnd())
        assertTrue("and removal protection goes", waitUntil(10_000L) { !adminOn })
    }

    @Test
    fun aLateEndToTheRulesRead() = aLateEndChangesNothingAndACurrentOneCounts("/v1/rules/") { readRules() }

    @Test
    fun aLateEndToTheWorkersPoll() = aLateEndChangesNothingAndACurrentOneCounts("/commands") { pollInTheWorker() }

    @Test
    fun aLateEndToTheServicesPoll() = aLateEndChangesNothingAndACurrentOneCounts("/commands") { pollInTheService() }

    @Test
    fun lateGoodRulesAreNotTheNewPairingsYes() {
        server.refusal = 428 to PLAIN_REFUSAL
        runBlocking { readRules() }
        assertTrue(entry.consentState().isPaused())
        val before = entry.ruleRepository().cachedRules()?.rulesVersion
        server.refusal = null
        server.rulesJsonBody = server.rulesJsonBody.replace(""""rulesVersion":$version""", """"rulesVersion":900""")
        answerArrivesLate("/v1/rules/") { readRules() }
        assertTrue("collection waits for the new pairing's own yes", entry.consentState().isPaused())
        assertEquals("and the old rules are not saved", before, entry.ruleRepository().cachedRules()?.rulesVersion)
        readGoodRules()
        assertFalse(entry.consentState().isPaused())
    }

    private fun aLateLockChangesNothingAndACurrentOneCounts(poll: suspend () -> Unit) {
        server.commandsJsonBody = """[{"id":"cmd-late-lock","type":"lock","payload":{},"ts":"2026-12-25T00:00:00.000Z"}]"""
        answerArrivesLate("/commands", poll)
        assertFalse("the old family's Lock does nothing", LockState.isActive(app))
        server.silent = false
        runBlocking { poll() }
        assertTrue("the current family's Lock does", LockState.isActive(app))
    }

    @Test
    fun aLateLockToTheWorkersPoll() = aLateLockChangesNothingAndACurrentOneCounts { pollInTheWorker() }

    @Test
    fun aLateLockToTheServicesPoll() = aLateLockChangesNothingAndACurrentOneCounts { pollInTheService() }

    /**
     * The old pairing's removal is confirmed, and the phone is paired again before it runs. The new pairing and its
     * removal protection stay, and only two answers of its own remove it.
     */
    @Test
    fun aNewPairingBetweenTheConfirmationAndTheRemovalStays() {
        allowAdmin()
        val settings = entry.agentSettings()
        val poller = entry.commandPoller()
        val policyField = CommandPoller::class.java.getDeclaredField("unlinkPolicy").apply { isAccessible = true }
        val before = policyField.get(poller)
        var pairing: Thread? = null
        val policy = UnlinkPolicy(confirmAfterMs = 0L, persist = { first ->
            // Runs while the confirming answer takes effect, so the new pairing is the next in line.
            if (first == null && pairing == null) {
                pairing = thread { pair("test-device-late-2") }
                Thread.sleep(1_000L)
            }
        })

        fun confirmedRemoval() = runBlocking {
            assertFalse("one answer is not enough", policy.onDeviceRevoked(System.currentTimeMillis()))
            val revoked = Response.error<List<DeviceCommandDto>>(
                401,
                """{"error":"device_revoked"}""".toResponseBody(),
            )
            poller.onPollAnswer(revoked, settings.pairingGenerationSync())
        }

        try {
            policyField.set(poller, policy)
            server.silent = true
            confirmedRemoval()
            checkNotNull(pairing).join(10_000L)
            assertEquals("the new pairing stays", "test-device-late-2", runBlocking { settings.deviceId() })
            assertFalse("no removal is left to finish", runBlocking { settings.unlinkPending() })
            assertFalse("removal protection stays on", waitUntil(3_000L) { !adminOn })

            confirmedRemoval()
            assertNull("its own two answers remove it", runBlocking { settings.deviceId() })
            assertTrue("and removal protection goes", waitUntil(10_000L) { !adminOn })
        } finally {
            policyField.set(poller, before)
            runBlocking { settings.setUnlinkPending(false) }
        }
    }

    /**
     * The end was stored and the app died before it stored anything else. After the parent's new yes, screen time from
     * the pause is not sent. Mutant: leave the counter out of `saveProtectionEnd`.
     */
    @Test
    fun screenTimeFromAPauseThatBeganWithACrashIsNeverSent() {
        val states = entry.database().agentStateDao()
        val settings = entry.agentSettings()
        val reporter = entry.usageReporter()
        val running = entry.consentState()
        val epoch = running.pauseEpoch()
        val consentField = UsageReporter::class.java.getDeclaredField("consent").apply { isAccessible = true }

        /** Twenty minutes in one app, then what the next upload says about that app. */
        fun uploadNames(): Boolean = runBlocking {
            val now = System.currentTimeMillis()
            settings.setPendingUsageBatchJson(null)
            states.set(AgentStateEntity(WATERMARK, now - 30 * 60_000L))
            entry.database().usageEventDao().insert(UsageEventEntity(packageId = USED_APP, timestamp = now - 25 * 60_000L))
            entry.database().usageEventDao().insert(UsageEventEntity(packageId = app.packageName, timestamp = now - 5 * 60_000L))
            server.telemetryBodies.clear()
            reporter.aggregateAndUpload()
            assertTrue("an upload was sent", server.telemetryBodies.isNotEmpty())
            server.telemetryBodies.any { USED_APP in it }
        }

        // #442: screen time is sent only after somebody agreed, and never from before that.
        AppInfoSharing.agree(app, minutesToday = 0, nowMs = System.currentTimeMillis() - 60 * 60_000L)
        try {
            runBlocking { states.set(AgentStateEntity(CONSENT_EPOCH, epoch)) }
            assertTrue("without a pause it is sent", uploadNames())

            runBlocking { settings.saveProtectionEnd("FINAL", epoch + 1) }
            val restarted = ConsentState(settings, app)
            assertTrue(restarted.isPaused())
            assertEquals("the new start knows this pause", epoch + 1, restarted.pauseEpoch())
            runBlocking { restarted.onRulesRead() }
            assertFalse(restarted.isPaused())
            consentField.set(reporter, restarted)
            assertFalse("nothing from the pause is sent", uploadNames())
        } finally {
            consentField.set(reporter, running)
            runBlocking { states.set(AgentStateEntity(CONSENT_EPOCH, epoch)) }
        }
    }

    private companion object {
        const val CHILD_ID = "test-child-late-answer"
        const val USED_APP = "com.example.used.during.the.pause"
        const val WATERMARK = "telemetry_watermark"
        const val CONSENT_EPOCH = "telemetry_consent_epoch"
        const val PLAIN_REFUSAL = """{"error":"parental_consent_required","childId":"$CHILD_ID"}"""
        const val FINAL_END =
            """{"error":"parental_consent_required","childId":"$CHILD_ID","protectionEnded":true,"endKind":"final"}"""
    }
}
