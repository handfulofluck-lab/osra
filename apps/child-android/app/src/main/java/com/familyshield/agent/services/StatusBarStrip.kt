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
 * [close] removes it on an orderly teardown. [StripWindow] says whether it is really gone.
 * The view has no touch handling at all: what lands on it goes nowhere and is neither read nor stored. Main thread only.
 */
internal class StatusBarStrip(
    private val context: Context,
    private val read: (manufacturer: String?, lockResumed: Boolean) -> StatusBarStripState,
) : Application.ActivityLifecycleCallbacks {

    private val main = Handler(Looper.getMainLooper())
    private val windowManager = context.getSystemService(WindowManager::class.java)
    private var lock: Activity? = null
    private var closed = false

    /** The emulator tests make the first removals fail here; nothing in the app writes this. */
    internal var removeView: (View) -> Unit = { windowManager.removeViewImmediate(it) }

    private val window = StripWindow(
        object : StripWindow.Ops<View> {
            override fun add(height: Int): View = View(context).apply {
                importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO_HIDE_DESCENDANTS
            }.also { windowManager.addView(it, params(height)) }

            override fun resize(view: View, height: Int) = windowManager.updateViewLayout(view, params(height))
            override fun remove(view: View) = removeView(view)
            // A window that was only just added has a parent before it counts as attached.
            override fun isAttached(view: View) = view.isAttachedToWindow || view.parent != null
            override fun letTouchesThrough(view: View, height: Int) = windowManager.updateViewLayout(
                view,
                params(height).apply { flags = flags or WindowManager.LayoutParams.FLAG_NOT_TOUCHABLE },
            )
        },
        say = { Log.i(TAG, it) },
    )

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
        if (target == null) window.clear() else window.place(target)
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

    /** Every way out goes through here: a window Android did not remove is tried again, after [close] too. */
    private fun remove() {
        if (!window.clear()) main.postDelayed(recheck, StatusBarStripPolicy.RECHECK_MS)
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
    internal fun boundsForTest(): Rect? = window.view?.let {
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
