package com.familyshield.agent.escape

import android.app.Application
import android.content.Intent
import android.widget.Button
import android.widget.EditText
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import androidx.test.uiautomator.By
import androidx.test.uiautomator.UiDevice
import androidx.test.uiautomator.Until
import com.familyshield.agent.R
import com.familyshield.agent.commands.LockActivity
import com.familyshield.agent.commands.RingActivity
import com.familyshield.agent.commands.RingPolicy
import com.familyshield.agent.commands.Ringer
import com.familyshield.agent.enforcement.LockState
import com.familyshield.agent.security.PinLockout
import com.familyshield.agent.security.TamperGuardActivity
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import java.util.regex.Pattern

/**
 * Where the PIN page the ring screen opened leads when it closes without the PIN: to the ring screen while the ring
 * runs, Home once it has ended, and to Lock when a Lock began meanwhile.
 *
 * Mutants: close onto the ring screen for "Go back" only → [fifthWrongPinReturnsToTheRingScreen]; drop the
 * `Ringer.isRinging` condition → [goBackAfterTheRingEndedGoesHome].
 */
@RunWith(AndroidJUnit4::class)
class RingPinReturnInstrumentedTest {

    private val instrumentation = InstrumentationRegistry.getInstrumentation()
    private val targetContext = instrumentation.targetContext
    private val app: Application
        get() = targetContext.applicationContext as Application
    private val pkg get() = targetContext.packageName
    private val ringTitle get() = targetContext.getString(R.string.ring_title)

    private lateinit var device: UiDevice

    @Before
    fun setUp() {
        device = EscapeTestSupport.configureUiDevice(instrumentation)
        EscapeTestSupport.ensureAccessibilityMonitorBound(instrumentation, targetContext)
        EscapeTestSupport.clearLockAndDismiss(targetContext)
        EscapeTestSupport.seedParentCode(targetContext)
        Ringer.stop(targetContext, RingPolicy.StopSource.PARENT_COMMAND)
        device.pressHome()
        device.waitForIdle()
    }

    @After
    fun tearDown() {
        Ringer.stop(targetContext, RingPolicy.StopSource.PARENT_COMMAND)
        EscapeTestSupport.clearLockAndDismiss(targetContext)
        EscapeTestSupport.clearParentCodeAndGrace(targetContext)
        device.pressHome()
        device.waitForIdle()
    }

    /** Starts a ring and opens its PIN page the way a parent does. */
    private fun openPinPageFromRing(): TamperGuardActivity {
        EscapeTestSupport.awaitActivityResumed(app, RingActivity::class.java) {
            instrumentation.runOnMainSync { Ringer.start(targetContext) }
        }
        val stopLabel = Pattern.compile(Pattern.quote(targetContext.getString(R.string.ring_stop)), Pattern.CASE_INSENSITIVE)
        return EscapeTestSupport.awaitActivityResumed(app, TamperGuardActivity::class.java) {
            val stop = device.wait(Until.findObject(By.pkg(pkg).text(stopLabel)), EscapeTestSupport.DEFAULT_TIMEOUT_MS)
            assertNotNull("the stop button must be on the ring screen", stop)
            stop.click()
        }
    }

    private fun button(gate: TamperGuardActivity, label: Int): Button =
        EscapeTestSupport.findViews(gate.window.decorView, Button::class.java).first { it.text.toString() == targetContext.getString(label) }

    @Test
    fun fifthWrongPinReturnsToTheRingScreen() {
        val gate = openPinPageFromRing()
        try {
            EscapeTestSupport.awaitActivityResumed(app, RingActivity::class.java) {
                instrumentation.runOnMainSync {
                    val input = EscapeTestSupport.findViews(gate.window.decorView, EditText::class.java).single()
                    repeat(PinLockout.MAX_ATTEMPTS) {
                        input.setText(EscapeTestSupport.wrongTestCode())
                        button(gate, R.string.pin_gate_continue).performClick()
                    }
                }
            }
            assertEquals("every wrong PIN counts", PinLockout.MAX_ATTEMPTS, gate.attemptStore.read().failures)
            assertTrue("the ring screen is in front", device.wait(Until.hasObject(By.pkg(pkg).text(ringTitle)), EscapeTestSupport.DEFAULT_TIMEOUT_MS))
            assertTrue("and still rings", Ringer.isRinging)
        } finally {
            gate.attemptStore.clear()
        }
    }

    @Test
    fun goBackAfterTheRingEndedGoesHome() {
        val gate = openPinPageFromRing()
        instrumentation.runOnMainSync { Ringer.stop(targetContext, RingPolicy.StopSource.PARENT_COMMAND) }
        instrumentation.runOnMainSync { if (!gate.isFinishing && !gate.isDestroyed) button(gate, R.string.pin_gate_back).performClick() }
        assertTrue(
            "the home screen is in front (front=${EscapeTestSupport.frontWindowKind(instrumentation)})",
            device.wait(Until.hasObject(By.pkg(device.launcherPackageName).depth(0)), EscapeTestSupport.DEFAULT_TIMEOUT_MS),
        )
        assertTrue("the ring screen is gone", device.wait(Until.gone(By.pkg(pkg).text(ringTitle)), EscapeTestSupport.DEFAULT_TIMEOUT_MS))
        assertFalse(Ringer.isRinging)
    }

    @Test
    fun lockThatBeganBehindThePinPageIsInFrontWhenTheRingEnds() {
        val gate = openPinPageFromRing()
        LockState.set(app, LockActivity.MODE_LOCKED)
        app.startActivity(
            Intent(app, LockActivity::class.java)
                .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                .putExtra(LockActivity.EXTRA_MODE, LockActivity.MODE_LOCKED),
        )
        device.waitForIdle()
        instrumentation.runOnMainSync { if (!gate.isFinishing && !gate.isDestroyed) button(gate, R.string.pin_gate_back).performClick() }
        assertTrue("the ring screen is in front while it rings", device.wait(Until.hasObject(By.pkg(pkg).text(ringTitle)), EscapeTestSupport.DEFAULT_TIMEOUT_MS))
        assertTrue(Ringer.isRinging)

        instrumentation.runOnMainSync { Ringer.stop(targetContext, RingPolicy.StopSource.PARENT_COMMAND) }
        val lockTitle = targetContext.getString(R.string.lock_locked_title)
        assertTrue(
            "Lock is in front once the ring has ended (front=${EscapeTestSupport.frontWindowKind(instrumentation)})",
            device.wait(Until.hasObject(By.pkg(pkg).text(lockTitle)), EscapeTestSupport.DEFAULT_TIMEOUT_MS),
        )
        assertTrue(LockState.isActive(app))
    }
}
