package com.familyshield.agent.escape

import android.app.Application
import android.content.Intent
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import androidx.test.uiautomator.By
import androidx.test.uiautomator.BySelector
import androidx.test.uiautomator.UiDevice
import androidx.test.uiautomator.UiObject2
import androidx.test.uiautomator.Until
import com.familyshield.agent.R
import com.familyshield.agent.commands.LockActivity
import com.familyshield.agent.di.WorkerEntryPoint
import com.familyshield.agent.enforcement.LockState
import com.familyshield.agent.recovery.ServiceRecovery
import com.familyshield.agent.setup.SetupCompletionStore
import com.familyshield.agent.sos.SosActivity
import dagger.hilt.android.EntryPointAccessors
import java.util.regex.Pattern
import kotlinx.coroutines.runBlocking
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith

/** Background recovery uses the same exceptions for Lock as the accessibility service. */
@RunWith(AndroidJUnit4::class)
class LockRecoveryInstrumentedTest {

    private val instrumentation = InstrumentationRegistry.getInstrumentation()
    private val app: Application
        get() = instrumentation.targetContext.applicationContext as Application

    private lateinit var device: UiDevice
    private lateinit var server: LocalRulesServer
    private lateinit var entry: WorkerEntryPoint

    @Before
    fun setUp() {
        device = EscapeTestSupport.configureUiDevice(instrumentation)
        EscapeTestSupport.ensureAccessibilityMonitorBound(instrumentation, app)
        EscapeTestSupport.clearLockAndDismiss(app)
        server = LocalRulesServer()
        entry = EntryPointAccessors.fromApplication(app, WorkerEntryPoint::class.java)
        runBlocking {
            assertTrue(entry.agentSettings().savePairing(server.baseUrl, "test-jwt-recovery", DEVICE_ID, CHILD_ID))
        }
        SetupCompletionStore.markCompleted(app, DEVICE_ID)
        server.rulesJsonBody = """{"id":"rules-recovery","rulesVersion":1,"childId":"$CHILD_ID",""" +
            """"screenTime":{"bedtimeStart":"00:00","bedtimeEnd":"00:00"},"appRules":[]}"""
        assertEquals(1, runBlocking { entry.ruleRepository().refresh() }?.rulesVersion)

        LockState.set(app, LockActivity.MODE_LOCKED)
        EscapeTestSupport.awaitActivityResumed(app, LockActivity::class.java) {
            app.startActivity(
                Intent(app, LockActivity::class.java)
                    .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                    .putExtra(LockActivity.EXTRA_MODE, LockActivity.MODE_LOCKED),
            )
        }
    }

    @After
    fun tearDown() {
        runCatching {
            app.startActivity(
                Intent(app, SosActivity::class.java)
                    .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                    .putExtra(SosActivity.EXTRA_DISMISS, true),
            )
        }
        runCatching { EscapeTestSupport.clearLockAndDismiss(app) }
        runCatching { runBlocking { entry.agentSettings().clearPairing() } }
        runCatching { server.close() }
        device.pressHome()
        device.wait(Until.gone(By.pkg(app.packageName)), 3_000L)
    }

    /** The countdown stays in front and the SOS arrives. Whether it arrived is in the message of a failure too. */
    @Test
    fun recoveryKeepsTheSosCountdownInFront() {
        EscapeTestSupport.awaitActivityResumed(app, SosActivity::class.java) { tap(R.string.c02_send_sos_row) }
        tap(R.string.sos_button)
        assertNotNull("the countdown runs", device.wait(Until.findObject(text(R.string.sos_stay_calm)), 4_000L))

        ServiceRecovery.run(app)

        val covered = lockComesBack()
        val sent = sosArrives()
        val state = "lock over SOS=$covered, SOS arrived=$sent, ${EscapeTestSupport.focusSummary(instrumentation)}"
        assertTrue(state, !covered && sent)
    }

    /** The emergency control of Lock opens the phone's dialer, and it stays in front. */
    @Test
    fun recoveryKeepsTheEmergencyDialerInFront() {
        tap(R.string.lock_emergency_call)
        assertTrue(
            "the dialer opens",
            device.wait(Until.gone(By.pkg(app.packageName)), EscapeTestSupport.DEFAULT_TIMEOUT_MS),
        )
        val dialer = device.currentPackageName

        ServiceRecovery.run(app)

        val covered = lockComesBack()
        val state = "lock over $dialer=$covered, ${EscapeTestSupport.focusSummary(instrumentation)}"
        assertTrue(state, !covered && device.currentPackageName == dialer)
    }

    private fun lockComesBack(): Boolean = device.wait(Until.hasObject(text(R.string.lock_locked_title)), 3_000L) == true

    private fun sosArrives(): Boolean {
        val end = System.currentTimeMillis() + EscapeTestSupport.DEFAULT_TIMEOUT_MS
        while (System.currentTimeMillis() < end) {
            if (server.alertBodies.any { it.contains("\"sos\"") }) return true
            device.waitForIdle(250)
        }
        return false
    }

    private fun tap(id: Int) {
        val found: UiObject2? = device.wait(Until.findObject(text(id)), EscapeTestSupport.DEFAULT_TIMEOUT_MS)
        assertNotNull("${app.getString(id)} is there", found)
        found!!.click()
    }

    private fun text(id: Int): BySelector = By.pkg(app.packageName)
        .text(Pattern.compile(Pattern.quote(app.getString(id)), Pattern.CASE_INSENSITIVE))

    private companion object {
        const val DEVICE_ID = "test-device-recovery"
        const val CHILD_ID = "test-child-recovery"
    }
}
