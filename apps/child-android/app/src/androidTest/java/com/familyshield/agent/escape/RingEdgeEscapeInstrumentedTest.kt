package com.familyshield.agent.escape

import android.app.Activity
import android.app.Application
import android.os.Bundle
import android.os.Process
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
import org.junit.Assert.assertSame
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicInteger
import java.util.regex.Pattern

/**
 * #741 slice 3: on-emulator child-escape instrumentation tests for Ring edge cases
 * (catalogue row AR06: duplicate ring idempotency and parent stop_ring while the PIN gate is open).
 *
 * Zero production code changes and zero Thread.sleep calls.
 */
@RunWith(AndroidJUnit4::class)
class RingEdgeEscapeInstrumentedTest {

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
        device.pressHome()
        device.waitForIdle()
    }

    @After
    fun tearDown() {
        Ringer.stop(targetContext, RingPolicy.StopSource.PARENT_COMMAND)
        EscapeTestSupport.clearParentCodeAndGrace(targetContext)
        device.pressHome()
        device.waitForIdle()
    }

    private fun startRingAndAwaitActivity(): RingActivity {
        val ringTitle = targetContext.getString(R.string.ring_title)
        val activity = EscapeTestSupport.awaitActivityResumed(app, RingActivity::class.java) {
            instrumentation.runOnMainSync { Ringer.start(targetContext) }
        }
        assertTrue(
            "RingActivity must be visible after Ringer.start()",
            device.wait(Until.hasObject(By.pkg(targetContext.packageName).text(ringTitle)), EscapeTestSupport.DEFAULT_TIMEOUT_MS),
        )
        return activity
    }

    private fun awaitSpecificInstanceDestroyed(
        target: Activity,
        timeoutMs: Long = EscapeTestSupport.DEFAULT_TIMEOUT_MS,
        trigger: () -> Unit,
    ) {
        val latch = CountDownLatch(1)
        val callbacks = object : Application.ActivityLifecycleCallbacks {
            override fun onActivityCreated(activity: Activity, savedInstanceState: Bundle?) = Unit
            override fun onActivityStarted(activity: Activity) = Unit
            override fun onActivityResumed(activity: Activity) = Unit
            override fun onActivityPaused(activity: Activity) = Unit
            override fun onActivityStopped(activity: Activity) = Unit
            override fun onActivitySaveInstanceState(activity: Activity, outState: Bundle) = Unit
            override fun onActivityDestroyed(activity: Activity) {
                if (activity === target) {
                    latch.countDown()
                }
            }
        }
        app.registerActivityLifecycleCallbacks(callbacks)
        try {
            trigger()
            if (target.isDestroyed) return
            assertTrue(
                "Timed out after ${timeoutMs}ms waiting for exact ${target.javaClass.simpleName} instance to be destroyed",
                latch.await(timeoutMs, TimeUnit.MILLISECONDS),
            )
        } finally {
            app.unregisterActivityLifecycleCallbacks(callbacks)
        }
    }

    /**
     * #741 row AR06 (duplicate ring): delivering a second `ring` while already ringing re-delivers
     * to the exact same RingActivity instance (zero newly created RingActivity instances) with the
     * alarm active, and one parent `stop_ring` destroys that exact instance with nothing left on screen.
     *
     * Mutant that breaks this test: stacking a second RingActivity instance (e.g., removing singleTask
     * and FLAG_ACTIVITY_SINGLE_TOP so a second RingActivity is created/resumed) or stopping Ringer
     * permanently when Ringer.start() is called while already ringing.
     */
    @Test
    fun ar06_secondRingWhileRingingStaysSingleInstanceAndKeepsAlarm() {
        val pidBefore = Process.myPid()
        val pkg = targetContext.packageName
        val ringTitle = targetContext.getString(R.string.ring_title)

        val firstRing = startRingAndAwaitActivity()
        assertTrue("Ringer must be ringing after first start", Ringer.isRinging)

        // Deliver a second ring while already ringing — singleTask + SINGLE_TOP must re-deliver to
        // the exact same instance without creating a second RingActivity.
        val createdOnSecondRing = AtomicInteger(0)
        val creationCounter = object : Application.ActivityLifecycleCallbacks {
            override fun onActivityCreated(activity: Activity, savedInstanceState: Bundle?) {
                if (activity is RingActivity) createdOnSecondRing.incrementAndGet()
            }
            override fun onActivityStarted(activity: Activity) = Unit
            override fun onActivityResumed(activity: Activity) = Unit
            override fun onActivityPaused(activity: Activity) = Unit
            override fun onActivityStopped(activity: Activity) = Unit
            override fun onActivitySaveInstanceState(activity: Activity, outState: Bundle) = Unit
            override fun onActivityDestroyed(activity: Activity) = Unit
        }
        app.registerActivityLifecycleCallbacks(creationCounter)
        val secondRing = try {
            EscapeTestSupport.awaitActivityResumed(app, RingActivity::class.java) {
                instrumentation.runOnMainSync { Ringer.start(targetContext) }
            }
        } finally {
            app.unregisterActivityLifecycleCallbacks(creationCounter)
        }
        device.waitForIdle()

        assertEquals(
            "Duplicate ring must not create a second RingActivity instance (AR06)",
            0,
            createdOnSecondRing.get(),
        )
        assertSame(
            "Duplicate ring must resume the exact same RingActivity instance (AR06)",
            firstRing,
            secondRing,
        )
        assertTrue("Ringer must remain ringing after second start (AR06)", Ringer.isRinging)
        assertFalse("Existing RingActivity must stay alive on duplicate ring", firstRing.isFinishing)
        assertFalse("Existing RingActivity must not be destroyed on duplicate ring", firstRing.isDestroyed)
        val visible = device.wait(Until.hasObject(By.pkg(pkg).text(ringTitle)), 5_000L)
        assertTrue(
            "RingActivity must stay visible after second ring (AR06; currentPkg=${device.currentPackageName})",
            visible,
        )

        // A single parent stop must stop the alarm and destroy the exact original RingActivity instance.
        awaitSpecificInstanceDestroyed(firstRing) {
            instrumentation.runOnMainSync {
                Ringer.stop(targetContext, RingPolicy.StopSource.PARENT_COMMAND)
            }
        }
        assertTrue("Original RingActivity instance must be destroyed after single stop", firstRing.isDestroyed)
        assertFalse("Ringer must stop after single PARENT_COMMAND", Ringer.isRinging)
        assertTrue(
            "RingActivity must be completely gone after stop (no stacked duplicate)",
            device.wait(Until.gone(By.pkg(pkg).text(ringTitle)), 5_000L),
        )
        assertEquals("Agent PID must stay unchanged (E18)", pidBefore, Process.myPid())
    }

    /**
     * #741 row AR06 (`stop_ring` while PIN gate is open): tapping Stop opens TamperGuardActivity
     * over RingActivity; if the parent sends `stop_ring` while the PIN gate is up, the alarm stops
     * immediately and that exact RingActivity instance finishes cleanly without staying stuck on screen.
     *
     * Mutant that breaks this test: ignoring both EXTRA_DISMISS in RingActivity.onNewIntent and
     * the `!Ringer.isRinging` guard in RingActivity.onResume when `stop_ring` arrives while
     * TamperGuardActivity is open, or failing to stop Ringer on PARENT_COMMAND.
     */
    @Test
    fun ar06_parentStopRingWhilePinGateIsOpenDismissesRing() {
        val pidBefore = Process.myPid()
        val pkg = targetContext.packageName
        val ringTitle = targetContext.getString(R.string.ring_title)
        val pinTitle = targetContext.getString(R.string.pin_gate_title)
        val stopLabel = targetContext.getString(R.string.ring_stop)
        val stopPattern = Pattern.compile(Pattern.quote(stopLabel), Pattern.CASE_INSENSITIVE)

        val ringActivity = startRingAndAwaitActivity()

        val guard = EscapeTestSupport.awaitActivityResumed(app, TamperGuardActivity::class.java) {
            val stopBtn = device.wait(Until.findObject(By.pkg(pkg).text(stopPattern)), EscapeTestSupport.DEFAULT_TIMEOUT_MS)
            assertNotNull("Stop ringing button must be present on RingActivity", stopBtn)
            stopBtn.click()
        }
        val pinVisible = device.wait(Until.hasObject(By.pkg(pkg).text(pinTitle)), EscapeTestSupport.DEFAULT_TIMEOUT_MS)
        assertTrue(
            "TamperGuardActivity must be visible over RingActivity " +
                "(AR06; currentPkg=${device.currentPackageName}, finishing=${guard.isFinishing})",
            pinVisible,
        )

        // Parent sends stop_ring while TamperGuardActivity is in front.
        awaitSpecificInstanceDestroyed(ringActivity) {
            instrumentation.runOnMainSync {
                val stopped = Ringer.stop(targetContext, RingPolicy.StopSource.PARENT_COMMAND)
                assertTrue("PARENT_COMMAND stop must succeed while PIN gate is open", stopped)
            }
        }
        assertTrue("Original RingActivity instance must be destroyed on PARENT_COMMAND (AR06)", ringActivity.isDestroyed)
        assertFalse("Ringer must stop immediately on PARENT_COMMAND (AR06)", Ringer.isRinging)

        // Dismiss the PIN gate if it remained open in its own task; RingActivity must never return.
        if (!guard.isFinishing && !guard.isDestroyed) {
            EscapeTestSupport.awaitActivityDestroyed(app, TamperGuardActivity::class.java) {
                device.pressBack()
            }
        }
        assertTrue(
            "RingActivity must not remain on screen after stop_ring while PIN gate was open (AR06)",
            device.wait(Until.gone(By.pkg(pkg).text(ringTitle)), 5_000L),
        )
        assertTrue(
            "TamperGuardActivity must not remain on screen after dismissal (AR06)",
            device.wait(Until.gone(By.pkg(pkg).text(pinTitle)), 5_000L),
        )
        assertFalse("Ringer must remain stopped", Ringer.isRinging)
        assertEquals("Agent PID must stay unchanged (E18)", pidBefore, Process.myPid())
    }
}
