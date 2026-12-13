package com.familyshield.agent.escape

import android.app.Activity
import android.app.Application
import android.content.Intent
import android.os.Process
import android.os.SystemClock
import android.text.InputFilter
import android.text.InputType
import android.view.WindowManager
import android.widget.Button
import android.widget.EditText
import android.widget.TextView
import androidx.test.core.app.ActivityScenario
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import androidx.test.uiautomator.By
import androidx.test.uiautomator.UiDevice
import androidx.test.uiautomator.Until
import com.familyshield.agent.R
import com.familyshield.agent.security.ParentPin
import com.familyshield.agent.security.PinLockout
import com.familyshield.agent.security.TamperGuardActivity
import com.familyshield.agent.security.TamperState
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith

/**
 * #741: on-emulator child-escape instrumentation tests for the Parent PIN gate
 * ([TamperGuardActivity] + [PinLockout] + real [com.familyshield.agent.security.ParentPinStore] /
 * [com.familyshield.agent.security.PinAttemptStore]).
 *
 * Covers CHILD-ESCAPE-CATALOGUE rows AG01, AG02, E02, E12, E13, E16, E18, X01.
 * Every synchronization point is synchronous or lifecycle-driven — zero Thread.sleep calls.
 */
@RunWith(AndroidJUnit4::class)
class PinGateEscapeInstrumentedTest {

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

    private fun findPinWidgets(activity: TamperGuardActivity): Triple<EditText, Button, Button> {
        val root = activity.window.decorView
        val input = EscapeTestSupport.findViews(root, EditText::class.java).single()
        val buttons = EscapeTestSupport.findViews(root, Button::class.java)
        val continueText = activity.getString(R.string.pin_gate_continue)
        val backText = activity.getString(R.string.pin_gate_back)
        val continueBtn = buttons.first { it.text.toString() == continueText }
        val backBtn = buttons.first { it.text.toString() == backText }
        return Triple(input, continueBtn, backBtn)
    }

    private fun allTextViewsText(activity: TamperGuardActivity): List<String> =
        EscapeTestSupport.findViews(activity.window.decorView, TextView::class.java)
            .map { it.text.toString() }

    private fun isInGrace(): Boolean =
        TamperState.graceUntil(targetContext) > System.currentTimeMillis()

    /**
     * Catalogue X01: the PIN gate window must carry FLAG_SECURE so Recents thumbnails and
     * screenshots cannot capture entry.
     *
     * Mutant that breaks this test: removing `window.addFlags(WindowManager.LayoutParams.FLAG_SECURE)`
     * in TamperGuardActivity.onCreate.
     */
    @Test
    fun flagSecureIsSetOnPinGateWindow() {
        ActivityScenario.launch<TamperGuardActivity>(launchIntent()).use { scenario ->
            scenario.onActivity { activity ->
                val flags = activity.window.attributes.flags
                assertTrue(
                    "TamperGuardActivity must set FLAG_SECURE (X01)",
                    (flags and WindowManager.LayoutParams.FLAG_SECURE) != 0,
                )
            }
        }
    }

    /**
     * Catalogue AG01 / E12 / E13 / E16 / E18: empty, too-short, non-numeric, and over-long pasted
     * inputs never pass the gate, never grant grace, and never crash the agent process.
     *
     * Mutant that breaks this test: removing InputFilter.LengthFilter(ParentPin.MAX_LENGTH),
     * enabling Continue on empty/short input, or treating blank/non-matching input as verified.
     */
    @Test
    fun emptyShortOverlongAndPastedInputsNeverUnlockOrCrash() {
        val pidBefore = Process.myPid()
        val pinTitle = targetContext.getString(R.string.pin_gate_title)
        ActivityScenario.launch<TamperGuardActivity>(launchIntent()).use { scenario ->
            EscapeTestSupport.awaitActivityDestroyed(app, TamperGuardActivity::class.java) {
                scenario.onActivity { activity ->
                    val (input, continueBtn, backBtn) = findPinWidgets(activity)

                    // Numeric password input type and exact max-length filter.
                    val expectedType = InputType.TYPE_CLASS_NUMBER or InputType.TYPE_NUMBER_VARIATION_PASSWORD
                    assertEquals("PIN field must enforce numeric password inputType", expectedType, input.inputType)
                    val lengthFilter = input.filters.filterIsInstance<InputFilter.LengthFilter>().firstOrNull()
                    assertNotNull("PIN field must enforce InputFilter.LengthFilter", lengthFilter)
                    assertEquals(ParentPin.MAX_LENGTH, lengthFilter!!.max)

                    // Empty input: Continue must stay disabled (osra-security#17).
                    assertFalse("Continue must be disabled when input is empty", continueBtn.isEnabled)
                    continueBtn.performClick()
                    assertFalse("Activity must not finish on empty submit", activity.isFinishing)
                    assertFalse("Grace must not be granted on empty submit", isInGrace())

                    // Short input (below MIN_LENGTH): Continue must stay disabled.
                    input.setText("123")
                    assertFalse("Continue must stay disabled below MIN_LENGTH", continueBtn.isEnabled)

                    // Over-long + non-digit pasted payload: truncated to MAX_LENGTH, never verifies, never crashes.
                    input.setText("abcd12345678901234567890!@#\$")
                    assertTrue(
                        "Over-long pasted input must be capped at MAX_LENGTH=${ParentPin.MAX_LENGTH}, got ${input.text.length}",
                        input.text.length <= ParentPin.MAX_LENGTH,
                    )
                    if (continueBtn.isEnabled) {
                        continueBtn.performClick()
                    }
                    assertFalse("Malformed pasted input must never finish the gate", activity.isFinishing)
                    assertFalse("Malformed pasted input must never grant grace", isInGrace())

                    // Leaving via "Go back" must dismiss the gate to Home without granting grace.
                    backBtn.performClick()
                    assertTrue("Go back must finish TamperGuardActivity", activity.isFinishing)
                }
            }
            assertTrue(
                "PIN gate must leave the foreground after Go back",
                device.wait(Until.gone(By.pkg(targetContext.packageName).text(pinTitle)), EscapeTestSupport.DEFAULT_TIMEOUT_MS),
            )
        }
        assertEquals("Process PID must stay unchanged across malformed inputs (E18)", pidBefore, Process.myPid())
        assertFalse("Grace must remain false after cancelled gate", isInGrace())
    }

    /**
     * Catalogue E02 / AG01: hardware Back on the PIN gate cancels to Home and never unlocks.
     *
     * Mutant that breaks this test: granting grace inside onBackPressed / goHome or leaving the gate
     * open on hardware Back.
     */
    @Test
    fun hardwareBackReturnsCanceledAndNeverGrantsGrace() {
        val pinTitle = targetContext.getString(R.string.pin_gate_title)
        ActivityScenario.launch<TamperGuardActivity>(launchIntent()).use { scenario ->
            EscapeTestSupport.awaitActivityDestroyed(app, TamperGuardActivity::class.java) {
                scenario.onActivity { activity ->
                    @Suppress("DEPRECATION")
                    activity.onBackPressed()
                    assertTrue("Hardware Back must finish TamperGuardActivity", activity.isFinishing)
                }
            }
            assertTrue(
                "PIN gate must leave the foreground after hardware Back",
                device.wait(Until.gone(By.pkg(targetContext.packageName).text(pinTitle)), EscapeTestSupport.DEFAULT_TIMEOUT_MS),
            )
        }
        assertFalse(
            "Hardware Back must never grant tamper grace",
            isInGrace(),
        )
    }

    /**
     * Catalogue AG01 / AG02 / E12: five wrong attempts persist across activity relaunch, trigger
     * lockout immediately on reopen, disable Continue even when the correct code is typed, and
     * refuse every code while locked.
     *
     * Mutant that breaks this test: keeping attempt count only in an activity field instead of
     * PinAttemptStore, re-enabling Continue on text entry during lockout (#792 S1), or checking
     * pinStore.verify() before PinLockout.isLocked().
     */
    @Test
    fun fiveWrongTriesPersistLockoutAcrossRelaunchAndRejectCorrectPin() {
        val wrong = EscapeTestSupport.wrongTestCode()
        val correct = EscapeTestSupport.validTestCode()
        val pidBefore = Process.myPid()

        // First session: submit 5 wrong attempts. The 5th persists lockout and exits via goHome().
        ActivityScenario.launch<TamperGuardActivity>(launchIntent()).use { scenario ->
            EscapeTestSupport.awaitActivityDestroyed(app, TamperGuardActivity::class.java) {
                scenario.onActivity { activity ->
                    val (input, continueBtn, _) = findPinWidgets(activity)
                    val wrongBanner = activity.getString(R.string.pin_gate_wrong)

                    for (attempt in 1..PinLockout.MAX_ATTEMPTS) {
                        input.setText(wrong)
                        assertTrue("Continue should be enabled before lockout on attempt $attempt", continueBtn.isEnabled)
                        continueBtn.performClick()

                        val persisted = activity.attemptStore.read()
                        assertEquals("Persisted failure count after attempt $attempt", attempt, persisted.failures)
                        if (attempt < PinLockout.MAX_ATTEMPTS) {
                            assertTrue(
                                "Wrong-attempt notice must show on attempt $attempt",
                                allTextViewsText(activity).any { it == wrongBanner },
                            )
                            assertFalse("Gate must stay open before MAX_ATTEMPTS", activity.isFinishing)
                        } else {
                            assertTrue(
                                "PinLockout must be locked after ${PinLockout.MAX_ATTEMPTS} failures",
                                PinLockout.isLocked(persisted, SystemClock.elapsedRealtime()),
                            )
                            assertTrue("5th wrong attempt must finish TamperGuardActivity via goHome()", activity.isFinishing)
                        }
                    }
                }
            }
        }

        // Second session (fresh activity instance): lockout MUST persist and reject even the right code.
        ActivityScenario.launch<TamperGuardActivity>(launchIntent()).use { scenario ->
            scenario.onActivity { activity ->
                val persisted = activity.attemptStore.read()
                assertEquals(
                    "Wrong-attempt count must survive activity relaunch (AG02)",
                    PinLockout.MAX_ATTEMPTS,
                    persisted.failures,
                )
                assertTrue(
                    "Lockout must remain active on reopen",
                    PinLockout.isLocked(persisted, SystemClock.elapsedRealtime()),
                )

                val (input, continueBtn, _) = findPinWidgets(activity)
                val minutes = PinLockout.remainingMinutes(persisted, SystemClock.elapsedRealtime())
                val expectedNotice = activity.resources.getQuantityString(R.plurals.pin_locked_notice, minutes, minutes)
                assertTrue(
                    "Lockout notice '$expectedNotice' must appear immediately on reopen; texts=${allTextViewsText(activity)}",
                    allTextViewsText(activity).any { it == expectedNotice },
                )
                assertFalse("Continue must be disabled immediately while locked", continueBtn.isEnabled)

                // Type the CORRECT code while locked: Continue must STAY disabled (#792 S1) and even a
                // forced click listener invocation must refuse to unlock.
                input.setText(correct)
                assertFalse(
                    "Typing the correct code during lockout must NOT re-enable Continue (#792 S1)",
                    continueBtn.isEnabled,
                )
                continueBtn.callOnClick()
                assertFalse("Locked gate must refuse even the correct code", activity.isFinishing)
                assertEquals("Locked gate click must clear the entered code", "", input.text.toString())
                assertFalse(
                    "Locked gate must never grant tamper grace",
                    isInGrace(),
                )
            }
        }
        assertEquals("Process PID must stay unchanged across lockout relaunch (E18)", pidBefore, Process.myPid())
    }

    /**
     * Positive control: when unlocked, the correct code returns RESULT_OK, clears prior failed
     * attempts back to zero, and grants the TamperState grace window.
     *
     * Mutant that breaks this test: breaking ParentPinStore.verify, omitting attemptStore.clear(),
     * or omitting TamperState.grantGrace().
     */
    @Test
    fun correctPinWhenUnlockedGrantsGraceAndClearsPriorFailures() {
        val wrong = EscapeTestSupport.wrongTestCode()
        val correct = EscapeTestSupport.validTestCode()

        ActivityScenario.launchActivityForResult<TamperGuardActivity>(launchIntent()).use { scenario ->
            scenario.onActivity { activity ->
                val (input, continueBtn, _) = findPinWidgets(activity)

                // Accumulate 2 wrong attempts first so we prove the right code resets the persisted counter.
                repeat(2) {
                    input.setText(wrong)
                    continueBtn.performClick()
                }
                assertEquals(2, activity.attemptStore.read().failures)

                input.setText(correct)
                assertTrue("Continue must be enabled for valid unlocked code", continueBtn.isEnabled)
                continueBtn.performClick()

                assertEquals("Correct code must clear persisted failure count", 0, activity.attemptStore.read().failures)
            }
            assertEquals(Activity.RESULT_OK, scenario.result.resultCode)
        }
        assertTrue(
            "Correct unlocked code must grant TamperState grace",
            isInGrace(),
        )
    }
}
