package com.familyshield.agent.services

import android.app.Activity
import android.app.Application
import android.os.Bundle
import android.view.ViewTreeObserver
import com.familyshield.agent.commands.LockActivity
import java.util.WeakHashMap

/**
 * #741 AL01 E06: tells [AccessibilityMonitorService] when LockActivity's window loses input focus.
 *
 * The notification shade takes input focus while LockActivity stays the focused app, and SystemUI does not always
 * send the window event the service collapses on, nor does the accessibility window list always mark the shade
 * focused. LockActivity's own focus loss is the one signal this app owns. Registered by the service (same process)
 * so LockActivity itself is unchanged. Main thread only, like the lifecycle and focus callbacks it receives.
 *
 * Codex's review of 81af0379: unregistering from the Application stops lifecycle callbacks, but listeners already
 * attached to a live LockActivity's views would survive the service and call it after its teardown. [close] detaches
 * every one and makes any listener that still fires a no-op.
 */
internal class LockFocusWatcher(
    private val onFocusLost: () -> Unit,
    private val onFocusGained: () -> Unit = {},
) : Application.ActivityLifecycleCallbacks {

    private val listeners = WeakHashMap<Activity, ViewTreeObserver.OnWindowFocusChangeListener>()

    /** True after a LockActivity window lost focus and has not regained it (reset when that activity is destroyed). */
    @Volatile
    var lockUnfocused: Boolean = false
        private set

    private var closed = false

    override fun onActivityResumed(activity: Activity) {
        if (closed || activity !is LockActivity || listeners.containsKey(activity)) return
        val listener = ViewTreeObserver.OnWindowFocusChangeListener { hasFocus -> onLockFocusChanged(hasFocus) }
        runCatching { activity.window.decorView.viewTreeObserver.addOnWindowFocusChangeListener(listener) }
            .onSuccess { listeners[activity] = listener }
    }

    /** A LockActivity window's focus changed. After [close] it does nothing, so a detached service is never called. */
    internal fun onLockFocusChanged(hasFocus: Boolean) {
        if (closed) return
        lockUnfocused = !hasFocus
        if (!hasFocus) onFocusLost() else onFocusGained()
    }

    /** Service teardown: detach every view listener this watcher attached and stop reacting for good. */
    internal fun close() {
        closed = true
        for ((activity, listener) in listeners.entries.toList()) {
            runCatching { activity.window.decorView.viewTreeObserver.removeOnWindowFocusChangeListener(listener) }
        }
        listeners.clear()
        lockUnfocused = false
    }

    override fun onActivityDestroyed(activity: Activity) {
        val listener = listeners.remove(activity) ?: return
        runCatching { activity.window.decorView.viewTreeObserver.removeOnWindowFocusChangeListener(listener) }
        lockUnfocused = false
    }

    override fun onActivityCreated(activity: Activity, savedInstanceState: Bundle?) = Unit
    override fun onActivityStarted(activity: Activity) = Unit
    override fun onActivityPaused(activity: Activity) = Unit
    override fun onActivityStopped(activity: Activity) = Unit
    override fun onActivitySaveInstanceState(activity: Activity, outState: Bundle) = Unit
}
