package com.familyshield.agent.escape

import android.app.Application
import android.content.Intent
import android.os.Process
import android.widget.Button
import android.widget.EditText
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import androidx.test.uiautomator.By
import androidx.test.uiautomator.UiDevice
import androidx.test.uiautomator.UiScrollable
import androidx.test.uiautomator.UiSelector
import androidx.test.uiautomator.Until
import com.familyshield.agent.R
import com.familyshield.agent.di.WorkerEntryPoint
import com.familyshield.agent.security.TamperGuardActivity
import com.familyshield.agent.setup.PairingActivity
import com.familyshield.agent.setup.SetupCompletionStore
import dagger.hilt.android.EntryPointAccessors
import kotlinx.coroutines.runBlocking
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith

/**
 * #741 slice 4: on-emulator child-escape instrumentation test for paired Child Home / onboarding /
 * Re-pair PIN gating (catalogue row AY01).
 *
 * Verifies that opening OSRA while paired lands on Child Home (never the unpaired pairing form),
 * tapping Parent Settings opens TamperGuardActivity (REASON_PARENT_SETTINGS), cancelling leaves
 * pairing intact and status hidden, and after unlocking status with the parent PIN, tapping Re-pair
 * again demands TamperGuardActivity (REASON_REPAIR) where cancelling leaves pairing intact.
 *
 * Zero production code changes and zero Thread.sleep calls.
 */
@RunWith(AndroidJUnit4::class)
class PairingTamperEscapeInstrumentedTest {

    private val instrumentation = InstrumentationRegistry.getInstrumentation()
    private val targetContext = instrumentation.targetContext
    private val app: Application
        get() = targetContext.applicationContext as Application

    private lateinit var device: UiDevice
    private lateinit var server: LocalRulesServer
    private lateinit var entry: WorkerEntryPoint
    private var lastPairingActivity: PairingActivity? = null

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
                deviceJwt = "test-jwt-741-ay01",
                deviceId = TEST_DEVICE_ID,
                childId = TEST_CHILD_ID,
                hmacSecret = "test-hmac",
            )
            assertTrue("Synthetic test pairing must persist in AgentSettings", saved)
        }
        SetupCompletionStore.markCompleted(app, TEST_DEVICE_ID)
        device.pressHome()
        device.waitForIdle()
    }

    @After
    fun tearDown() {
        runCatching {
            val activity = lastPairingActivity
            if (activity != null) {
                instrumentation.runOnMainSync {
                    if (!activity.isFinishing && !activity.isDestroyed) activity.finish()
                }
            }
        }
        lastPairingActivity = null
        runCatching { EscapeTestSupport.clearParentCodeAndGrace(targetContext) }
        runCatching { runBlocking { entry.agentSettings().clearPairing() } }
        runCatching { server.close() }
        device.pressHome()
        device.wait(Until.gone(By.pkg(targetContext.packageName)), 5_000L)
        device.waitForIdle()
    }

    private fun scrollAndFindText(text: String) {
        val direct = device.wait(Until.findObject(By.text(text)), 3_000L)
        if (direct != null) return
        runCatching {
            UiScrollable(UiSelector().scrollable(true))
                .scrollIntoView(UiSelector().text(text))
        }
    }

    /**
     * #741 row AY01 (pairing / onboarding tamper): on a paired device, opening PairingActivity
     * shows Child Home and gates both Parent Settings (REASON_PARENT_SETTINGS) and legacy Status
     * Re-pair (REASON_REPAIR) behind TamperGuardActivity; cancelling either gate never unpairs.
     *
     * Mutant that breaks this test: removing requirePin(REASON_PARENT_SETTINGS) on Child Home
     * Parent Settings or removing requirePin(REASON_REPAIR) on the status Re-pair button.
     */
    @Test
    fun ay01_pairedChildHomeGatesSetupAndRepairBehindParentPin() {
        val pidBefore = Process.myPid()
        val ownPkg = targetContext.packageName
        val parentSettingsText = targetContext.getString(R.string.c01_parent_settings)
        val statusPairedTitle = targetContext.getString(R.string.status_paired_title)
        val repairLabel = targetContext.getString(R.string.status_repair)
        val pinTitle = targetContext.getString(R.string.pin_gate_title)
        val continueText = targetContext.getString(R.string.pin_gate_continue)

        EscapeTestSupport.awaitActivityResumed(app, PairingActivity::class.java, timeoutMs = 12_000L) {
            app.startActivity(
                Intent(app, PairingActivity::class.java)
                    .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TASK),
            )
        }
        scrollAndFindText(parentSettingsText)
        val parentSettingsBtn = device.wait(
            Until.findObject(By.pkg(ownPkg).text(parentSettingsText)),
            EscapeTestSupport.DEFAULT_TIMEOUT_MS,
        )
        assertNotNull(
            "Paired Child Home must display Parent Settings row (AY01; currentPkg=${device.currentPackageName})",
            parentSettingsBtn,
        )

        // 1. Tapping Parent Settings must raise TamperGuardActivity; cancelling must keep pairing intact.
        val firstGuard = EscapeTestSupport.awaitActivityResumed(
            app,
            TamperGuardActivity::class.java,
            timeoutMs = EscapeTestSupport.DEFAULT_TIMEOUT_MS,
        ) {
            parentSettingsBtn.click()
        }
        assertEquals(
            "Parent Settings row must pass REASON_PARENT_SETTINGS",
            TamperGuardActivity.REASON_PARENT_SETTINGS,
            firstGuard.intent.getStringExtra(TamperGuardActivity.EXTRA_REASON),
        )
        assertTrue(
            "TamperGuardActivity must be visible after tapping Parent Settings",
            device.wait(Until.hasObject(By.pkg(ownPkg).text(pinTitle)), EscapeTestSupport.DEFAULT_TIMEOUT_MS),
        )

        EscapeTestSupport.awaitActivityDestroyed(app, TamperGuardActivity::class.java) {
            device.pressBack()
        }
        assertTrue("Cancelling Parent Settings PIN gate must keep device paired (AY01)", entry.agentSettings().isPairedSync())
        assertTrue(
            "Legacy status title must remain hidden after cancelled Parent Settings PIN gate (AY01)",
            device.findObject(By.pkg(ownPkg).text(statusPairedTitle)) == null,
        )

        // 2. TamperGuardActivity Back goes Home; re-open PairingActivity, tap Parent Settings, and
        // enter the valid parent PIN -> legacy Status screen opens.
        val pairingActivity = EscapeTestSupport.awaitActivityResumed(app, PairingActivity::class.java, timeoutMs = 12_000L) {
            app.startActivity(
                Intent(app, PairingActivity::class.java)
                    .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TASK),
            )
        }
        lastPairingActivity = pairingActivity
        scrollAndFindText(parentSettingsText)
        val parentSettingsAgain = device.wait(
            Until.findObject(By.pkg(ownPkg).text(parentSettingsText)),
            EscapeTestSupport.DEFAULT_TIMEOUT_MS,
        )
        assertNotNull("Parent Settings row must still be reachable after cancel", parentSettingsAgain)
        val secondGuard = EscapeTestSupport.awaitActivityResumed(
            app,
            TamperGuardActivity::class.java,
            timeoutMs = EscapeTestSupport.DEFAULT_TIMEOUT_MS,
        ) {
            parentSettingsAgain.click()
        }
        assertTrue(
            "TamperGuardActivity must show before entering valid PIN",
            device.wait(Until.hasObject(By.pkg(ownPkg).text(pinTitle)), EscapeTestSupport.DEFAULT_TIMEOUT_MS),
        )
        EscapeTestSupport.awaitActivityDestroyed(app, TamperGuardActivity::class.java) {
            instrumentation.runOnMainSync {
                val input = EscapeTestSupport.findViews(secondGuard.window.decorView, EditText::class.java).single()
                val continueBtn = EscapeTestSupport.findViews(secondGuard.window.decorView, Button::class.java)
                    .first { it.text.toString() == continueText }
                input.setText(EscapeTestSupport.validTestCode())
                continueBtn.performClick()
            }
        }
        assertTrue(
            "Legacy status screen must appear after valid parent PIN (AY01)",
            device.wait(Until.hasObject(By.pkg(ownPkg).text(statusPairedTitle)), EscapeTestSupport.DEFAULT_TIMEOUT_MS),
        )

        // 3. Tapping Re-pair must again demand TamperGuardActivity (REASON_REPAIR); cancelling keeps pairing.
        val repairGuard = EscapeTestSupport.awaitActivityResumed(
            app,
            TamperGuardActivity::class.java,
            timeoutMs = EscapeTestSupport.DEFAULT_TIMEOUT_MS,
        ) {
            val selector = By.pkg(ownPkg).text(repairLabel)
            if (device.wait(Until.findObject(selector), 2_000L) == null) {
                runCatching { UiScrollable(UiSelector().scrollable(true)).scrollIntoView(UiSelector().text(repairLabel)) }
            }
            val repair = device.wait(Until.findObject(selector), EscapeTestSupport.DEFAULT_TIMEOUT_MS)
            assertNotNull("Parent settings must have the Re-pair row ('$repairLabel')", repair)
            repair!!.click()
        }
        assertEquals(
            "Re-pair button must pass REASON_REPAIR",
            TamperGuardActivity.REASON_REPAIR,
            repairGuard.intent.getStringExtra(TamperGuardActivity.EXTRA_REASON),
        )
        assertTrue(
            "TamperGuardActivity must show for Re-pair (AY01)",
            device.wait(Until.hasObject(By.pkg(ownPkg).text(pinTitle)), EscapeTestSupport.DEFAULT_TIMEOUT_MS),
        )
        EscapeTestSupport.awaitActivityDestroyed(app, TamperGuardActivity::class.java) {
            device.pressBack()
        }
        assertTrue("Cancelling Re-pair PIN gate must preserve pairing (AY01)", entry.agentSettings().isPairedSync())
        assertEquals("Agent PID must remain unchanged (E18)", pidBefore, Process.myPid())
    }

    companion object {
        private const val TEST_DEVICE_ID = "test-device-741-ay01"
        private const val TEST_CHILD_ID = "test-child-741-ay01"
    }
}
