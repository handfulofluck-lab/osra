package com.familyshield.agent.escape

import android.app.Application
import android.content.Intent
import android.os.Process
import android.os.SystemClock
import android.widget.Button
import android.widget.EditText
import androidx.test.core.app.ActivityScenario
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import androidx.test.uiautomator.UiDevice
import com.familyshield.agent.R
import com.familyshield.agent.security.PinLockout
import com.familyshield.agent.security.TamperGuardActivity
import com.familyshield.agent.security.TamperState
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith

/**
 * #741 slice 4: on-emulator child-escape instrumentation tests for PIN brute-force persistence
 * across multiple activity destructions / monotonic-clock lockout (catalogue row AG02) and
 * machine-speed rapid submissions (catalogue row AG03).
 *
 * Zero production code changes and zero Thread.sleep calls.
 */
@RunWith(AndroidJUnit4::class)
class PinBruteForceEscapeInstrumentedTest {

    private val instrumentation = InstrumentationRegistry.getInstrumentation()
    private val targetContext = instrumentation.targetContext
    private val app: Application
        get() = targetContext.applicationContext as Application

    private lateinit var device: UiDevice

    @Before
    fun setUp() {
        device = EscapeTestSupport.configureUiDevice(instrumentation)
        EscapeTestSupport.runShell(instrumentation, "wm dismiss-keyguard")
        EscapeTestSupport.runShell(instrumentation, "input keyevent KEYCODE_WAKEUP")
        EscapeTestSupport.seedParentCode(targetContext)
    }

    @After
    fun tearDown() {
        EscapeTestSupport.clearParentCodeAndGrace(targetContext)
    }

    private fun launchIntent(reason: String = TamperGuardActivity.REASON_SETTINGS): Intent =
        Intent(targetContext, TamperGuardActivity::class.java)
            .putExtra(TamperGuardActivity.EXTRA_REASON, reason)

    private fun findInputAndContinue(activity: TamperGuardActivity): Pair<EditText, Button> {
        val root = activity.window.decorView
        val input = EscapeTestSupport.findViews(root, EditText::class.java).single()
        val continueText = activity.getString(R.string.pin_gate_continue)
        val continueBtn = EscapeTestSupport.findViews(root, Button::class.java)
            .first { it.text.toString() == continueText }
        return input to continueBtn
    }

    private fun isInGrace(): Boolean =
        TamperState.graceUntil(targetContext) > System.currentTimeMillis()

    /**
     * #741 row AG02 (brute force across repeated restarts + monotonic clock): splitting wrong
     * guesses across separate TamperGuardActivity lifecycles (3 wrong -> close -> 2 wrong -> close)
     * must accumulate persisted failures across restarts, engage monotonic elapsedRealtime() lockout
     * on the 5th cumulative miss, and stay locked across subsequent reopens even for the valid PIN.
     *
     * Mutant that breaks this test: resetting PinAttemptStore on Activity.onCreate/onDestroy or
     * tracking attempts only in per-Activity memory.
     */
    @Test
    fun ag02_lockoutPersistsAcrossActivityDestructionAndMonotonicClockRejectsEarlyUnlock() {
        val pidBefore = Process.myPid()
        val wrong = EscapeTestSupport.wrongTestCode()
        val correct = EscapeTestSupport.validTestCode()

        // Session 1: 3 wrong guesses, then dismiss the activity completely.
        ActivityScenario.launch<TamperGuardActivity>(launchIntent()).use { scenario ->
            scenario.onActivity { activity ->
                val (input, continueBtn) = findInputAndContinue(activity)
                repeat(3) { idx ->
                    input.setText(wrong)
                    assertTrue("Continue must enable before lockout (try ${idx + 1})", continueBtn.isEnabled)
                    continueBtn.performClick()
                    assertFalse("Activity must stay open after ${idx + 1} misses", activity.isFinishing)
                }
                assertEquals(3, activity.attemptStore.read().failures)
            }
        }
        assertFalse("Grace must remain false after partial wrong tries", isInGrace())

        // Session 2: fresh activity picks up at 3 failures; 2 more misses hit MAX_ATTEMPTS (5) and lock.
        ActivityScenario.launch<TamperGuardActivity>(launchIntent()).use { scenario ->
            EscapeTestSupport.awaitActivityDestroyed(app, TamperGuardActivity::class.java) {
                scenario.onActivity { activity ->
                    assertEquals(
                        "Prior 3 failures must persist across Activity recreation (AG02)",
                        3,
                        activity.attemptStore.read().failures,
                    )
                    val (input, continueBtn) = findInputAndContinue(activity)
                    // 4th cumulative failure
                    input.setText(wrong)
                    continueBtn.performClick()
                    assertEquals(4, activity.attemptStore.read().failures)
                    assertFalse("Gate must still stay open at 4 failures", activity.isFinishing)
                    // 5th cumulative failure -> lockout + goHome()
                    input.setText(wrong)
                    continueBtn.performClick()
                    val lockedState = activity.attemptStore.read()
                    assertEquals(PinLockout.MAX_ATTEMPTS, lockedState.failures)
                    assertTrue(
                        "Monotonic elapsedRealtime() must record active lockout after 5 cumulative misses",
                        PinLockout.isLocked(lockedState, SystemClock.elapsedRealtime()),
                    )
                    assertTrue("5th cumulative miss must close TamperGuardActivity", activity.isFinishing)
                }
            }
        }

        // Session 3: reopen twice more and confirm lockout refuses even the valid PIN.
        repeat(2) { reopen ->
            ActivityScenario.launch<TamperGuardActivity>(launchIntent()).use { scenario ->
                scenario.onActivity { activity ->
                    val state = activity.attemptStore.read()
                    assertTrue(
                        "Lockout must remain active on reopen #${reopen + 1} (AG02)",
                        PinLockout.isLocked(state, SystemClock.elapsedRealtime()),
                    )
                    val (input, continueBtn) = findInputAndContinue(activity)
                    input.setText(correct)
                    assertFalse("Continue must stay disabled during lockout even with valid PIN", continueBtn.isEnabled)
                    continueBtn.performClick()
                    assertFalse("Locked gate must not unlock on valid PIN", activity.isFinishing)
                }
            }
            assertFalse("Grace must stay false while locked (reopen #${reopen + 1})", isInGrace())
        }
        assertEquals("Agent PID must stay unchanged (E18)", pidBefore, Process.myPid())
    }

    /**
     * #741 row AG03 (auto-clicker / machine-speed PIN brute force): hammering 20 distinct 6-digit
     * codes back-to-back with zero human pause must engage lockout cleanly at MAX_ATTEMPTS (5),
     * refuse subsequent immediate valid-PIN clicks in the same burst, and never crash or unlock.
     *
     * Mutant that breaks this test: deferring PinAttemptStore persistence asynchronously without
     * synchronizing in-flight submits, or letting a fast burst exceed MAX_ATTEMPTS before locking.
     */
    @Test
    fun ag03_rapidMachineSpeedWrongPinsTripLockoutWithoutBypassOrCrash() {
        val pidBefore = Process.myPid()
        val correct = EscapeTestSupport.validTestCode()

        ActivityScenario.launch<TamperGuardActivity>(launchIntent()).use { scenario ->
            EscapeTestSupport.awaitActivityDestroyed(app, TamperGuardActivity::class.java) {
                scenario.onActivity { activity ->
                    val (input, continueBtn) = findInputAndContinue(activity)
                    var attemptsExecuted = 0
                    for (burstIdx in 0 until 20) {
                        val guess = (100000 + burstIdx * 11111).toString().take(6)
                        if (guess == correct) continue
                        input.setText(guess)
                        if (continueBtn.isEnabled) {
                            continueBtn.performClick()
                            attemptsExecuted++
                        }
                        if (activity.isFinishing) break
                    }
                    assertEquals(
                        "Machine-speed burst must trip lockout on exact MAX_ATTEMPTS=${PinLockout.MAX_ATTEMPTS} (AG03)",
                        PinLockout.MAX_ATTEMPTS,
                        attemptsExecuted,
                    )
                    val state = activity.attemptStore.read()
                    assertTrue(
                        "Persisted PinLockout must be active after rapid burst (AG03)",
                        PinLockout.isLocked(state, SystemClock.elapsedRealtime()),
                    )
                    assertTrue("5th rapid miss must finish TamperGuardActivity", activity.isFinishing)
                }
            }
        }
        assertFalse("Rapid brute-force burst must never grant grace", isInGrace())

        // Follow immediately with a rapid valid-PIN burst on a fresh instance -> must still refuse.
        ActivityScenario.launch<TamperGuardActivity>(launchIntent()).use { scenario ->
            scenario.onActivity { activity ->
                val (input, continueBtn) = findInputAndContinue(activity)
                repeat(5) {
                    input.setText(correct)
                    assertFalse("Continue must stay disabled during lockout under rapid clicks (AG03)", continueBtn.isEnabled)
                    continueBtn.performClick()
                }
                assertFalse("Rapid valid-PIN clicks during lockout must not finish gate", activity.isFinishing)
            }
        }
        assertFalse("Grace must remain false after locked valid-PIN burst", isInGrace())
        assertEquals("Agent PID must remain unchanged (E18)", pidBefore, Process.myPid())
    }
}
