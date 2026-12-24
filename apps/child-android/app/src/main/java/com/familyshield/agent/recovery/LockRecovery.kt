package com.familyshield.agent.recovery

import android.content.Context
import android.content.Intent
import android.media.AudioManager
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.provider.Settings
import android.telecom.TelecomManager
import android.util.Log
import com.familyshield.agent.commands.LockActivity
import com.familyshield.agent.commands.Ringer
import com.familyshield.agent.di.WorkerEntryPoint
import com.familyshield.agent.enforcement.CallAudioMode
import com.familyshield.agent.enforcement.IncomingRingWindow
import com.familyshield.agent.enforcement.LockEnforcementPolicy
import com.familyshield.agent.enforcement.LockState
import com.familyshield.agent.security.GuardGateState
import com.familyshield.agent.services.AccessibilityMonitorService
import com.familyshield.agent.sos.SosActivity
import dagger.hilt.android.EntryPointAccessors

/** What background recovery does about a lock in force. The exceptions are the ones the accessibility service has. */
object LockRecoveryPolicy {

    /** How soon a lock that was held back is looked at again. */
    const val RECHECK_MS: Long = 30_000L

    /**
     * How long the emergency dialer opened from Lock keeps Lock away when our service, which would see the dialer
     * in front, is not running. A call that has started keeps it away for as long as it runs.
     */
    const val EMERGENCY_DIALER_MS: Long = 5L * 60L * 1000L

    data class State(
        val lockActive: Boolean,
        val lockShowing: Boolean,
        val sosOpen: Boolean,
        val serviceRunning: Boolean,
        val pinShowing: Boolean,
        val ringing: Boolean,
        val callRunning: Boolean,
        val sinceEmergencyDialerMs: Long?,
        val dialerOpening: Boolean = false,
    )

    enum class Action {
        /** No lock in force, or Lock is already up: starting it again would only disturb it. */
        NOTHING,

        /** The service sees what is in front and decides with its own rules. */
        ASK_SERVICE,

        /** Something Lock must not cover is open. Look again in [RECHECK_MS]. */
        WAIT,
        START,
    }

    /**
     * Whether a Lock command waits: SOS, the emergency dialer Lock opened, or a call. The app can't tell an emergency
     * call from another one, so every call counts. The PIN screen and a ring don't hold a parent's command back.
     */
    fun holdsCommand(state: State): Boolean =
        state.sosOpen || state.callRunning || state.dialerOpening || state.emergencyDialerOpen()

    private fun State.emergencyDialerOpen() =
        sinceEmergencyDialerMs != null && sinceEmergencyDialerMs in 0 until EMERGENCY_DIALER_MS

    fun decide(state: State): Action = when {
        !state.lockActive || state.lockShowing -> Action.NOTHING
        state.sosOpen || state.dialerOpening -> Action.WAIT
        state.serviceRunning -> Action.ASK_SERVICE
        state.pinShowing || state.ringing || state.callRunning -> Action.WAIT
        state.emergencyDialerOpen() -> Action.WAIT
        else -> Action.START
    }
}

/** Raises Lock from the background: work ticks, revival, app start and boot. */
object LockRecovery {

    private const val TAG = "LockRecovery"
    private val main by lazy { Handler(Looper.getMainLooper()) }
    private var recheck: Runnable? = null

    /** Decides on the main thread, where our own screens open and close, so none can open between the look and the start. */
    fun check(context: Context) {
        val app = context.applicationContext
        main.post { checkNow(app) }
    }

    /** Whether a Lock command has to wait now. Asked on the main thread, for the same reason. */
    fun holdsCommand(context: Context): Boolean = LockRecoveryPolicy.holdsCommand(read(context))

    private fun checkNow(context: Context) {
        recheck?.let(main::removeCallbacks)
        recheck = null
        val action = LockRecoveryPolicy.decide(read(context))
        Log.i(TAG, "lock recovery: $action")
        when (action) {
            LockRecoveryPolicy.Action.NOTHING -> Unit
            LockRecoveryPolicy.Action.ASK_SERVICE -> AccessibilityMonitorService.requestLockCheck()
            LockRecoveryPolicy.Action.WAIT ->
                recheck = Runnable { if (!consentPaused(context)) checkNow(context) }
                    .also { main.postDelayed(it, LockRecoveryPolicy.RECHECK_MS) }
            LockRecoveryPolicy.Action.START -> start(context)
        }
    }

    /** Protection can be paused while a lock is held back; then it is not raised. */
    private fun consentPaused(context: Context): Boolean = runCatching {
        EntryPointAccessors.fromApplication(context, WorkerEntryPoint::class.java).consentState().isPaused()
    }.getOrDefault(false)

    private fun read(context: Context) = LockRecoveryPolicy.State(
        lockActive = LockEnforcementPolicy.isLockingMode(LockState.mode(context)),
        lockShowing = LockActivity.isShowing,
        sosOpen = SosActivity.isOpenOrOpening || SosActivity.isCounting,
        serviceRunning = AccessibilityMonitorService.isRunning,
        pinShowing = GuardGateState.showing,
        ringing = Ringer.isRinging || phoneRinging(context),
        callRunning = callRunning(context),
        sinceEmergencyDialerMs = LockActivity.emergencyDialerOpenedAtMs?.let { SystemClock.elapsedRealtime() - it },
        dialerOpening = LockActivity.dialerOpening.remainingMs(SystemClock.elapsedRealtime()) > 0L,
    )

    /** The service's own rule: the audio mode of a ring counts only when a real phone call is known to own it. */
    private fun phoneRinging(context: Context): Boolean {
        val mode = when (audioMode(context)) {
            AudioManager.MODE_NORMAL -> CallAudioMode.NORMAL
            AudioManager.MODE_RINGTONE -> CallAudioMode.RINGTONE
            else -> CallAudioMode.OTHER
        }
        return IncomingRingWindow.isSharedRinging(mode = mode, nowMs = SystemClock.elapsedRealtime())
    }

    private fun audioMode(context: Context): Int? =
        runCatching { context.getSystemService(AudioManager::class.java)?.mode }.getOrNull()

    /** Telecom needs a permission the parent may not have given; the audio mode needs none. A ring tone is no call. */
    private fun callRunning(context: Context): Boolean {
        val inCall = runCatching { context.getSystemService(TelecomManager::class.java)?.isInCall == true }.getOrDefault(false)
        return inCall || audioMode(context) == AudioManager.MODE_IN_CALL
    }

    private fun start(context: Context) {
        // Android 10+ drops a background activity launch without the overlay app-op or a bound accessibility
        // service. The service is not running here, so the app-op is what is left.
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q && !Settings.canDrawOverlays(context)) {
            Log.w(TAG, "lock screen not shown: no overlay app-op and no bound accessibility service")
            return
        }
        runCatching {
            context.startActivity(
                Intent(context, LockActivity::class.java)
                    .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_REORDER_TO_FRONT)
                    .putExtra(LockActivity.EXTRA_MODE, LockState.mode(context)),
            )
        }.onFailure { Log.w(TAG, "lock screen not shown", it) }
    }
}
