package com.familyshield.agent.escape

import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.util.Log
import androidx.test.runner.lifecycle.ActivityLifecycleMonitorRegistry
import androidx.test.runner.lifecycle.Stage
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit

/**
 * Android ends an instrumented app that doesn't answer in time without writing its usual report (#741). So this thread
 * asks the main thread every half second. After three seconds without an answer its stack goes to the log, and again
 * every two seconds until it answers. A screen of ours that is resumed but gets no input for three seconds is logged too.
 */
object MainThreadWatch {
    const val TAG = "OsraMainThread"
    private const val ASK_EVERY_MS = 500L
    private const val PATIENCE_MS = 3_000L
    private const val AGAIN_MS = 2_000L
    private var started = false

    /** Only touched on the main thread. */
    private var noFocusSince = 0L
    private var noFocusLogged = false

    @Synchronized
    fun start() {
        if (started) return
        started = true
        Thread(::watch, "main-thread-watch").apply { isDaemon = true }.start()
    }

    private fun watch() {
        val handler = Handler(Looper.getMainLooper())
        Log.i(TAG, "watching")
        while (true) {
            val answered = CountDownLatch(1)
            val asked = SystemClock.elapsedRealtime()
            handler.post {
                answered.countDown()
                runCatching(::lookAtFocus)
            }
            var patience = PATIENCE_MS
            var late = false
            while (!answered.await(patience, TimeUnit.MILLISECONDS)) {
                late = true
                patience = AGAIN_MS
                val main = Looper.getMainLooper().thread
                Log.w(TAG, "no answer for ${SystemClock.elapsedRealtime() - asked} ms, state ${main.state}")
                main.stackTrace.forEach { Log.w(TAG, "    at $it") }
            }
            if (late) Log.w(TAG, "answered after ${SystemClock.elapsedRealtime() - asked} ms")
            SystemClock.sleep(ASK_EVERY_MS)
        }
    }

    private fun lookAtFocus() {
        val resumed = ActivityLifecycleMonitorRegistry.getInstance().getActivitiesInStage(Stage.RESUMED)
        val now = SystemClock.elapsedRealtime()
        if (resumed.isEmpty() || resumed.any { it.hasWindowFocus() }) {
            if (noFocusLogged) Log.w(TAG, "focus is settled after ${now - noFocusSince} ms")
            noFocusSince = 0L
            noFocusLogged = false
            return
        }
        if (noFocusSince == 0L) noFocusSince = now
        if (noFocusLogged || now - noFocusSince < PATIENCE_MS) return
        noFocusLogged = true
        resumed.forEach {
            val view = it.window.decorView
            Log.w(TAG, "resumed without focus: ${it.javaClass.simpleName} attached=${view.isAttachedToWindow} shown=${view.isShown} finishing=${it.isFinishing}")
        }
    }
}
