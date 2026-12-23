package com.familyshield.agent.escape

import android.app.Application
import android.content.Intent
import android.net.Uri
import android.os.Process
import android.provider.Settings
import android.widget.Button
import android.widget.EditText
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import androidx.test.uiautomator.By
import androidx.test.uiautomator.UiDevice
import androidx.test.uiautomator.Until
import com.familyshield.agent.R
import com.familyshield.agent.di.WorkerEntryPoint
import com.familyshield.agent.security.TamperGuardActivity
import com.familyshield.agent.security.TamperState
import com.familyshield.agent.setup.SetupCompletionStore
import dagger.hilt.android.EntryPointAccessors
import kotlinx.coroutines.runBlocking
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith

/**
 * #741 slice 3: on-emulator child-escape instrumentation tests for the Settings / App Info
 * tamper guard (catalogue rows AS01, AS05, AS06).
 *
 * Exercises the real production path: opening `Settings.ACTION_APPLICATION_DETAILS_SETTINGS` for
 * OSRA while paired with a parent PIN configured -> [com.familyshield.agent.services.AccessibilityMonitorService]
 * classifies [com.familyshield.agent.security.TamperScreen.APP_INFO] -> steps in with
 * [com.familyshield.agent.security.TamperGuardTaskActivity] ([TamperGuardActivity]).
 * Zero production code changes and zero Thread.sleep calls.
 */
@RunWith(AndroidJUnit4::class)
class TamperGuardEscapeInstrumentedTest {

    private val instrumentation = InstrumentationRegistry.getInstrumentation()
    private val targetContext = instrumentation.targetContext
    private val app: Application
        get() = targetContext.applicationContext as Application

    private lateinit var device: UiDevice
    private lateinit var server: LocalRulesServer
    private lateinit var entry: WorkerEntryPoint

    @Before
    fun setUp() {
        device = EscapeTestSupport.configureUiDevice(instrumentation)
        EscapeTestSupport.ensureAccessibilityMonitorBound(instrumentation, targetContext)
        EscapeTestSupport.clearLockAndDismiss(targetContext)
        EscapeTestSupport.seedParentCode(targetContext)

        server = LocalRulesServer()
        entry = EntryPointAccessors.fromApplication(app, WorkerEntryPoint::class.java)
        runBlocking {
            val saved = entry.agentSettings().savePairing(
                baseUrl = server.baseUrl,
                deviceJwt = "test-jwt-741-as01",
                deviceId = TEST_DEVICE_ID,
                childId = TEST_CHILD_ID,
            )
            assertTrue("Synthetic test pairing must persist in AgentSettings", saved)
        }
        SetupCompletionStore.markCompleted(app, TEST_DEVICE_ID)
        EscapeTestSupport.runShell(instrumentation, "am force-stop com.android.settings")
        device.pressHome()
        device.wait(Until.gone(By.pkg("com.android.settings")), 3_000L)
    }

    @After
    fun tearDown() {
        runCatching { EscapeTestSupport.clearParentCodeAndGrace(targetContext) }
        runCatching { runBlocking { entry.agentSettings().clearPairing() } }
        runCatching { server.close() }
        runCatching { EscapeTestSupport.runShell(instrumentation, "am force-stop com.android.settings") }
        device.pressHome()
        device.wait(Until.gone(By.pkg(targetContext.packageName)), 3_000L)
    }

    private fun isInGrace(): Boolean =
        TamperState.graceUntil(targetContext) > System.currentTimeMillis()

    private fun ownAppInfoIntent(): Intent =
        Intent(
            Settings.ACTION_APPLICATION_DETAILS_SETTINGS,
            Uri.fromParts("package", targetContext.packageName, null),
        ).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TASK)

    /**
     * #741 rows AS01 / AS05 / AS06: opening Android's App Info screen for OSRA (the Settings
     * entry point for Force stop / Clear storage / Uninstall) while paired with a parent PIN set
     * must immediately raise TamperGuardActivity, and hardware Back must send the child Home
     * rather than exposing App Info.
     *
     * Mutant that breaks this test: dropping APP_INFO_CLASSES from TamperScreenPolicy or skipping
     * guardProtectionScreens() in AccessibilityMonitorService.
     */
    @Test
    fun as01_as05_as06_openingOsraAppInfoInSettingsRaisesPinGate() {
        val pidBefore = Process.myPid()
        val ownPkg = targetContext.packageName
        val pinTitle = targetContext.getString(R.string.pin_gate_title)
        assertFalse("Grace must be inactive before opening App Info", isInGrace())

        val trace = EscapeTestSupport.CoverTrace(TamperGuardActivity::class.java)
        trace.observe(app) {
            EscapeTestSupport.awaitActivityResumed(
                app,
                TamperGuardActivity::class.java,
                timeoutMs = 12_000L,
            ) {
                trace.triggered()
                app.startActivity(ownAppInfoIntent())
            }

            val gateVisible = device.wait(Until.hasObject(By.pkg(ownPkg).text(pinTitle)), 5_000L)
            assertTrue(
                "TamperGuardActivity must cover OSRA App Info in Settings " +
                    "(AS01/AS05/AS06; currentPkg=${device.currentPackageName})",
                gateVisible,
            )
        }

        // Pressing Back must dismiss to Home without granting grace or leaving Settings exposed.
        EscapeTestSupport.awaitActivityDestroyed(app, TamperGuardActivity::class.java) {
            device.pressBack()
        }
        val gateGone = device.wait(Until.gone(By.pkg(ownPkg).text(pinTitle)), 5_000L)
        assertTrue("TamperGuardActivity must leave foreground on Back", gateGone)
        device.waitForIdle()
        assertFalse("Grace must remain false after Back dismissal", isInGrace())
        assertFalse(
            "Settings App Info must not remain in foreground after Back dismissal (AS01)",
            device.currentPackageName == "com.android.settings",
        )
        assertEquals("Agent PID must remain unchanged (E18)", pidBefore, Process.myPid())
    }

    /**
     * #741 row AS01 (positive control — valid parent PIN): entering the configured parent PIN on
     * the raised Settings App Info guard dismisses TamperGuardActivity and opens the tamper grace
     * window so the parent can manage the device.
     *
     * Mutant that breaks this test: rejecting the valid parent PIN on TamperGuardTaskActivity or
     * omitting TamperState.grantGrace() after verification.
     */
    @Test
    fun as01_validParentPinOnTamperGuardGrantsGraceWindow() {
        val ownPkg = targetContext.packageName
        val pinTitle = targetContext.getString(R.string.pin_gate_title)
        val continueText = targetContext.getString(R.string.pin_gate_continue)
        assertFalse("Grace must be inactive before verification", isInGrace())

        val guard = EscapeTestSupport.awaitActivityResumed(
            app,
            TamperGuardActivity::class.java,
            timeoutMs = 12_000L,
        ) {
            app.startActivity(ownAppInfoIntent())
        }
        assertTrue(
            "TamperGuardActivity must be visible before entering parent PIN",
            device.wait(Until.hasObject(By.pkg(ownPkg).text(pinTitle)), 5_000L),
        )

        EscapeTestSupport.awaitActivityDestroyed(app, TamperGuardActivity::class.java) {
            instrumentation.runOnMainSync {
                val input = EscapeTestSupport.findViews(guard.window.decorView, EditText::class.java).single()
                val continueBtn = EscapeTestSupport.findViews(guard.window.decorView, Button::class.java)
                    .first { it.text.toString() == continueText }
                input.setText(EscapeTestSupport.validTestCode())
                assertTrue("Continue must enable for valid parent PIN", continueBtn.isEnabled)
                continueBtn.performClick()
            }
        }
        assertTrue(
            "Valid parent PIN must grant tamper grace window (AS01)",
            isInGrace(),
        )
    }

    companion object {
        private const val TEST_DEVICE_ID = "test-device-741-as01"
        private const val TEST_CHILD_ID = "test-child-741-as01"
    }
}
