package com.familyshield.agent.location

import android.app.KeyguardManager
import android.content.Context
import android.content.Intent
import android.os.SystemClock
import android.util.Log
import com.familyshield.agent.commands.LockActivity
import com.familyshield.agent.commands.Ringer
import com.familyshield.agent.enforcement.LockState
import com.familyshield.agent.security.TamperAlertWorker
import com.familyshield.agent.setup.SetupCompletionStore
import com.familyshield.agent.sos.SosActivity
import java.util.concurrent.CopyOnWriteArraySet

/**
 * Single synchronized coordinator for #1438 location-off detection, immediate parent alerting,
 * full-screen blocking, and automatic lift + recovery alerting when location is turned back on.
 *
 * Both [com.familyshield.agent.services.AccessibilityMonitorService] and
 * [com.familyshield.agent.services.LocationService] listen to `MODE_CHANGED_ACTION` /
 * `PROVIDERS_CHANGED_ACTION` and route through [evaluate] so simultaneous broadcasts collapse onto
 * one state transition and one deduplicated parent alert.
 */
object LocationOffController {
    private const val TAG = "LocationOffController"
    private val lock = Any()
    private val onRestoredListeners = CopyOnWriteArraySet<() -> Unit>()

    fun registerRestoredListener(listener: () -> Unit) {
        onRestoredListeners.add(listener)
    }

    fun unregisterRestoredListener(listener: () -> Unit) {
        onRestoredListeners.remove(listener)
    }

    /**
     * Evaluates the current OS location toggle against persisted [LocationOffState], raises the
     * immediate off/on parent alert on real transitions, and launches or dismisses
     * [LocationOffBlockActivity].
     */
    fun evaluate(
        context: Context,
        paired: Boolean,
        deviceId: String?,
        consentPaused: Boolean,
        locationEnabled: Boolean = LocationOffState.isSystemLocationEnabled(context),
        nowMs: Long = System.currentTimeMillis(),
        launchBlockIfOff: Boolean = true,
    ): LocationOffPolicy.Transition {
        val appContext = context.applicationContext
        SetupCompletionStore.seedUpgradeLatchIfNeeded(appContext, deviceId)
        val setupCompleted = paired && SetupCompletionStore.isCompletedForDevice(appContext, deviceId)

        val transition = synchronized(lock) {
            val previouslyOff = LocationOffState.isActive(appContext)
            val result = LocationOffPolicy.evaluateTransition(
                previouslyOff = previouslyOff,
                locationEnabled = locationEnabled,
                paired = paired,
                setupCompleted = setupCompleted,
                consentPaused = consentPaused,
                nowMs = nowMs,
            )
            when (result) {
                is LocationOffPolicy.Transition.NotActive -> {
                    if (previouslyOff) LocationOffState.clear(appContext)
                }
                is LocationOffPolicy.Transition.TurnedOff -> {
                    LocationOffState.markTurnedOff(appContext, result.eventAtMs)
                }
                is LocationOffPolicy.Transition.TurnedBackOn -> {
                    LocationOffState.markTurnedBackOn(appContext, result.eventAtMs)
                }
                is LocationOffPolicy.Transition.StillOff,
                is LocationOffPolicy.Transition.StillOn,
                -> Unit
            }
            result
        }

        when (transition) {
            is LocationOffPolicy.Transition.TurnedOff -> {
                Log.i(TAG, "system location turned off; alerting parent and raising block (#1438)")
                TamperAlertWorker.enqueueAndPostLocationEventImmediately(
                    context = appContext,
                    type = TamperAlertWorker.TYPE_LOCATION_DISABLED,
                    eventAtMs = transition.eventAtMs,
                )
                if (launchBlockIfOff) {
                    launchBlockScreenIfAllowed(appContext)
                }
            }
            is LocationOffPolicy.Transition.TurnedBackOn -> {
                Log.i(TAG, "system location turned back on; lifting block and alerting parent (#1438)")
                TamperAlertWorker.enqueueAndPostLocationEventImmediately(
                    context = appContext,
                    type = TamperAlertWorker.TYPE_LOCATION_RESTORED,
                    eventAtMs = transition.eventAtMs,
                )
                notifyRestored()
            }
            is LocationOffPolicy.Transition.NotActive -> {
                notifyRestored()
            }
            is LocationOffPolicy.Transition.StillOff,
            is LocationOffPolicy.Transition.StillOn,
            -> Unit
        }
        return transition
    }

    fun launchBlockScreenIfAllowed(context: Context) {
        val appContext = context.applicationContext
        if (LockState.isActive(appContext) || Ringer.isRinging || SosActivity.isOpenOrOpening) return
        if (LockActivity.dialerOpening.remainingMs(SystemClock.elapsedRealtime()) > 0L) return
        showBlockScreen(appContext)
    }

    /**
     * #2030: the SOS page is closing over this block. It goes straight back, so that no other app is in reach in
     * between. [SosActivity] still counts as showing here, so [launchBlockScreenIfAllowed] would do nothing.
     */
    fun returnToBlockScreenAfterSos(context: Context) {
        val appContext = context.applicationContext
        if (!LocationOffState.isActive(appContext) || LocationOffState.isSystemLocationEnabled(appContext)) return
        if (Ringer.isRinging) return
        showBlockScreen(appContext)
    }

    private fun showBlockScreen(appContext: Context) {
        val keyguardLocked = runCatching {
            appContext.getSystemService(KeyguardManager::class.java)?.isKeyguardLocked == true
        }.getOrDefault(false)
        if (keyguardLocked) return
        runCatching {
            appContext.startActivity(
                Intent(appContext, LocationOffBlockActivity::class.java)
                    .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_REORDER_TO_FRONT),
            )
        }.onFailure { Log.w(TAG, "could not launch LocationOffBlockActivity", it) }
    }

    private fun notifyRestored() {
        for (listener in onRestoredListeners) {
            runCatching { listener() }
        }
    }
}
