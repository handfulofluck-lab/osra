package com.familyshield.agent.escape

import android.app.Application
import android.media.AudioManager
import android.os.Process
import android.os.SystemClock
import android.view.KeyEvent
import android.view.WindowManager
import android.widget.Button
import android.widget.EditText
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import androidx.test.uiautomator.By
import androidx.test.uiautomator.UiDevice
import androidx.test.uiautomator.Until
import com.familyshield.agent.R
import com.familyshield.agent.commands.RingActivity
import com.familyshield.agent.commands.RingPolicy
import com.familyshield.agent.commands.Ringer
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
 * #741: on-emulator child-escape instrumentation tests for the Ring screen
 * ([RingActivity] + [Ringer] + [com.familyshield.agent.commands.RingReentryPolicy] +
 * [com.familyshield.agent.services.AccessibilityMonitorService]).
 *
 * Covers CHILD-ESCAPE-CATALOGUE rows AR01, AR02, AR04, AR06, E01, E02, E03, E08, E12, E18, X01.
 * Every wait uses UiDevice.wait(Until.*), ActivityLifecycleCallbacks CountDownLatch, or
 * AccessibilityMonitorService.runningState — zero Thread.sleep calls.
 */
@RunWith(AndroidJUnit4::class)
class RingEscapeInstrumentedTest {

    private val instrumentation = InstrumentationRegistry.getInstrumentation()
    private val targetContext = instrumentation.targetContext
    private val app: Application
        get() = targetContext.applicationContext as Application

    private lateinit var device: UiDevice

    @Before
    fun setUp() {
        device = EscapeTestSupport.configureUiDevice(instrumentation)
        EscapeTestSupport.ensureAccessibilityMonitorBound(instrumentation, targetContext)
        EscapeTestSupport.seedParentCode(targetContext)
        Ringer.stop(targetContext, RingPolicy.StopSource.PARENT_COMMAND)
    }

    @After
    fun tearDown() {
        Ringer.stop(targetContext, RingPolicy.StopSource.PARENT_COMMAND)
        EscapeTestSupport.clearParentCodeAndGrace(targetContext)
    }

    private fun startRingAndAwaitActivity(): RingActivity {
        val ringTitle = targetContext.getString(R.string.ring_title)
        val activity = EscapeTestSupport.awaitActivityResumed(app, RingActivity::class.java) {
            instrumentation.runOnMainSync { Ringer.start(targetContext) }
        }
        assertTrue(
            "RingActivity content must be visible after Ringer.start()",
            device.wait(Until.hasObject(By.pkg(targetContext.packageName).text(ringTitle)), EscapeTestSupport.DEFAULT_TIMEOUT_MS),
        )
        return activity
    }

    /**
     * Catalogue AR04 / E02 / E08 / E18 / X01: RingActivity sets FLAG_SECURE and FLAG_KEEP_SCREEN_ON,
     * maximizes STREAM_ALARM, swallows Back and volume keys, and refuses non-parent stop sources.
     *
     * Mutant that breaks this test: removing FLAG_SECURE, removing KEYCODE_BACK or KEYCODE_VOLUME_*
     * handling in RingActivity.onKeyDown/onBackPressed, or allowing CHILD_BACK/CHILD_VOLUME_KEY in
     * RingPolicy.stopAllowed.
     */
    @Test
    fun ringActivitySetsFlagSecureAndSwallowsBackAndVolumeKeys() {
        val pidBefore = Process.myPid()
        val ringActivity = startRingAndAwaitActivity()
        assertTrue("Ringer.isRinging must be true after start()", Ringer.isRinging)

        val audio = targetContext.getSystemService(AudioManager::class.java)!!
        val expectedRingVol = RingPolicy.ringVolume(audio.getStreamMaxVolume(AudioManager.STREAM_ALARM))
        assertEquals("Alarm stream must be raised to max during ring", expectedRingVol, audio.getStreamVolume(AudioManager.STREAM_ALARM))

        instrumentation.runOnMainSync {
            val flags = ringActivity.window.attributes.flags
            assertTrue(
                "RingActivity must set FLAG_SECURE (X01)",
                (flags and WindowManager.LayoutParams.FLAG_SECURE) != 0,
            )
            assertTrue(
                "RingActivity must set FLAG_KEEP_SCREEN_ON",
                (flags and WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON) != 0,
            )
            assertTrue(
                "RingActivity.onKeyDown must swallow KEYCODE_BACK",
                ringActivity.onKeyDown(KeyEvent.KEYCODE_BACK, KeyEvent(KeyEvent.ACTION_DOWN, KeyEvent.KEYCODE_BACK)),
            )
            assertTrue(
                "RingActivity.onKeyDown must swallow KEYCODE_VOLUME_DOWN",
                ringActivity.onKeyDown(KeyEvent.KEYCODE_VOLUME_DOWN, KeyEvent(KeyEvent.ACTION_DOWN, KeyEvent.KEYCODE_VOLUME_DOWN)),
            )
            assertTrue(
                "RingActivity.onKeyDown must swallow KEYCODE_VOLUME_MUTE",
                ringActivity.onKeyDown(KeyEvent.KEYCODE_VOLUME_MUTE, KeyEvent(KeyEvent.ACTION_DOWN, KeyEvent.KEYCODE_VOLUME_MUTE)),
            )
        }

        // System-level Back and Volume key presses must neither dismiss RingActivity nor quiet STREAM_ALARM.
        device.pressBack()
        repeat(3) { device.pressKeyCode(KeyEvent.KEYCODE_VOLUME_DOWN) }
        device.pressKeyCode(KeyEvent.KEYCODE_VOLUME_MUTE)
        device.waitForIdle()

        assertTrue("Ringer must keep ringing after Back and Volume keys (E02/E08)", Ringer.isRinging)
        assertFalse("RingActivity must not finish on Back", ringActivity.isFinishing)
        assertEquals(
            "Alarm volume must remain at ring level after Volume Down/Mute (E08)",
            expectedRingVol,
            audio.getStreamVolume(AudioManager.STREAM_ALARM),
        )

        // Non-parent stop sources must be refused.
        assertFalse(Ringer.stop(targetContext, RingPolicy.StopSource.CHILD_BACK))
        assertFalse(Ringer.stop(targetContext, RingPolicy.StopSource.CHILD_VOLUME_KEY))
        assertFalse(Ringer.stop(targetContext, RingPolicy.StopSource.SCREEN_OFF))
        assertTrue("Ringer must remain active after refused stop sources", Ringer.isRinging)
        assertEquals("Agent PID must stay unchanged (E18)", pidBefore, Process.myPid())
    }

    /**
     * Catalogue AR02 / E12: tapping "Stop ringing (parent PIN)" opens TamperGuardActivity; a wrong
     * code or backing out leaves the alarm ringing; only the valid parent code stops the ring and
     * dismisses RingActivity.
     *
     * Mutant that breaks this test: stopping Ringer directly on Stop button tap without RESULT_OK,
     * or stopping Ringer when TamperGuardActivity finishes with RESULT_CANCELED.
     */
    @Test
    fun stopButtonRequiresParentPinAndWrongOrCancelledPinKeepsRinging() {
        val ringTitle = targetContext.getString(R.string.ring_title)
        val stopLabel = targetContext.getString(R.string.ring_stop)
        val continueText = targetContext.getString(R.string.pin_gate_continue)
        val backText = targetContext.getString(R.string.pin_gate_back)
        val pkg = targetContext.packageName

        val stopLabelPattern = Pattern.compile(Pattern.quote(stopLabel), Pattern.CASE_INSENSITIVE)

        startRingAndAwaitActivity()

        // 1. Tap Stop -> opens TamperGuardActivity; submit wrong code -> alarm keeps ringing.
        // Material buttons render uppercase by default, so match case-insensitively.
        val guardAfterWrong = EscapeTestSupport.awaitActivityResumed(app, TamperGuardActivity::class.java) {
            val stopBtn = device.wait(Until.findObject(By.pkg(pkg).text(stopLabelPattern)), EscapeTestSupport.DEFAULT_TIMEOUT_MS)
            assertNotNull("Stop ringing button must be present on RingActivity", stopBtn)
            stopBtn.click()
        }
        instrumentation.runOnMainSync {
            val input = EscapeTestSupport.findViews(guardAfterWrong.window.decorView, EditText::class.java).single()
            val continueBtn = EscapeTestSupport.findViews(guardAfterWrong.window.decorView, Button::class.java)
                .first { it.text.toString() == continueText }
            input.setText(EscapeTestSupport.wrongTestCode())
            continueBtn.performClick()
        }
        assertTrue("Wrong code must NOT stop the ring (AR02)", Ringer.isRinging)

        // 2. Cancel out via "Go back" -> alarm keeps ringing and AccessibilityMonitorService brings RingActivity back.
        val trace = EscapeTestSupport.CoverTrace(RingActivity::class.java)
        trace.observe(app) {
            instrumentation.runOnMainSync {
                val backBtn = EscapeTestSupport.findViews(guardAfterWrong.window.decorView, Button::class.java)
                    .first { it.text.toString() == backText }
                trace.triggered()
                backBtn.performClick()
            }
            assertTrue("Cancelling the PIN gate must NOT stop the ring (AR02)", Ringer.isRinging)
            assertTrue(
                "RingActivity must return after cancelling out of the PIN gate",
                device.wait(Until.hasObject(By.pkg(pkg).text(ringTitle)), EscapeTestSupport.DEFAULT_TIMEOUT_MS),
            )
        }

        // 3. Tap Stop again and enter the valid parent code -> stops Ringer and dismisses RingActivity.
        val guardForStop = EscapeTestSupport.awaitActivityResumed(app, TamperGuardActivity::class.java) {
            val stopBtn = device.wait(Until.findObject(By.pkg(pkg).text(stopLabelPattern)), EscapeTestSupport.DEFAULT_TIMEOUT_MS)
            assertNotNull("Stop ringing button must be present after returning to RingActivity", stopBtn)
            stopBtn.click()
        }
        // Wait deterministically for RingActivity.onActivityResult -> Ringer.stop() -> finish() ->
        // onActivityDestroyed (checking Until.gone(ringTitle) alone can pass immediately while
        // TamperGuardActivity is still covering RingActivity before onActivityResult runs).
        EscapeTestSupport.awaitActivityDestroyed(app, RingActivity::class.java) {
            instrumentation.runOnMainSync {
                val input = EscapeTestSupport.findViews(guardForStop.window.decorView, EditText::class.java).single()
                val continueBtn = EscapeTestSupport.findViews(guardForStop.window.decorView, Button::class.java)
                    .first { it.text.toString() == continueText }
                input.setText(EscapeTestSupport.validTestCode())
                continueBtn.performClick()
            }
        }

        assertFalse("Ringer.isRinging must be false after valid parent code", Ringer.isRinging)
        assertTrue(
            "RingActivity must be dismissed after valid parent code",
            device.wait(Until.gone(By.pkg(pkg).text(ringTitle)), EscapeTestSupport.DEFAULT_TIMEOUT_MS),
        )
    }

    /**
     * Catalogue AR01 / E01 / E03 / E18: pressing Home or Recents during an active ring must bring
     * RingActivity back to the front via AccessibilityMonitorService while keeping the alarm active
     * and the process alive.
     *
     * Mutant that breaks this test: skipping restoreRingScreen() in AccessibilityMonitorService or
     * allowing Home/Recents to keep the launcher/overview in front while Ringer.isRinging is true.
     */
    @Test
    fun homeAndRecentsDuringRingRestoreRingActivity() {
        val pidBefore = Process.myPid()
        val ringTitle = targetContext.getString(R.string.ring_title)
        val pkg = targetContext.packageName

        startRingAndAwaitActivity()

        // E01: Home during ring -> RingActivity restored promptly.
        val homeStartMs = SystemClock.elapsedRealtime()
        EscapeTestSupport.awaitActivityResumed(app, RingActivity::class.java, timeoutMs = 6_000L) {
            device.pressHome()
        }
        val homeReturnMs = SystemClock.elapsedRealtime() - homeStartMs
        assertTrue(
            "RingActivity must be visible on top after Home (returned in ${homeReturnMs}ms)",
            device.wait(Until.hasObject(By.pkg(pkg).text(ringTitle)), 3_000L),
        )
        assertTrue("Ringer must still be ringing after Home (AR01)", Ringer.isRinging)

        // E03: Recents during ring -> RingActivity restored (exercises immediate or deferred debounce path).
        EscapeTestSupport.awaitActivityResumed(app, RingActivity::class.java, timeoutMs = 6_000L) {
            device.pressRecentApps()
        }
        assertTrue(
            "RingActivity must be visible on top after Recents (AR01/E03)",
            device.wait(Until.hasObject(By.pkg(pkg).text(ringTitle)), 3_000L),
        )
        assertTrue("Ringer must still be ringing after Recents", Ringer.isRinging)
        assertEquals("Agent PID must stay unchanged across Home/Recents escapes (E18)", pidBefore, Process.myPid())
    }

    /**
     * Catalogue AR06: parent `stop_ring` command stops Ringer and dismisses RingActivity cleanly.
     *
     * Mutant that breaks this test: dropping EXTRA_DISMISS handling in RingActivity.onNewIntent or
     * failing to clear Ringer.isRinging on StopSource.PARENT_COMMAND.
     */
    @Test
    fun parentStopCommandStopsAlarmAndDismissesRingActivity() {
        val ringTitle = targetContext.getString(R.string.ring_title)
        val pkg = targetContext.packageName

        startRingAndAwaitActivity()
        assertTrue(Ringer.isRinging)

        val stopped = Ringer.stop(targetContext, RingPolicy.StopSource.PARENT_COMMAND)
        assertTrue("PARENT_COMMAND must be allowed to stop the ring", stopped)
        assertFalse("Ringer.isRinging must be false after PARENT_COMMAND stop", Ringer.isRinging)
        assertTrue(
            "RingActivity must be dismissed after PARENT_COMMAND stop",
            device.wait(Until.gone(By.pkg(pkg).text(ringTitle)), EscapeTestSupport.DEFAULT_TIMEOUT_MS),
        )
    }
}
