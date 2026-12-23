package com.familyshield.agent.escape

import android.app.Application
import android.app.UiAutomation
import android.content.Intent
import android.graphics.Rect
import android.media.AudioManager
import android.os.Process
import android.os.SystemClock
import android.util.Log
import androidx.core.view.ViewCompat
import androidx.core.view.WindowInsetsCompat
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import androidx.test.runner.lifecycle.ActivityLifecycleMonitorRegistry
import androidx.test.runner.lifecycle.Stage
import androidx.test.uiautomator.By
import androidx.test.uiautomator.Direction
import androidx.test.uiautomator.UiDevice
import androidx.test.uiautomator.Until
import com.familyshield.agent.R
import com.familyshield.agent.commands.LockActivity
import com.familyshield.agent.commands.RingPolicy
import com.familyshield.agent.commands.Ringer
import com.familyshield.agent.enforcement.LockState
import com.familyshield.agent.security.GuardGateState
import com.familyshield.agent.services.AccessibilityMonitorService
import com.familyshield.agent.services.StatusBarStrip
import com.familyshield.agent.sos.SosActivity
import com.familyshield.agent.ui.theme.ChildUxFlags
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith

/**
 * osra-security#161: the strip over the status bar follows its conditions in the real service. The emulator is not a
 * Xiaomi, so these tests set the maker and the switch themselves. Its effect on a real Xiaomi is not shown here.
 */
@RunWith(AndroidJUnit4::class)
class StatusBarStripInstrumentedTest {
    private val instrumentation = InstrumentationRegistry.getInstrumentation()
    private val context = instrumentation.targetContext
    private val app: Application get() = context.applicationContext as Application
    private lateinit var device: UiDevice
    private lateinit var strip: StatusBarStrip

    @Before
    fun setUp() {
        device = EscapeTestSupport.configureUiDevice(instrumentation)
        EscapeTestSupport.ensureAccessibilityMonitorBound(instrumentation, context)
        EscapeTestSupport.clearLockAndDismiss(context)
        strip = boundStrip()
        turnOn()
    }

    @After
    fun tearDown() {
        ChildUxFlags.xiaomiStatusBarStripEnabled = false
        if (::strip.isInitialized) strip.manufacturer = android.os.Build.MANUFACTURER
        Ringer.stop(context, RingPolicy.StopSource.PARENT_COMMAND)
        GuardGateState.showing = false
        setAudioMode(AudioManager.MODE_NORMAL)
        EscapeTestSupport.clearLockAndDismiss(context)
        device.setOrientationNatural()
        device.unfreezeRotation()
        // The last test switches the service off; leave it on for whoever runs next.
        EscapeTestSupport.ensureAccessibilityMonitorBound(instrumentation, context)
        device.pressHome()
    }

    /** The service says "running" early in its connect callback; one turn of the main thread later it is complete. */
    private fun boundStrip(): StatusBarStrip {
        var found: StatusBarStrip? = null
        instrumentation.runOnMainSync { found = AccessibilityMonitorService.statusBarStripForTest() }
        return checkNotNull(found) { "service not bound" }
    }

    private fun turnOn() {
        ChildUxFlags.xiaomiStatusBarStripEnabled = true
        strip.manufacturer = "Xiaomi"
    }

    private fun lock(): LockActivity {
        LockState.set(app, LockActivity.MODE_LOCKED)
        return EscapeTestSupport.awaitActivityResumed(app, LockActivity::class.java) {
            app.startActivity(
                Intent(app, LockActivity::class.java)
                    .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                    .putExtra(LockActivity.EXTRA_MODE, LockActivity.MODE_LOCKED),
            )
        }
    }

    /** The app itself may not change the audio mode, so this borrows the shell's permission for the one call. */
    private fun setAudioMode(mode: Int) {
        val audio = context.getSystemService(AudioManager::class.java)
        if (audio.mode == mode) return
        val automation = instrumentation.getUiAutomation(UiAutomation.FLAG_DONT_SUPPRESS_ACCESSIBILITY_SERVICES)
        automation.adoptShellPermissionIdentity()
        try {
            audio.mode = mode
        } finally {
            automation.dropShellPermissionIdentity()
        }
        assertEquals("the audio mode must really change, or the call row proves nothing", mode, audio.mode)
    }

    /** Asks Android's window manager, not our own class. */
    private fun windowExists(): Boolean =
        EscapeTestSupport.runShell(instrumentation, "dumpsys window windows").contains(StatusBarStrip.WINDOW_TITLE)

    /**
     * Up counts when it is seen once. When the service raises Lock again, Lock pauses for a moment and the strip goes
     * and comes back with it, so a second look could fall into that gap. Gone needs two looks, so the gap can't pass for it.
     */
    private fun awaitWindow(expected: Boolean, why: String) {
        val deadline = SystemClock.elapsedRealtime() + 5_000L
        do {
            if (windowExists() == expected && (expected || !windowExists())) return
            device.waitForIdle(250L)
        } while (SystemClock.elapsedRealtime() < deadline)
        fail("$why: window up=${!expected}")
    }

    private fun bounds(): Rect? {
        var rect: Rect? = null
        instrumentation.runOnMainSync { rect = strip.boundsForTest() }
        return rect
    }

    /**
     * With the argument `dieWithStrip` the process kills itself while the strip is up;
     * `scripts/check-strip-gone-after-kill.sh` then asks Android whether the window is gone.
     */
    @Test
    fun strip_showsOverLockAndGoesWhenLockEnds() {
        lock()
        awaitWindow(true, "the strip must be up while Lock is in front")
        if (InstrumentationRegistry.getArguments().getString("dieWithStrip") == "true") Process.killProcess(Process.myPid())
        EscapeTestSupport.clearLockAndDismiss(context)
        awaitWindow(false, "the strip must go when Lock ends")
    }

    @Test
    fun strip_neverAppearsWhenOffOrOnAnotherMake() {
        ChildUxFlags.xiaomiStatusBarStripEnabled = false
        lock()
        device.waitForIdle()
        instrumentation.runOnMainSync { strip.refresh() }
        assertEquals("switched off", null, bounds())
        ChildUxFlags.xiaomiStatusBarStripEnabled = true
        strip.manufacturer = "Google"
        instrumentation.runOnMainSync { strip.refresh() }
        assertEquals("not a Xiaomi", null, bounds())
        turnOn()
        instrumentation.runOnMainSync { strip.refresh() }
        assertNotNull("control: the same Lock does get it on a Xiaomi", bounds())
    }

    @Test
    fun strip_goesForRingPinScreenAndCalls() {
        lock()
        awaitWindow(true, "the strip must be up first")
        val vetoes = listOf<Pair<String, (Boolean) -> Unit>>(
            "Ring" to { on ->
                instrumentation.runOnMainSync {
                    if (on) Ringer.start(context) else Ringer.stop(context, RingPolicy.StopSource.PARENT_COMMAND)
                }
            },
            "the PIN screen" to { on -> GuardGateState.showing = on },
            "a call" to { on -> setAudioMode(if (on) AudioManager.MODE_IN_COMMUNICATION else AudioManager.MODE_NORMAL) },
        )
        for ((name, set) in vetoes) {
            val since = SystemClock.elapsedRealtime()
            set(true)
            awaitWindow(false, "the strip must go for $name") // by the service's own re-check, nothing is called here
            // Includes the window query itself, so it is an upper bound.
            Log.i(StatusBarStrip.TAG, "gone for $name within ${SystemClock.elapsedRealtime() - since} ms")
            set(false)
            awaitWindow(true, "and come back after $name")
        }
    }

    @Test
    fun strip_coversOnlyTheStatusBarAndSosStillWorks() {
        val sos = context.getString(R.string.c02_send_sos_row)
        for (landscape in listOf(false, true)) {
            val name = if (landscape) "landscape" else "portrait"
            // Turn the screen with Lock already in front: the home screen may stay in portrait and hold the display.
            lock()
            if (landscape) device.setOrientationLeft() else device.setOrientationNatural()
            val deadline = SystemClock.elapsedRealtime() + 5_000L
            while ((device.displayWidth > device.displayHeight) != landscape && SystemClock.elapsedRealtime() < deadline) {
                device.waitForIdle(250L)
            }
            awaitWindow(true, "strip up in $name")
            device.waitForIdle()
            assertEquals("the screen must really be in $name", landscape, device.displayWidth > device.displayHeight)
            var statusBar = 0
            instrumentation.runOnMainSync {
                // Turning the screen can create LockActivity again, so ask for the one in front now.
                val activity = ActivityLifecycleMonitorRegistry.getInstance()
                    .getActivitiesInStage(Stage.RESUMED).single { it is LockActivity }
                statusBar = ViewCompat.getRootWindowInsets(activity.window.decorView)!!
                    .getInsetsIgnoringVisibility(WindowInsetsCompat.Type.statusBars()).top
            }
            val expected = Rect(0, 0, device.displayWidth, statusBar)
            while (bounds() != expected && SystemClock.elapsedRealtime() < deadline + 2_000L) device.waitForIdle(250L)
            assertEquals(name, expected, bounds())

            val scroll = device.findObject(By.pkg(context.packageName).scrollable(true))
            var button = device.findObject(By.text(sos))
            if (button == null && scroll != null) button = scroll.scrollUntil(Direction.DOWN, Until.findObject(By.text(sos)))
            assertNotNull("SOS on the Lock screen in $name", button)
            assertTrue("the strip must not touch SOS in $name", button!!.visibleBounds.top >= statusBar)
            EscapeTestSupport.awaitActivityResumed(app, SosActivity::class.java) { button.click() }
            awaitWindow(false, "the strip must go for SOS in $name")
            EscapeTestSupport.clearLockAndDismiss(context)
            device.pressHome()
        }
    }

    /** Android refuses the first removals: the window must be known as still there, open to touches, and go later. */
    @Test
    fun strip_thatCannotBeRemovedLetsTouchesThroughAndGoesLater() {
        val really = strip.removeView
        fun refuseFor(ms: Long) {
            val end = SystemClock.elapsedRealtime() + ms
            instrumentation.runOnMainSync {
                strip.removeView = { if (SystemClock.elapsedRealtime() < end) error("refused by the test") else really(it) }
            }
        }
        try {
            lock()
            awaitWindow(true, "the strip must be up first")
            refuseFor(2_500L)
            GuardGateState.showing = true
            val deadline = SystemClock.elapsedRealtime() + 3_000L
            while (!stripWindow().contains("NOT_TOUCHABLE") && SystemClock.elapsedRealtime() < deadline) device.waitForIdle(100L)
            assertTrue("a leftover strip must let touches through: ${stripWindow()}", stripWindow().contains("NOT_TOUCHABLE"))
            awaitWindow(false, "and must go at a later re-check")
            GuardGateState.showing = false
            awaitWindow(true, "one new strip afterwards")
            assertTrue("that takes touches again", !stripWindow().contains("NOT_TOUCHABLE"))

            // The service's own teardown. Nothing calls the strip again, so only its own timer can clean up.
            refuseFor(1_000L)
            instrumentation.runOnMainSync { strip.close() }
            awaitWindow(false, "a strip left over by close must go by itself")
        } finally {
            instrumentation.runOnMainSync { strip.removeView = really }
            // This strip is closed for good; the service starts again with a new one.
            EscapeTestSupport.runShell(instrumentation, "settings delete secure enabled_accessibility_services")
            awaitWindow(false, "nothing is left")
        }
    }

    /** The window manager's own description of the strip, flags included; empty when there is none. */
    private fun stripWindow(): String = EscapeTestSupport.runShell(instrumentation, "dumpsys window windows")
        .split(Regex("""(?=\n\s*Window #)""")).firstOrNull { it.contains(StatusBarStrip.WINDOW_TITLE) }.orEmpty()

    @Test
    fun strip_isGoneWithTheServiceAndBackWhenItRestartsUnderLock() {
        lock()
        awaitWindow(true, "the strip must be up first")
        EscapeTestSupport.runShell(instrumentation, "settings delete secure enabled_accessibility_services")
        awaitWindow(false, "the strip must go with the service")

        // The service comes back while Lock is still in front: the new strip must know that without a new resume.
        EscapeTestSupport.ensureAccessibilityMonitorBound(instrumentation, context)
        strip = boundStrip()
        strip.manufacturer = "Xiaomi"
        instrumentation.runOnMainSync { strip.refresh() }
        awaitWindow(true, "the strip must come back by itself when the service restarts under Lock")
    }
}
