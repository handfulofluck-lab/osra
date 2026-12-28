package com.familyshield.agent.escape

import android.app.Activity
import android.app.Application
import android.content.Intent
import android.content.IntentFilter
import android.provider.Settings
import android.widget.Button
import android.widget.EditText
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import androidx.test.uiautomator.By
import androidx.test.uiautomator.UiDevice
import androidx.test.uiautomator.Until
import com.familyshield.agent.R
import com.familyshield.agent.commands.LockActivity
import com.familyshield.agent.di.WorkerEntryPoint
import com.familyshield.agent.enforcement.LockState
import com.familyshield.agent.enforcement.PinOpenStore
import com.familyshield.agent.enforcement.PinOpenTime
import com.familyshield.agent.security.LockPinActivity
import com.familyshield.agent.security.TamperState
import com.familyshield.agent.sos.SosActivity
import dagger.hilt.android.EntryPointAccessors
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith

/** osra#2248: a parent opens the closed phone with the PIN, and the phone closes itself again. */
@RunWith(AndroidJUnit4::class)
class PinOpenInstrumentedTest {

    private val instrumentation = InstrumentationRegistry.getInstrumentation()
    private val targetContext = instrumentation.targetContext
    private val app: Application get() = targetContext.applicationContext as Application
    private val dispatcher get() = EntryPointAccessors.fromApplication(app, WorkerEntryPoint::class.java).commandDispatcher()
    private lateinit var device: UiDevice

    @Before
    fun setUp() {
        device = EscapeTestSupport.configureUiDevice(instrumentation)
        EscapeTestSupport.ensureAccessibilityMonitorBound(instrumentation, targetContext)
        EscapeTestSupport.clearLockAndDismiss(targetContext)
        PinOpenStore.clear(app)
        EscapeTestSupport.seedParentCode(targetContext)
    }

    @After
    fun tearDown() {
        PinOpenStore.clear(app)
        EscapeTestSupport.clearParentCodeAndGrace(targetContext)
        EscapeTestSupport.clearLockAndDismiss(targetContext)
        device.pressHome()
    }

    private fun text(id: Int) = By.pkg(targetContext.packageName).text(targetContext.getString(id))
    private fun shows(id: Int) = device.wait(Until.hasObject(text(id)), EscapeTestSupport.DEFAULT_TIMEOUT_MS)

    private fun lock() {
        EscapeTestSupport.awaitActivityResumed(app, LockActivity::class.java) { dispatcher.dispatch("lock", emptyMap()) }
        assertTrue(shows(R.string.lock_locked_title))
    }

    private fun openGate(): LockPinActivity {
        assertTrue("the closed screen offers the PIN", shows(R.string.pin_unlock))
        return EscapeTestSupport.awaitActivityResumed(app, LockPinActivity::class.java) {
            device.findObject(text(R.string.pin_unlock)).click()
        }
    }

    private fun enter(gate: Activity, code: String) = instrumentation.runOnMainSync {
        val root = gate.window.decorView
        EscapeTestSupport.findViews(root, EditText::class.java).single().setText(code)
        EscapeTestSupport.findViews(root, Button::class.java)
            .first { it.text.toString() == gate.getString(R.string.pin_gate_continue) }.performClick()
    }

    private fun choose(id: Int) {
        assertTrue(shows(id))
        device.findObject(text(id)).click()
        assertTrue("the closed screen goes away", device.wait(Until.gone(text(R.string.lock_locked_title)), 10_000L))
    }

    /** As if the chosen time had passed: the same record, opened long enough ago, on the same boot. */
    private fun letTimePass() {
        val running = PinOpenStore.stored(app) as PinOpenTime.Stored.Running
        // The emulator may have been up for less than a quarter of an hour, so the boot changes instead of the clock.
        val boot = Settings.Global.getInt(app.contentResolver, Settings.Global.BOOT_COUNT)
        PinOpenStore.keep(app, PinOpenTime.Stored.Running(running.opening.copy(bootCount = boot - 1)))
    }

    /** Mutants: open before the tap; leave the grace in; never ask [com.familyshield.agent.commands.PinOpening.lockIfOver]. */
    @Test
    fun rightPinOpensAfterTheTapAndLockComesBackByItself() {
        lock()
        enter(openGate(), EscapeTestSupport.validTestCode())
        assertTrue(shows(R.string.pin_open_title))
        assertTrue("the PIN alone opens nothing", LockState.isActive(app))
        assertTrue("and gives no grace for protected settings", TamperState.graceUntil(app) <= System.currentTimeMillis())
        choose(R.string.pin_open_15_minutes)
        assertFalse(LockState.isActive(app))
        assertTrue(dispatcher.pinOpening.remainingMs()!! in 1..15 * 60_000L)

        letTimePass()
        // Only a window change: the service has to notice by itself.
        EscapeTestSupport.awaitActivityResumed(app, LockActivity::class.java) { device.pressHome(); device.pressRecentApps() }
        assertTrue(LockState.isActive(app))
        assertTrue(shows(R.string.lock_locked_title))
        assertEquals(listOf(null, true), PinOpenStore.reports(app).map { it.locked })
    }

    /** Mutant: keep the choices when the page leaves the screen, so that the child can choose. */
    @Test
    fun leavingThePageWithoutAChoiceKeepsThePhoneLocked() {
        lock()
        val gate = openGate()
        enter(gate, EscapeTestSupport.validTestCode())
        assertTrue(shows(R.string.pin_open_title))
        // The screen goes off: after Home the service would bring the closed screen back and hide a page that stays.
        EscapeTestSupport.awaitActivityDestroyed(app, LockPinActivity::class.java) { device.sleep() }
        device.wakeUp()
        EscapeTestSupport.runShell(instrumentation, "wm dismiss-keyguard")
        assertTrue(LockState.isActive(app))
        assertTrue(shows(R.string.lock_locked_title))
        assertFalse(device.hasObject(text(R.string.pin_open_title)))
        assertTrue("nothing to tell the server", PinOpenStore.reports(app).isEmpty())
    }

    /** Mutants: go Home on Back; count the tries of this page apart from the other gates. */
    @Test
    fun wrongPinAndBackLeadToTheClosedScreen() {
        lock()
        val gate = openGate()
        enter(gate, EscapeTestSupport.wrongTestCode())
        assertTrue(shows(R.string.pin_gate_wrong))
        assertEquals("the one count of all PIN pages", 1, gate.attemptStore.read().failures)
        // The service would bring the closed screen back from Home too, so watch what the gate itself starts.
        val home = instrumentation.addMonitor(IntentFilter(Intent.ACTION_MAIN).apply { addCategory(Intent.CATEGORY_HOME) }, null, false)
        EscapeTestSupport.awaitActivityResumed(app, LockActivity::class.java) {
            instrumentation.runOnMainSync {
                EscapeTestSupport.findViews(gate.window.decorView, Button::class.java)
                    .first { it.text.toString() == gate.getString(R.string.pin_gate_back) }.performClick()
            }
        }
        instrumentation.removeMonitor(home)
        assertEquals("not by way of Home", 0, home.hits)
        assertTrue(LockState.isActive(app))
    }

    /** Mutant: start [LockActivity] at the end of the time without asking whether SOS is open. */
    @Test
    fun lockWaitsBehindAnOpenSos() {
        lock()
        enter(openGate(), EscapeTestSupport.validTestCode())
        assertTrue(shows(R.string.pin_open_title))
        choose(R.string.pin_open_1_hour)
        EscapeTestSupport.awaitActivityResumed(app, SosActivity::class.java) {
            app.startActivity(
                Intent(app, SosActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK),
            )
        }
        letTimePass()
        dispatcher.pinOpening.lockIfOver()
        assertTrue(LockState.isActive(app))
        assertFalse("SOS stays in front", device.wait(Until.hasObject(text(R.string.lock_locked_title)), 3_000L) == true)
        assertTrue(SosActivity.isShowing)
    }
}
