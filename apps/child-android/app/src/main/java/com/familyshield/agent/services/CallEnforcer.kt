package com.familyshield.agent.services

import android.accessibilityservice.AccessibilityService
import android.app.Notification
import android.app.PendingIntent
import android.graphics.Color
import android.graphics.PixelFormat
import android.media.AudioManager
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.util.Log
import android.view.Gravity
import android.view.View
import android.view.WindowManager
import android.view.accessibility.AccessibilityEvent
import com.familyshield.agent.BuildConfig
import com.familyshield.agent.enforcement.BypassAlertFloor
import com.familyshield.agent.enforcement.CallAction
import com.familyshield.agent.enforcement.CallAudioMode
import com.familyshield.agent.enforcement.CallBlockPolicy
import com.familyshield.agent.enforcement.CallNotice
import com.familyshield.agent.enforcement.CallParcel
import com.familyshield.agent.enforcement.EssentialPackages
import com.familyshield.agent.enforcement.IncomingRingWindow
import com.familyshield.agent.security.TamperAlertWorker

/**
 * Issue #444: the Android side of [CallBlockPolicy]. It reads call notifications from accessibility
 * events, follows the audio mode, keeps the blocked apps' `CallStyle` decline and hang-up intents, and
 * carries out what the policy decides. All decisions are in the policy; this class only translates.
 *
 * What is read from another app's notification: its category, whether it is ongoing, `when`, and the
 * three `CallStyle` intent extras. Never its title, text or people (#446 confirmed the extras suffice).
 * No NotificationListener: the Play build keeps that Full-only, and these events need none.
 */
class CallEnforcer(
    private val service: AccessibilityService,
    private val isBlocked: (String) -> Boolean,
    private val isEssential: (String) -> Boolean,
    floor: BypassAlertFloor,
) {
    internal class Coordinator(
        private val ownPackage: String,
        private val isBlocked: (String) -> Boolean,
        private val isEssential: (String) -> Boolean,
        floor: BypassAlertFloor = BypassAlertFloor(),
        private val defaultDialerProvider: () -> String?,
        private val modeProvider: () -> CallAudioMode,
        private val clock: () -> Long = System::currentTimeMillis,
        private val elapsedClock: () -> Long = clock,
    ) {
        internal val policy = CallBlockPolicy(floor = floor)

        fun onAudioMode(
            mode: CallAudioMode,
            nowMs: Long = clock(),
            nowElapsedMs: Long = elapsedClock(),
        ): List<CallAction> {
            val actions = policy.onAudioMode(mode, isBlocked, nowMs, isEssential)
            if (mode != CallAudioMode.NORMAL) IncomingRingWindow.clearSharedWindow(nowElapsedMs)
            return actions
        }

        fun onNotification(
            pkg: String,
            parcel: CallParcel?,
            isMissedCall: Boolean = false,
            nowMs: Long = clock(),
            nowElapsedMs: Long = elapsedClock(),
        ): List<CallAction> {
            if (pkg.isEmpty() || pkg == ownPackage) return emptyList()
            val mode = modeProvider()
            val preActions = policy.onAudioMode(mode, isBlocked, nowMs, isEssential)
            if (mode != CallAudioMode.NORMAL) IncomingRingWindow.clearSharedWindow(nowElapsedMs)
            if (parcel != null || isMissedCall) {
                IncomingRingWindow.recordPostedNotice(
                    pkg = pkg,
                    key = null,
                    isCall = parcel?.isCall == true,
                    isMissedCall = isMissedCall,
                    hasDecline = parcel?.hasDecline == true,
                    hasHangUp = parcel?.hasHangUp == true,
                    mode = mode,
                    nowMs = nowElapsedMs,
                    fromTrustedSource = IncomingRingWindow.fromTrustedSource(
                        pkg = pkg,
                        defaultDialer = defaultDialerProvider(),
                        platformInCallUi = EssentialPackages.inCallUi,
                    ),
                )
            }
            val postActions = policy.onNotification(CallNotice(pkg, parcel), isBlocked, isEssential, nowMs)
            return if (preActions.isEmpty()) postActions else preActions + postActions
        }

        fun isRinging(nowElapsedMs: Long = elapsedClock()): Boolean {
            val ringOwner = policy.currentRingOwner
            val trustedOwner = ringOwner != null &&
                !policy.blockedRingActive &&
                IncomingRingWindow.fromTrustedSource(
                    pkg = ringOwner,
                    defaultDialer = defaultDialerProvider(),
                    platformInCallUi = EssentialPackages.inCallUi,
                )
            return IncomingRingWindow.isSharedRinging(
                mode = modeProvider(),
                nowMs = nowElapsedMs,
                blockedRingActive = policy.blockedRingActive,
                trustedRingOwner = trustedOwner,
            )
        }
    }

    private val audio = service.getSystemService(AudioManager::class.java)
    private val main = Handler(Looper.getMainLooper())
    private val declineIntents = HashMap<String, PendingIntent>()
    private val hangUpIntents = HashMap<String, PendingIntent>()
    private var cover: View? = null
    private var ticking = false

    internal val coordinator = Coordinator(
        ownPackage = service.packageName,
        isBlocked = isBlocked,
        isEssential = isEssential,
        floor = floor,
        defaultDialerProvider = ::defaultDialerPackage,
        modeProvider = ::currentMode,
        clock = ::now,
        elapsedClock = ::nowElapsed,
    )

    private val policy: CallBlockPolicy get() = coordinator.policy

    private val modeListener: Any? = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
        AudioManager.OnModeChangedListener { mode ->
            apply(coordinator.onAudioMode(map(mode), now(), nowElapsed()))
        }
    } else {
        null
    }

    private val tick = object : Runnable {
        override fun run() {
            val current = currentMode()
            apply(coordinator.onAudioMode(current, now(), nowElapsed()))
            if (policy.coverShown || current != CallAudioMode.NORMAL) {
                main.postDelayed(this, TICK_MS)
            } else {
                ticking = false
            }
        }
    }

    fun onConnected() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            runCatching { audio?.addOnModeChangedListener(service.mainExecutor, modeListener as AudioManager.OnModeChangedListener) }
        }
    }

    fun onDestroy() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            runCatching { audio?.removeOnModeChangedListener(modeListener as AudioManager.OnModeChangedListener) }
        }
        main.removeCallbacks(tick)
        removeCover()
    }

    /** A `TYPE_NOTIFICATION_STATE_CHANGED` event. */
    fun onNotification(event: AccessibilityEvent) {
        val pkg = event.packageName?.toString() ?: return
        // Our own foreground-service notifications are neither a ring nor an allowed app's post.
        if (pkg == service.packageName) return
        val notification = runCatching { event.parcelableData as? Notification }.getOrNull()
        val parcel = notification?.let { n ->
            val extras = n.extras
            val decline = extras?.parcelable(EXTRA_DECLINE)
            val hangUp = extras?.parcelable(EXTRA_HANG_UP)
            if (decline != null) declineIntents[pkg] = decline
            if (hangUp != null) hangUpIntents[pkg] = hangUp
            CallParcel(
                isCall = n.category == Notification.CATEGORY_CALL,
                hasDecline = decline != null,
                hasHangUp = hangUp != null,
                ongoing = n.flags and Notification.FLAG_ONGOING_EVENT != 0,
                postedAt = n.`when`,
            )
        }
        val isMissedCall = notification?.category == Notification.CATEGORY_MISSED_CALL
        apply(
            coordinator.onNotification(
                pkg = pkg,
                parcel = parcel,
                isMissedCall = isMissedCall,
                nowMs = now(),
                nowElapsedMs = nowElapsed(),
            ),
        )
    }

    /**
     * Any other event: below API 31 this is the only source of the audio mode. From 31 the mode listener
     * and the tick cover it, so the binder read is skipped on the window-content hot path (#449 review).
     */
    fun onEvent() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.S) apply(coordinator.onAudioMode(currentMode(), now(), nowElapsed()))
    }

    private fun apply(actions: List<CallAction>) {
        for (action in actions) {
            when (action) {
                is CallAction.Decline -> send(declineIntents[action.pkg], "decline", action.pkg)
                is CallAction.HangUp -> send(hangUpIntents[action.pkg], "hang-up", action.pkg)
                CallAction.ShowRingCover -> showCover()
                CallAction.RemoveRingCover -> removeCover()
                is CallAction.ReportCall -> {
                    Log.w(
                        TAG,
                        if (BuildConfig.DEBUG) {
                            "blocked call by ${action.pkg} still up after the hang-up; telling the parent (#444)"
                        } else {
                            "blocked call still up after the hang-up; telling the parent (#444)"
                        },
                    )
                    TamperAlertWorker.enqueueAndPostImmediately(
                        service,
                        TamperAlertWorker.TYPE_BLOCK_BYPASS,
                        eventAtMs = action.callStartMs,
                        app = action.pkg,
                        layout = "call",
                    )
                }
            }
        }
        if (!ticking && (policy.coverShown || currentMode() != CallAudioMode.NORMAL)) {
            ticking = true
            main.postDelayed(tick, TICK_MS)
        }
    }

    private fun send(intent: PendingIntent?, what: String, pkg: String) {
        if (intent == null) {
            Log.w(
                TAG,
                if (BuildConfig.DEBUG) "$what for $pkg: no intent cached" else "$what for blocked call: no intent cached",
            )
            return
        }
        runCatching { intent.send() }
            .onSuccess {
                Log.i(
                    TAG,
                    if (BuildConfig.DEBUG) "$what sent for blocked $pkg (#444)" else "$what sent for blocked call (#444)",
                )
            }
            .onFailure {
                Log.w(
                    TAG,
                    if (BuildConfig.DEBUG) {
                        "$what for $pkg failed: ${it.javaClass.simpleName}"
                    } else {
                        "$what for blocked call failed: ${it.javaClass.simpleName}"
                    },
                )
            }
    }

    private fun showCover() {
        if (cover != null) return
        val wm = service.getSystemService(WindowManager::class.java) ?: return
        val view = View(service).apply { setBackgroundColor(Color.BLACK) }
        val params = WindowManager.LayoutParams(
            WindowManager.LayoutParams.MATCH_PARENT,
            WindowManager.LayoutParams.MATCH_PARENT,
            WindowManager.LayoutParams.TYPE_ACCESSIBILITY_OVERLAY,
            WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE or
                WindowManager.LayoutParams.FLAG_LAYOUT_IN_SCREEN or
                WindowManager.LayoutParams.FLAG_SHOW_WHEN_LOCKED,
            PixelFormat.OPAQUE,
        ).apply { gravity = Gravity.TOP or Gravity.START }
        runCatching { wm.addView(view, params) }
            .onSuccess { cover = view; Log.i(TAG, "ring cover up over a blocked app's call (#444)") }
            .onFailure { Log.w(TAG, "ring cover failed: ${it.javaClass.simpleName}") }
    }

    private fun removeCover() {
        val view = cover ?: return
        runCatching { service.getSystemService(WindowManager::class.java)?.removeViewImmediate(view) }
        cover = null
    }

    private fun currentMode(): CallAudioMode = map(runCatching { audio?.mode }.getOrNull() ?: AudioManager.MODE_NORMAL)

    fun isRinging(): Boolean = coordinator.isRinging(nowElapsed())

    private fun defaultDialerPackage(): String? =
        runCatching { service.getSystemService(android.telecom.TelecomManager::class.java)?.defaultDialerPackage }.getOrNull()

    private fun map(mode: Int): CallAudioMode = when (mode) {
        AudioManager.MODE_NORMAL -> CallAudioMode.NORMAL
        AudioManager.MODE_RINGTONE -> CallAudioMode.RINGTONE
        AudioManager.MODE_IN_CALL -> CallAudioMode.IN_CALL
        AudioManager.MODE_IN_COMMUNICATION -> CallAudioMode.IN_COMMUNICATION
        else -> CallAudioMode.OTHER
    }

    private fun now() = System.currentTimeMillis()
    private fun nowElapsed() = SystemClock.elapsedRealtime()

    @Suppress("DEPRECATION")
    private fun android.os.Bundle.parcelable(key: String): PendingIntent? =
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) getParcelable(key, PendingIntent::class.java)
        else getParcelable(key) as? PendingIntent

    private companion object {
        const val TAG = "CallEnforcer"
        const val TICK_MS = 1_000L

        // Notification.EXTRA_DECLINE_INTENT / EXTRA_HANG_UP_INTENT (API 31); the literal keys work on older builds too.
        const val EXTRA_DECLINE = "android.declineIntent"
        const val EXTRA_HANG_UP = "android.hangUpIntent"
    }
}
