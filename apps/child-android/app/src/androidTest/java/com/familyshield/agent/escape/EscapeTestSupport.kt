package com.familyshield.agent.escape

import android.app.Activity
import android.app.Application
import android.app.Instrumentation
import android.app.UiAutomation
import android.content.Context
import android.os.Bundle
import android.view.View
import android.view.ViewGroup
import androidx.test.uiautomator.Configurator
import androidx.test.uiautomator.UiDevice
import com.familyshield.agent.di.WorkerEntryPoint
import com.familyshield.agent.security.TamperState
import com.familyshield.agent.services.AccessibilityMonitorService
import dagger.hilt.android.EntryPointAccessors
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import java.io.BufferedReader
import java.io.InputStreamReader
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicReference

/**
 * Shared deterministic helpers for #741 child-escape instrumentation tests.
 *
 * Every wait is event-driven (UiDevice.wait / ActivityLifecycleCallbacks CountDownLatch /
 * AccessibilityMonitorService.runningState StateFlow) — zero Thread.sleep calls.
 */
internal object EscapeTestSupport {

    const val DEFAULT_TIMEOUT_MS: Long = 10_000L

    /** Synthetic valid six-digit code built dynamically (never a real or literal fixture). */
    fun validTestCode(): String = listOf(2, 4, 6, 8, 1, 3).joinToString("")

    /** Distinct invalid six-digit code that always fails verification against [validTestCode]. */
    fun wrongTestCode(): String = listOf(9, 7, 5, 3, 1, 9).joinToString("")

    /**
     * Configures UiAutomator to keep AccessibilityMonitorService running alongside UiDevice
     * (default UiAutomation flags suppress third-party accessibility services on Android 11+).
     */
    fun configureUiDevice(instrumentation: Instrumentation): UiDevice {
        Configurator.getInstance().uiAutomationFlags =
            UiAutomation.FLAG_DONT_SUPPRESS_ACCESSIBILITY_SERVICES
        instrumentation.getUiAutomation(UiAutomation.FLAG_DONT_SUPPRESS_ACCESSIBILITY_SERVICES)
        return UiDevice.getInstance(instrumentation)
    }

    /** Executes an adb-privileged shell command and drains stdout so execution completes synchronously. */
    fun runShell(instrumentation: Instrumentation, command: String): String {
        val automation = instrumentation.getUiAutomation(
            UiAutomation.FLAG_DONT_SUPPRESS_ACCESSIBILITY_SERVICES,
        )
        val pfd = automation.executeShellCommand(command)
        return pfd.use { descriptor ->
            BufferedReader(InputStreamReader(android.os.ParcelFileDescriptor.AutoCloseInputStream(descriptor)))
                .use { reader -> reader.readText() }
        }
    }

    /**
     * Grants SYSTEM_ALERT_WINDOW, enables AccessibilityMonitorService, wakes/unlocks the emulator
     * screen, and waits on AccessibilityMonitorService.runningState until onServiceConnected runs.
     */
    fun ensureAccessibilityMonitorBound(instrumentation: Instrumentation, targetContext: Context) {
        val pkg = targetContext.packageName
        val serviceComponent = "$pkg/${AccessibilityMonitorService::class.java.name}"
        runShell(instrumentation, "appops set $pkg SYSTEM_ALERT_WINDOW allow")
        runShell(instrumentation, "wm dismiss-keyguard")
        runShell(instrumentation, "input keyevent KEYCODE_WAKEUP")
        runShell(instrumentation, "settings put secure enabled_accessibility_services $serviceComponent")
        runShell(instrumentation, "settings put secure accessibility_enabled 1")

        runBlocking {
            withTimeout(DEFAULT_TIMEOUT_MS) {
                AccessibilityMonitorService.runningState.first { it }
            }
        }
    }

    /** Seeds the parent code in the real Hilt-managed ParentPinStore (which also clears attempt debt). */
    fun seedParentCode(targetContext: Context, code: String = validTestCode()) {
        val app = targetContext.applicationContext
        val store = EntryPointAccessors.fromApplication(app, WorkerEntryPoint::class.java).parentPinStore()
        store.set(code)
        TamperState.grantGrace(app, 0L)
    }

    /** Clears the parent code, persisted wrong-try debt, and grace window. */
    fun clearParentCodeAndGrace(targetContext: Context) {
        val app = targetContext.applicationContext
        val store = EntryPointAccessors.fromApplication(app, WorkerEntryPoint::class.java).parentPinStore()
        store.clear()
        TamperState.grantGrace(app, 0L)
    }

    /**
     * Runs [trigger] and blocks on a CountDownLatch until an Activity of type [activityClass]
     * reaches onActivityResumed. Returns the resumed Activity instance or throws AssertionError.
     */
    fun <T : Activity> awaitActivityResumed(
        app: Application,
        activityClass: Class<T>,
        timeoutMs: Long = DEFAULT_TIMEOUT_MS,
        trigger: () -> Unit,
    ): T {
        val latch = CountDownLatch(1)
        val captured = AtomicReference<T?>(null)
        val callbacks = object : SimpleActivityLifecycleCallbacks() {
            override fun onActivityResumed(activity: Activity) {
                if (activityClass.isInstance(activity)) {
                    captured.set(activityClass.cast(activity))
                    latch.countDown()
                }
            }
        }
        app.registerActivityLifecycleCallbacks(callbacks)
        return try {
            trigger()
            val resumed = latch.await(timeoutMs, TimeUnit.MILLISECONDS)
            val result = captured.get()
            if (!resumed || result == null) {
                throw AssertionError(
                    "Timed out after ${timeoutMs}ms waiting for ${activityClass.simpleName} to resume",
                )
            }
            result
        } finally {
            app.unregisterActivityLifecycleCallbacks(callbacks)
        }
    }

    /**
     * Runs [trigger] and blocks on a CountDownLatch until an Activity of type [activityClass]
     * reaches onActivityDestroyed. Throws AssertionError on timeout.
     */
    fun <T : Activity> awaitActivityDestroyed(
        app: Application,
        activityClass: Class<T>,
        timeoutMs: Long = DEFAULT_TIMEOUT_MS,
        trigger: () -> Unit,
    ) {
        val latch = CountDownLatch(1)
        val callbacks = object : SimpleActivityLifecycleCallbacks() {
            override fun onActivityDestroyed(activity: Activity) {
                if (activityClass.isInstance(activity)) {
                    latch.countDown()
                }
            }
        }
        app.registerActivityLifecycleCallbacks(callbacks)
        try {
            trigger()
            if (!latch.await(timeoutMs, TimeUnit.MILLISECONDS)) {
                throw AssertionError(
                    "Timed out after ${timeoutMs}ms waiting for ${activityClass.simpleName} to be destroyed",
                )
            }
        } finally {
            app.unregisterActivityLifecycleCallbacks(callbacks)
        }
    }

    /** Collects all views of type [viewClass] in pre-order traversal of [root]. */
    fun <T : View> findViews(root: View, viewClass: Class<T>): List<T> {
        val out = mutableListOf<T>()
        fun walk(v: View) {
            if (viewClass.isInstance(v)) out.add(viewClass.cast(v)!!)
            if (v is ViewGroup) {
                for (i in 0 until v.childCount) walk(v.getChildAt(i))
            }
        }
        walk(root)
        return out
    }
}

private open class SimpleActivityLifecycleCallbacks : Application.ActivityLifecycleCallbacks {
    override fun onActivityCreated(activity: Activity, savedInstanceState: Bundle?) = Unit
    override fun onActivityStarted(activity: Activity) = Unit
    override fun onActivityResumed(activity: Activity) = Unit
    override fun onActivityPaused(activity: Activity) = Unit
    override fun onActivityStopped(activity: Activity) = Unit
    override fun onActivitySaveInstanceState(activity: Activity, outState: Bundle) = Unit
    override fun onActivityDestroyed(activity: Activity) = Unit
}
