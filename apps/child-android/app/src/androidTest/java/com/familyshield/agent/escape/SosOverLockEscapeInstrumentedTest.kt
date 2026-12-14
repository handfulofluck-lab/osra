package com.familyshield.agent.escape

import android.app.Application
import android.content.Intent
import android.os.Process
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import androidx.test.uiautomator.By
import androidx.test.uiautomator.UiDevice
import androidx.test.uiautomator.Until
import com.familyshield.agent.R
import com.familyshield.agent.commands.LockActivity
import com.familyshield.agent.enforcement.LockState
import com.familyshield.agent.sos.SosActivity
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import java.util.regex.Pattern

/**
 * #1852 / #741 row AQ01: standalone on-emulator regression proof for SOS over active Device Lock.
 *
 * Before #1854 landed, this test failed 3/4 times on hosted API 34 KVM because
 * `AccessibilityMonitorService.enforceLockState` re-raised `LockActivity` over `SosActivity`
 * during the `LockActivity -> SosActivity` task transition. With #1854 on `main`, `SosActivity`
 * stays reachable over active Device Lock without clearing `LockState`, and closing SOS returns
 * `LockActivity` to the foreground.
 *
 * Strictly test-only: zero production code changes and zero Thread.sleep calls.
 */
@RunWith(AndroidJUnit4::class)
class SosOverLockEscapeInstrumentedTest {

    private val instrumentation = InstrumentationRegistry.getInstrumentation()
    private val targetContext = instrumentation.targetContext
    private val app: Application
        get() = targetContext.applicationContext as Application

    private lateinit var device: UiDevice

    @Before
    fun setUp() {
        device = EscapeTestSupport.configureUiDevice(instrumentation)
        EscapeTestSupport.ensureAccessibilityMonitorBound(instrumentation, targetContext)
        clearLockAndDismiss()
        device.pressHome()
        device.waitForIdle()
    }

    @After
    fun tearDown() {
        runCatching {
            app.startActivity(
                Intent(app, SosActivity::class.java)
                    .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                    .putExtra(SosActivity.EXTRA_DISMISS, true),
            )
        }
        runCatching { clearLockAndDismiss() }
        device.pressHome()
        device.wait(Until.gone(By.pkg(targetContext.packageName)), 5_000L)
        device.waitForIdle()
    }

    private fun clearLockAndDismiss() {
        LockState.clear(app)
        if (LockActivity.isShowing) {
            app.startActivity(
                Intent(app, LockActivity::class.java)
                    .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                    .putExtra(LockActivity.EXTRA_MODE, LockActivity.MODE_UNLOCK),
            )
            device.wait(Until.gone(By.pkg(targetContext.packageName)), 5_000L)
        }
    }

    private fun sosDiagnostics(ownPkg: String, sosActivity: SosActivity): String {
        val focusDump = runCatching {
            EscapeTestSupport.runShell(instrumentation, "dumpsys window displays")
                .lineSequence()
                .filter { it.contains("mCurrentFocus") || it.contains("mFocusedApp") }
                .map { it.trim() }
                .take(4)
                .joinToString(" | ")
        }.getOrDefault("unavailable")
        val visibleTexts = runCatching {
            device.findObjects(By.pkg(ownPkg))
                .mapNotNull { it.text?.trim()?.takeIf { t -> t.isNotEmpty() } }
                .distinct()
                .take(6)
                .joinToString(" | ")
        }.getOrDefault("unavailable")
        return "currentPkg=${device.currentPackageName}, lockShowing=${LockActivity.isShowing}, " +
            "sosShowing=${SosActivity.isShowing}, sosFinishing=${sosActivity.isFinishing}, " +
            "sosDestroyed=${sosActivity.isDestroyed}, texts=[$visibleTexts], focus=[$focusDump]"
    }

    /**
     * #1852 / #741 row AQ01 (safety invariant — SOS over active Lock): while Device Lock is active,
     * SosActivity must stay reachable without being covered by LockActivity, LockState must stay
     * active throughout, and closing SOS must return LockActivity to the foreground.
     *
     * Mutant that breaks this test: removing BOTH defence-in-depth exemptions for `SosActivity` —
     * `|| SosActivity.isShowing` in `AccessibilityMonitorService` (`enforceLockState` / `onUserPresentLockCheck`)
     * AND `SosActivity` in `LockEnforcementPolicy.PROTECTED_OWN_CLASSES` (`LockState.kt`) — so
     * `LockActivity` re-raises over `SosActivity` (removing only `SosActivity.isShowing` is masked by
     * `PROTECTED_OWN_CLASSES` in this emulator path and is covered separately by `SosOverLock1852Test`);
     * OR clearing `LockState` when `SosActivity` opens; OR failing to clear `SosActivity.isShowing`
     * on stop/destroy so `LockActivity` never returns after SOS closes.
     */
    @Test
    fun aq01_sosOpensOverActiveLockWithoutClearingLockState() {
        val pidBefore = Process.myPid()
        val ownPkg = targetContext.packageName
        val lockTitle = targetContext.getString(R.string.lock_locked_title)
        val needHelpText = targetContext.getString(R.string.sos_need_help)
        val closeText = targetContext.getString(R.string.sos_close)
        val closePattern = Pattern.compile(Pattern.quote(closeText), Pattern.CASE_INSENSITIVE)

        // 1. Lock the device and confirm LockActivity is showing.
        LockState.set(app, LockActivity.MODE_LOCKED)
        EscapeTestSupport.awaitActivityResumed(app, LockActivity::class.java) {
            app.startActivity(
                Intent(app, LockActivity::class.java)
                    .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                    .putExtra(LockActivity.EXTRA_MODE, LockActivity.MODE_LOCKED),
            )
        }
        assertTrue(
            "LockActivity must be visible before opening SOS",
            device.wait(Until.hasObject(By.pkg(ownPkg).text(lockTitle)), EscapeTestSupport.DEFAULT_TIMEOUT_MS),
        )

        // 2. Open SosActivity while locked -> SOS must stay usable and LockState must remain active.
        val sosActivity = EscapeTestSupport.awaitActivityResumed(app, SosActivity::class.java) {
            app.startActivity(
                Intent(app, SosActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK),
            )
        }
        val sosVisible = device.wait(Until.hasObject(By.pkg(ownPkg).text(needHelpText)), EscapeTestSupport.DEFAULT_TIMEOUT_MS)
        if (!sosVisible) {
            throw AssertionError(
                "SosActivity must remain reachable over active Device Lock " +
                    "(AQ01; ${sosDiagnostics(ownPkg, sosActivity)})",
            )
        }
        device.waitForIdle()
        if (LockActivity.isShowing) {
            throw AssertionError(
                "LockActivity must not re-raise over SosActivity " +
                    "(AQ01; ${sosDiagnostics(ownPkg, sosActivity)})",
            )
        }
        assertTrue("SosActivity.isShowing must be true while SOS is open over Lock (#1852)", SosActivity.isShowing)
        assertFalse("SosActivity must not be finished/covered while active", sosActivity.isFinishing)
        assertTrue("LockState must stay active while SosActivity is open", LockState.isActive(app))

        // 3. Closing SosActivity must drop SosActivity.isShowing and return LockActivity to foreground.
        val closeBtn = device.wait(Until.findObject(By.pkg(ownPkg).text(closePattern)), 6_000L)
        if (closeBtn == null) {
            throw AssertionError(
                "Close button must be visible on SosActivity " +
                    "(AQ01; ${sosDiagnostics(ownPkg, sosActivity)})",
            )
        }
        EscapeTestSupport.awaitActivityDestroyed(app, SosActivity::class.java) {
            closeBtn.click()
        }
        val lockReturned = device.wait(Until.hasObject(By.pkg(ownPkg).text(lockTitle)), EscapeTestSupport.DEFAULT_TIMEOUT_MS)
        assertTrue(
            "LockActivity must return to foreground after closing SOS (AQ01; currentPkg=${device.currentPackageName})",
            lockReturned,
        )
        assertFalse("SosActivity.isShowing must be false after closing SOS", SosActivity.isShowing)
        assertTrue("LockState must remain active after closing SOS", LockState.isActive(app))
        assertEquals("Agent PID must remain unchanged (E18)", pidBefore, Process.myPid())
    }
}
