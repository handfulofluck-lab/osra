package com.familyshield.agent.escape

import android.app.Application
import android.app.NotificationManager
import android.os.Build
import android.os.SystemClock
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import androidx.test.uiautomator.UiDevice
import com.familyshield.agent.BuildConfig
import com.familyshield.agent.di.WorkerEntryPoint
import com.familyshield.agent.monitoring.MonitoringNotice
import com.familyshield.agent.monitoring.MonitoringNoticeWatch
import com.familyshield.agent.setup.GrantChecks
import com.familyshield.agent.setup.NotificationQuestion
import com.familyshield.agent.setup.OnboardingPolicy
import com.familyshield.agent.setup.SetupCompletionStore
import com.familyshield.agent.telemetry.TelemetryWorker
import androidx.work.OneTimeWorkRequestBuilder
import androidx.work.WorkManager
import com.familyshield.agent.vpn.VpnState
import dagger.hilt.android.EntryPointAccessors
import kotlinx.coroutines.runBlocking
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith

/**
 * Ahmed's cases on osra-security#219 that end the app's process: refused at setup, switched off for the whole app, the
 * phone restarted while off, and switched on again after that.
 *
 * **Not part of the normal run.** `scripts/notice-off-phases.sh` starts one test at a time, in this order, and changes
 * the permission or restarts the phone in between. The pairing and the record of the loss stay from one to the next.
 */
@RunWith(AndroidJUnit4::class)
class NoticeOffPhasesInstrumentedTest {

    private val instrumentation = InstrumentationRegistry.getInstrumentation()
    private val app: Application
        get() = instrumentation.targetContext.applicationContext as Application

    private lateinit var device: UiDevice
    private lateinit var server: LocalRulesServer
    private lateinit var entry: WorkerEntryPoint
    private lateinit var checks: ProtectionChecks

    @Before
    fun setUp() {
        device = EscapeTestSupport.configureUiDevice(instrumentation)
        server = LocalRulesServer(PORT)
        entry = EntryPointAccessors.fromApplication(app, WorkerEntryPoint::class.java)
        runBlocking {
            val settings = entry.agentSettings()
            if (!settings.isPairedSync()) {
                assertTrue(settings.savePairing(server.baseUrl, "test-jwt-219", DEVICE_ID, "test-child-219", "test-hmac"))
            }
        }
        checks = ProtectionChecks(app, device, server, entry)
        checks.loadRules(1, null)
        EscapeTestSupport.ensureAccessibilityMonitorBound(instrumentation, app, allowNotifications = false)
        EscapeTestSupport.clearLockAndDismiss(app)
        device.pressHome()
    }

    @After
    fun tearDown() {
        runCatching { EscapeTestSupport.clearLockAndDismiss(app) }
        runCatching { server.close() }
        device.pressHome()
    }

    /** Before: a fresh install with every setup step done except the notifications, which were never allowed. */
    @Test
    fun phase1_refusedAtSetup() {
        assertFalse("the permission was never given", MonitoringNotice.canShow(app))
        assertFalse(SetupCompletionStore.isCompletedForDevice(app, DEVICE_ID))
        MonitoringNoticeWatch.check(app, "test")
        parentSeesMissing()
        // The web filter counts as set up without starting a real VPN in the test.
        VpnState.setEnabled(app, true)
        VpnState.setEstablished(app, true)
        try {
            val grants = GrantChecks(app, entry.deviceAdminManager())
            val rows = OnboardingPolicy.rows(BuildConfig.CAPTURE_NOTIFICATIONS, Build.MANUFACTURER) { grants.isGranted(it) }
            assertEquals(
                "only this question is open",
                listOf(OnboardingPolicy.Grant.NOTIFICATIONS),
                OnboardingPolicy.missingRequired(NotificationQuestion.withAnswer(rows, open = true)),
            )
            checks.allWork("refused at setup", rulesVersion = 11)
        } finally {
            VpnState.setEstablished(app, false)
            VpnState.setEnabled(app, false)
        }
    }

    /** Before: the permission is given. Setup ends here, and the notice is up. */
    @Test
    fun phase2_setupIsFinishedWithTheNoticeUp() {
        SetupCompletionStore.markCompleted(app, DEVICE_ID)
        assertTrue(MonitoringNoticeWatch.check(app, "test"))
        checks.eventually("the notice is up") { notice() }
        assertNull(MonitoringNoticeWatch.offSinceMs(app))
        checks.allWork("the notice is up", rulesVersion = 16)
    }

    /** Before: the permission is taken away for the whole app, which ends its process. */
    @Test
    fun phase3_offForTheWholeApp() {
        assertFalse(MonitoringNotice.canShow(app))
        checks.eventually("the loss is noticed") { MonitoringNoticeWatch.offSinceMs(app) }
        // The first try may have gone to the server of the phase before; the retry waits half a minute or more.
        checks.eventually("the parent is told", 180_000L) { server.alertBodies.firstOrNull { it.contains("notifications_off") } }
        parentSeesMissing()
        checks.allWork("off for the whole app", rulesVersion = 21)
    }

    /** Before: the phone is restarted, still off. The notice, the record of the loss and what the parent is told. */
    @Test
    fun phase4_restartKeepsTheLoss() {
        assertFalse(MonitoringNotice.canShow(app))
        MonitoringNoticeWatch.check(app, "test")
        val since = checks.eventually("the loss is still known") { MonitoringNoticeWatch.offSinceMs(app) }
        val bootedAt = System.currentTimeMillis() - SystemClock.elapsedRealtime()
        assertTrue("the first time is kept over a restart ($since, started $bootedAt)", since < bootedAt)
        parentSeesMissing()
        assertTrue("one loss, one alert", server.alertBodies.none { it.contains("notifications_off") })
    }

    /** Right after [phase4_restartKeepsTheLoss], on the same boot. */
    @Test
    fun phase4b_allWorksAfterTheRestart() {
        checks.allWork("restarted while off", rulesVersion = 31)
    }

    /** Before: the permission is given again. */
    @Test
    fun phase5_onAgain() {
        assertTrue(MonitoringNoticeWatch.check(app, "test"))
        checks.eventually("the notice is back") { notice() }
        assertNull("the loss is closed", MonitoringNoticeWatch.offSinceMs(app))
        checks.allWork("on again", rulesVersion = 41)
    }

    private fun notice() = app.getSystemService(NotificationManager::class.java)
        .activeNotifications.firstOrNull { it.id == MonitoringNotice.NOTIFICATION_ID }

    private fun parentSeesMissing() {
        val work = OneTimeWorkRequestBuilder<TelemetryWorker>().build()
        WorkManager.getInstance(app).enqueue(work)
        try {
            checks.eventually("the report says the notice is missing", 60_000L) {
                server.telemetryBodies.firstOrNull { it.contains("\"notifications\":\"missing\"") }
            }
        } catch (e: AssertionError) {
            val state = WorkManager.getInstance(app).getWorkInfoById(work.id).get()?.state
            throw AssertionError("${e.message}; worker=$state; reports=${server.telemetryBodies.map { it.take(900) }}", e)
        }
    }

    private companion object {
        const val DEVICE_ID = "test-device-219"

        /** The same in every phase: a paired phone can't be paired again, so it keeps the address. */
        const val PORT = 18219
    }
}
