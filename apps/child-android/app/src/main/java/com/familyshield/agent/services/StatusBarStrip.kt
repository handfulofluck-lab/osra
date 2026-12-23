package com.familyshield.agent.services

import android.app.Activity
import android.app.Application
import android.content.Context
import android.graphics.PixelFormat
import android.graphics.Rect
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.util.Log
import android.view.Gravity
import android.view.View
import android.view.WindowManager
import androidx.core.view.ViewCompat
import androidx.core.view.WindowInsetsCompat
import com.familyshield.agent.commands.LockActivity
import com.familyshield.agent.security.StatusBarStripPolicy
import com.familyshield.agent.security.StatusBarStripState
import com.familyshield.agent.ui.theme.ChildUxFlags

/**
 * osra-security#161: the strip over the status bar while Lock is in front. [StatusBarStripPolicy] holds every
 * condition; this class only follows LockActivity and applies the answer.
 *
 * It is an accessibility overlay owned by the service, so Android removes it when the service or its process ends;
 * [close] removes it on an orderly teardown. The view has no touch handling at all: what lands on it goes nowhere
 * and is neither read nor stored. Main thread only.
 */
internal class StatusBarStrip(
    private val context: Context,
    private val read: (manufacturer: String?, lockResumed: Boolean) -> StatusBarStripState,
) : Application.ActivityLifecycleCallbacks {

    private val main = Handler(Looper.getMainLooper())
    private val windowManager = context.getSystemService(WindowManager::class.java)
    private var lock: Activity? = null
    private var view: View? = null
    private var height = 0
    private var closed = false

    /** Instrumentation tests run on an emulator that is not a Xiaomi; nothing in the app writes this. */
    internal var manufacturer: String? = Build.MANUFACTURER

    private val recheck = Runnable { refresh() }

    /** Called once the service is connected: Lock may already be in front, and then no callback would tell us. */
    fun start() {
        LockActivity.resumed?.get()?.let(::onActivityResumed)
    }

    override fun onActivityResumed(activity: Activity) {
        if (closed || activity !is LockActivity) return
        lock = activity
        refresh()
    }

    override fun onActivityPaused(activity: Activity) {
        if (activity !== lock) return
        lock = null
        refresh()
    }

    override fun onActivityDestroyed(activity: Activity) = onActivityPaused(activity)

    /** Reads everything again and shows, moves or removes the strip. Does nothing while Lock is not in front. */
    fun refresh() {
        main.removeCallbacks(recheck)
        val activity = lock
        if (closed || activity == null ||
            !StatusBarStripPolicy.mayTrack(ChildUxFlags.xiaomiStatusBarStripEnabled, manufacturer)
        ) {
            remove()
            return
        }
        val show = runCatching { StatusBarStripPolicy.shouldShow(read(manufacturer, true)) }.getOrDefault(false)
        val target = if (show) statusBarHeight(activity) else null
        if (target == null) remove() else place(target)
        main.postDelayed(recheck, StatusBarStripPolicy.RECHECK_MS)
    }

    fun close() {
        closed = true
        lock = null
        main.removeCallbacks(recheck)
        remove()
    }

    private fun statusBarHeight(activity: Activity): Int? = runCatching {
        val insets = ViewCompat.getRootWindowInsets(activity.window.decorView)
        StatusBarStripPolicy.heightPx(
            insetTopPx = insets?.getInsetsIgnoringVisibility(WindowInsetsCompat.Type.statusBars())?.top,
            density = activity.resources.displayMetrics.density,
            inMultiWindow = activity.isInMultiWindowMode,
        )
    }.getOrNull()

    private fun place(target: Int) {
        val wm = windowManager ?: return
        val current = view
        if (current != null && height == target) return
        if (current != null) {
            runCatching { wm.updateViewLayout(current, params(target)) }
                .onSuccess { height = target }
                .onFailure { remove() }
            return
        }
        val strip = View(context).apply {
            importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO_HIDE_DESCENDANTS
        }
        runCatching { wm.addView(strip, params(target)) }
            .onSuccess {
                view = strip
                height = target
                Log.i(TAG, "strip shown")
            }
            .onFailure { Log.w(TAG, "strip: add failed", it) }
    }

    private fun remove() {
        val current = view ?: return
        runCatching { windowManager?.removeViewImmediate(current) }
            .onFailure { Log.w(TAG, "strip: remove failed", it) }
        view = null
        height = 0
        Log.i(TAG, "strip removed")
    }

    private fun params(target: Int) = WindowManager.LayoutParams(
        WindowManager.LayoutParams.MATCH_PARENT,
        target,
        WindowManager.LayoutParams.TYPE_ACCESSIBILITY_OVERLAY,
        // Not focusable, so Lock keeps its focus and every touch below the strip still reaches it.
        WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE or
            WindowManager.LayoutParams.FLAG_LAYOUT_IN_SCREEN or
            WindowManager.LayoutParams.FLAG_LAYOUT_NO_LIMITS,
        PixelFormat.TRANSLUCENT, // the clock and battery stay visible
    ).apply {
        title = WINDOW_TITLE
        gravity = Gravity.TOP or Gravity.LEFT
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            fitInsetsTypes = 0
            layoutInDisplayCutoutMode = WindowManager.LayoutParams.LAYOUT_IN_DISPLAY_CUTOUT_MODE_ALWAYS
        } else if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
            layoutInDisplayCutoutMode = WindowManager.LayoutParams.LAYOUT_IN_DISPLAY_CUTOUT_MODE_SHORT_EDGES
        }
    }

    /** Where the strip is on the screen, or null when there is none; for the emulator tests. */
    internal fun boundsForTest(): Rect? = view?.let {
        val at = IntArray(2)
        it.getLocationOnScreen(at)
        Rect(at[0], at[1], at[0] + it.width, at[1] + it.height)
    }

    override fun onActivityCreated(activity: Activity, savedInstanceState: Bundle?) = Unit
    override fun onActivityStarted(activity: Activity) = Unit
    override fun onActivityStopped(activity: Activity) = Unit
    override fun onActivitySaveInstanceState(activity: Activity, outState: Bundle) = Unit

    internal companion object {
        const val TAG = "OsraStatusBarStrip"
        const val WINDOW_TITLE = "OsraStatusBarStrip"
    }
}
