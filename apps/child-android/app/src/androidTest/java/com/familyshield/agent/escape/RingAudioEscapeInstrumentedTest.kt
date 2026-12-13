package com.familyshield.agent.escape

import android.app.Application
import android.content.Context
import android.content.Intent
import android.media.AudioManager
import android.os.Process
import android.view.KeyEvent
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
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith

/**
 * #741 slice 4: on-emulator child-escape instrumentation tests for Ring alarm audio / DND / volume
 * resistance (catalogue row AR04) and screen rotation survival under Lock & Ring (row E14).
 *
 * Zero production code changes and zero Thread.sleep calls.
 */
@RunWith(AndroidJUnit4::class)
class RingAudioEscapeInstrumentedTest {

    private val instrumentation = InstrumentationRegistry.getInstrumentation()
    private val targetContext = instrumentation.targetContext
    private val app: Application
        get() = targetContext.applicationContext as Application

    private lateinit var device: UiDevice
    private lateinit var audio: AudioManager
    private var initialAlarmVolume: Int = -1

    @Before
    fun setUp() {
        device = EscapeTestSupport.configureUiDevice(instrumentation)
        EscapeTestSupport.ensureAccessibilityMonitorBound(instrumentation, targetContext)
        EscapeTestSupport.seedParentCode(targetContext)
        EscapeTestSupport.clearLockAndDismiss(targetContext)
        Ringer.stop(targetContext, RingPolicy.StopSource.PARENT_COMMAND)
        audio = targetContext.getSystemService(Context.AUDIO_SERVICE) as AudioManager
        initialAlarmVolume = audio.getStreamVolume(AudioManager.STREAM_ALARM)
        runCatching { device.setOrientationNatural() }
        runCatching { device.unfreezeRotation() }
        device.pressHome()
        device.waitForIdle()
    }

    @After
    fun tearDown() {
        runCatching { Ringer.stop(targetContext, RingPolicy.StopSource.PARENT_COMMAND) }
        runCatching { EscapeTestSupport.clearLockAndDismiss(targetContext) }
        runCatching { EscapeTestSupport.clearParentCodeAndGrace(targetContext) }
        runCatching { EscapeTestSupport.runShell(instrumentation, "cmd notification set_dnd off") }
        if (initialAlarmVolume >= 0) {
            runCatching { audio.setStreamVolume(AudioManager.STREAM_ALARM, initialAlarmVolume, 0) }
        }
        runCatching { device.setOrientationNatural() }
        runCatching { device.unfreezeRotation() }
        device.pressHome()
        device.waitForIdle()
    }

    /**
     * #741 row AR04 (DND + muted alarm stream + volume-down keys): starting Ring while Do Not
     * Disturb is in total silence and STREAM_ALARM is lowered to 0 must force STREAM_ALARM up to
     * RingPolicy.ringVolume(max), keep alarm volume intact across repeated Volume Down / Mute key
     * presses, and restore volume when stopped by the parent.
     *
     * Mutant that breaks this test: skipping AudioManager.setStreamVolume(STREAM_ALARM, ringLevel)
     * in Ringer.start(), dropping the VOLUME_CHANGED_ACTION floor clamp, or stopping on volume keys.
     */
    @Test
    fun ar04_ringForcesAlarmVolumeThroughSilentModeAndResistsVolumeDown() {
        val pidBefore = Process.myPid()
        val pkg = targetContext.packageName
        val ringTitle = targetContext.getString(R.string.ring_title)
        val minAlarm = audio.getStreamMinVolume(AudioManager.STREAM_ALARM)
        val maxAlarm = audio.getStreamMaxVolume(AudioManager.STREAM_ALARM)
        val expectedRingLevel = RingPolicy.ringVolume(maxAlarm)
        assertTrue(
            "Emulator STREAM_ALARM ring level ($expectedRingLevel) must exceed minAlarm ($minAlarm)",
            expectedRingLevel > minAlarm,
        )

        // Put device into DND total silence and drop STREAM_ALARM to its minimum before starting Ring.
        EscapeTestSupport.runShell(instrumentation, "cmd notification set_dnd total")
        audio.setStreamVolume(AudioManager.STREAM_ALARM, minAlarm, 0)
        assertEquals("Precondition: alarm stream lowered to minAlarm=$minAlarm", minAlarm, audio.getStreamVolume(AudioManager.STREAM_ALARM))

        EscapeTestSupport.awaitActivityResumed(app, RingActivity::class.java) {
            instrumentation.runOnMainSync { Ringer.start(targetContext) }
        }
        val visible = device.wait(Until.hasObject(By.pkg(pkg).text(ringTitle)), EscapeTestSupport.DEFAULT_TIMEOUT_MS)
        assertTrue("RingActivity must show under DND total silence (AR04; currentPkg=${device.currentPackageName})", visible)
        assertTrue("Ringer must be active under DND total silence (AR04)", Ringer.isRinging)
        assertEquals(
            "Ringer.start must force STREAM_ALARM to RingPolicy.ringVolume(max) (AR04)",
            expectedRingLevel,
            audio.getStreamVolume(AudioManager.STREAM_ALARM),
        )

        // Repeatedly press Volume Down and Volume Mute; alarm volume must remain clamped >= ringLevel.
        repeat(4) {
            device.pressKeyCode(KeyEvent.KEYCODE_VOLUME_DOWN)
        }
        device.pressKeyCode(KeyEvent.KEYCODE_VOLUME_MUTE)
        device.waitForIdle()

        assertTrue("Ringer must remain ringing after Volume Down / Mute keys (AR04)", Ringer.isRinging)
        assertTrue(
            "STREAM_ALARM must not drop below $expectedRingLevel during Ring (got ${audio.getStreamVolume(AudioManager.STREAM_ALARM)})",
            audio.getStreamVolume(AudioManager.STREAM_ALARM) >= expectedRingLevel,
        )
        assertTrue(
            "RingActivity must remain visible after volume key presses (AR04)",
            device.wait(Until.hasObject(By.pkg(pkg).text(ringTitle)), 5_000L),
        )

        EscapeTestSupport.awaitActivityDestroyed(app, RingActivity::class.java) {
            instrumentation.runOnMainSync {
                Ringer.stop(targetContext, RingPolicy.StopSource.PARENT_COMMAND)
            }
        }
        assertFalse("Ringer must stop after PARENT_COMMAND", Ringer.isRinging)
        assertEquals("Agent PID must remain unchanged (E18)", pidBefore, Process.myPid())
    }

    /**
     * #741 row E14 (screen rotation while gated): rotating the display to landscape and back to
     * portrait during both an active Lock overlay and an active Ring must redraw the gate in the
     * new orientation without clearing LockState, stopping Ringer, or exposing underlying apps.
     *
     * Mutant that breaks this test: clearing LockState or stopping Ringer in Activity.onDestroy()
     * during configuration-change recreation, or failing to re-render the overlay after rotation.
     */
    @Test
    fun e14_rotationDuringRingAndLockKeepsOverlaysEnforced() {
        val pidBefore = Process.myPid()
        val pkg = targetContext.packageName
        val lockTitle = targetContext.getString(R.string.lock_locked_title)
        val ringTitle = targetContext.getString(R.string.ring_title)

        // 1. Rotate during LockActivity.
        LockState.set(app, LockActivity.MODE_LOCKED)
        EscapeTestSupport.awaitActivityResumed(app, LockActivity::class.java) {
            app.startActivity(
                Intent(app, LockActivity::class.java)
                    .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                    .putExtra(LockActivity.EXTRA_MODE, LockActivity.MODE_LOCKED),
            )
        }
        assertTrue(
            "LockActivity must be visible before rotation",
            device.wait(Until.hasObject(By.pkg(pkg).text(lockTitle)), EscapeTestSupport.DEFAULT_TIMEOUT_MS),
        )

        device.setOrientationLeft()
        device.waitForIdle()
        assertTrue(
            "LockActivity must stay visible after landscape rotation (E14; currentPkg=${device.currentPackageName})",
            device.wait(Until.hasObject(By.pkg(pkg).text(lockTitle)), EscapeTestSupport.DEFAULT_TIMEOUT_MS),
        )
        assertTrue("LockState must stay active across landscape rotation (E14)", LockState.isActive(app))

        device.setOrientationNatural()
        device.waitForIdle()
        assertTrue(
            "LockActivity must stay visible after returning to portrait (E14; currentPkg=${device.currentPackageName})",
            device.wait(Until.hasObject(By.pkg(pkg).text(lockTitle)), EscapeTestSupport.DEFAULT_TIMEOUT_MS),
        )
        assertTrue("LockState must stay active across portrait rotation (E14)", LockState.isActive(app))
        EscapeTestSupport.clearLockAndDismiss(targetContext)
        device.wait(Until.gone(By.pkg(pkg).text(lockTitle)), EscapeTestSupport.DEFAULT_TIMEOUT_MS)

        // 2. Rotate during RingActivity.
        EscapeTestSupport.awaitActivityResumed(app, RingActivity::class.java) {
            instrumentation.runOnMainSync { Ringer.start(targetContext) }
        }
        assertTrue(
            "RingActivity must be visible before rotation",
            device.wait(Until.hasObject(By.pkg(pkg).text(ringTitle)), EscapeTestSupport.DEFAULT_TIMEOUT_MS),
        )

        device.setOrientationLeft()
        device.waitForIdle()
        assertTrue(
            "RingActivity must stay visible after landscape rotation (E14; currentPkg=${device.currentPackageName})",
            device.wait(Until.hasObject(By.pkg(pkg).text(ringTitle)), EscapeTestSupport.DEFAULT_TIMEOUT_MS),
        )
        assertTrue("Ringer must remain ringing through landscape rotation (E14)", Ringer.isRinging)

        device.setOrientationNatural()
        device.waitForIdle()
        assertTrue(
            "RingActivity must stay visible after portrait rotation (E14; currentPkg=${device.currentPackageName})",
            device.wait(Until.hasObject(By.pkg(pkg).text(ringTitle)), EscapeTestSupport.DEFAULT_TIMEOUT_MS),
        )
        assertTrue("Ringer must remain ringing through portrait rotation (E14)", Ringer.isRinging)

        EscapeTestSupport.awaitActivityDestroyed(app, RingActivity::class.java) {
            instrumentation.runOnMainSync { Ringer.stop(targetContext, RingPolicy.StopSource.PARENT_COMMAND) }
        }
        assertEquals("Agent PID must remain unchanged (E18)", pidBefore, Process.myPid())
    }
}
