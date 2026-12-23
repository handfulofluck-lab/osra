package com.familyshield.agent.escape

import android.app.Application
import android.content.Intent
import android.os.SystemClock
import android.util.Log
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import androidx.test.uiautomator.By
import androidx.test.uiautomator.UiDevice
import androidx.test.uiautomator.Until
import com.familyshield.agent.R
import com.familyshield.agent.commands.LockActivity
import com.familyshield.agent.enforcement.LockState
import java.util.regex.Pattern
import org.junit.After
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith

/** Trace branch only, never merged: the emergency button on Lock, tapped again and again, and what is in front afterwards. */
@RunWith(AndroidJUnit4::class)
class EmergencyDialerOverLockTrace {
    private val instrumentation = InstrumentationRegistry.getInstrumentation()
    private val app = instrumentation.targetContext.applicationContext as Application
    private lateinit var device: UiDevice

    @Before
    fun setUp() {
        device = EscapeTestSupport.configureUiDevice(instrumentation)
        EscapeTestSupport.ensureAccessibilityMonitorBound(instrumentation, app)
        EscapeTestSupport.clearLockAndDismiss(app)
    }

    @After
    fun tearDown() {
        EscapeTestSupport.clearLockAndDismiss(app)
        device.pressHome()
    }

    @Test
    fun tapAtOnce() = repeat(5) { round("at once", it, 0L) }

    @Test
    fun tapAfterFiveSeconds() = repeat(5) { round("after 5 s", it, 5_000L) }

    private fun round(name: String, n: Int, restMs: Long) {
        EscapeTestSupport.clearLockAndDismiss(app)
        device.pressHome()
        LockState.set(app, LockActivity.MODE_LOCKED)
        EscapeTestSupport.awaitActivityResumed(app, LockActivity::class.java) {
            app.startActivity(
                Intent(app, LockActivity::class.java)
                    .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                    .putExtra(LockActivity.EXTRA_MODE, LockActivity.MODE_LOCKED),
            )
        }
        SystemClock.sleep(restMs)
        val label = Pattern.compile(Pattern.quote(app.getString(R.string.lock_emergency_call)), Pattern.CASE_INSENSITIVE)
        val button = device.wait(Until.findObject(By.pkg(app.packageName).text(label)), 10_000L)
        button?.click()
        SystemClock.sleep(4_000L)
        Log.i("OsraLockTrace", "DIALER $name $n tapped=${button != null} front after 4 s=${device.currentPackageName}")
    }
}
