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
        "SosActivity",
    )

    private val resumed = ConcurrentHashMap.newKeySet<String>()

    @Volatile private var onFreeScreenShown: ((Long) -> Unit)? = null

    /** [UsageReporter] registers here to close its open interval when a free screen comes up. */
    fun setOnFreeScreenShown(listener: ((Long) -> Unit)?) {
        onFreeScreenShown = listener
    }

    fun isFreeScreen(className: String?): Boolean =
        className?.substringAfterLast('.')?.trim() in FREE_SCREENS

    fun onResumed(className: String?, nowMs: Long = System.currentTimeMillis()) {
        if (!isFreeScreen(className)) return
        resumed += className!!.substringAfterLast('.').trim()
        runCatching { onFreeScreenShown?.invoke(nowMs) }
    }

    fun onPaused(className: String?) {
        if (isFreeScreen(className)) resumed -= className!!.substringAfterLast('.').trim()
    }

    /** True while any free enforcement screen is resumed in OSRA's process. */
    fun isFreeScreenVisible(): Boolean = resumed.isNotEmpty()

    /** Test hook. */
    internal fun reset() {
        resumed.clear()
        onFreeScreenShown = null
    }
}
