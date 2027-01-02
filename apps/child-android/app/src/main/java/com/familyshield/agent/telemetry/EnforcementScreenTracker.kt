package com.familyshield.agent.telemetry

import java.util.concurrent.ConcurrentHashMap

/**
 * #1554 (Karim, 5 Dec, Flip4): time on OSRA's own enforcement screens never counts toward the daily
 * screen-time limit. Karim's 3 Dec decision: "OSRA's own block and lock screens stay free". Build 1517
 * (#1525) counted every OSRA screen, so a child sitting on "Daily limit reached" used up the extra time
 * the parent had just granted (+33 min in 32 min observed).
 *
 * The window class from accessibility is often stale or a dialog's (the 1499 fail 4 freeze), so this
 * does not guess from it. The activities themselves report resume and pause through one
 * [android.app.Application.ActivityLifecycleCallbacks] in [com.familyshield.agent.FamilyShieldApp].
 */
object EnforcementScreenTracker {

    /** Simple class names of the overlays whose time is free (#284 list plus the location-off block). */
    val FREE_SCREENS: Set<String> = setOf(
        "BlockActivity",
        "AskParentActivity",
        "LockActivity",
        "LocationOffBlockActivity",
        "RingActivity",
        "TamperGuardActivity",
        "TamperGuardTaskActivity",
        "TamperGuardRingActivity",
        "SosActivity",
    )

    /**
     * Resumed free screens, keyed by activity *instance* (identity hash), not by class: when a new
     * BlockActivity replaces an old one, the old instance's late pause/destroy must not untrack the new
     * one (Codex, #1555 review: A pauses, B of the same class resumes, then A's destroy removed B).
     */
    private val resumed = ConcurrentHashMap<Int, String>()

    private fun keyOf(className: String, instance: Any?): Int =
        if (instance != null) System.identityHashCode(instance) else className.hashCode()

    @Volatile private var onFreeScreenShown: ((Long) -> Unit)? = null

    /** [UsageReporter] registers here to close its open interval when a free screen comes up. */
    fun setOnFreeScreenShown(listener: ((Long) -> Unit)?) {
        onFreeScreenShown = listener
    }

    fun isFreeScreen(className: String?): Boolean =
        className?.substringAfterLast('.')?.trim() in FREE_SCREENS

    fun onResumed(className: String?, nowMs: Long = System.currentTimeMillis(), instance: Any? = null) {
        if (!isFreeScreen(className)) return
        val simple = className!!.substringAfterLast('.').trim()
        resumed[keyOf(simple, instance)] = simple
        runCatching { onFreeScreenShown?.invoke(nowMs) }
    }

    /** Pause or destroy of one instance: removes that instance only, never a newer one of the same class. */
    fun onPaused(className: String?, instance: Any? = null) {
        if (!isFreeScreen(className)) return
        resumed.remove(keyOf(className!!.substringAfterLast('.').trim(), instance))
    }

    /** True while any free enforcement screen is resumed in OSRA's process. */
    fun isFreeScreenVisible(): Boolean = resumed.isNotEmpty()

    /** True while any instance of [simpleClassName] (e.g. `"AskParentActivity"`) is resumed. */
    fun isScreenVisible(simpleClassName: String): Boolean =
        resumed.values.any { it == simpleClassName }

    /** Test hook. */
    internal fun reset() {
        resumed.clear()
        onFreeScreenShown = null
    }
}
