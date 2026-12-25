package com.familyshield.agent.sos

import android.content.Intent
import android.content.pm.PackageManager
import android.Manifest
import android.os.Build
import android.os.Bundle
import android.os.SystemClock
import android.util.Log
import androidx.activity.ComponentActivity
import androidx.activity.OnBackPressedCallback
import androidx.activity.compose.setContent
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawing
import androidx.compose.foundation.layout.windowInsetsPadding
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.core.content.ContextCompat
import com.familyshield.agent.R
import com.familyshield.agent.commands.LockActivity
import com.familyshield.agent.commands.LockSosReturnPolicy
import com.familyshield.agent.commands.VisibleScreens
import com.familyshield.agent.data.AgentSettings
import com.familyshield.agent.di.WorkerEntryPoint
import com.familyshield.agent.enforcement.BedtimeLockOverrideStore
import com.familyshield.agent.enforcement.LockState
import com.familyshield.agent.network.ApiService
import com.familyshield.agent.network.dto.AlertDto
import com.familyshield.agent.services.LocationService
import com.familyshield.agent.services.LocationStartPolicy
import com.google.android.gms.location.LocationServices
import dagger.hilt.android.AndroidEntryPoint
import dagger.hilt.android.EntryPointAccessors
import javax.inject.Inject
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.suspendCancellableCoroutine
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeoutOrNull

/**
 * Feature #14 child SOS, full-screen: a big SOS button starts a 5 s cancelable countdown
 * (pocket-dial guard, pure [SosStateMachine]); at zero it HMAC-POSTs a critical sos alert to
 * /v1/alerts/internal. The screen distinguishes an accepted alert from an alert queued on the
 * phone. The parent-side sos_clear command dismisses it via EXTRA_DISMISS.
 * // NOTE: placing a real call/SMS to the parent's phone number is a placeholder — delivery is
 * the alert pipeline (parent app push), matching the server-side sos category contract.
 */
@AndroidEntryPoint
class SosActivity : ComponentActivity() {

    @Inject lateinit var api: ApiService
    @Inject lateinit var settings: AgentSettings

    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private var press by mutableStateOf<SosCountdown.Press?>(null)
    private var markedVisible = false

    /** Issue #672: the platform's own last fix, the same source `locate_now` falls back to. */
    private val fused by lazy { LocationServices.getFusedLocationProviderClient(this) }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        @Suppress("DEPRECATION")
        window.addFlags(
            android.view.WindowManager.LayoutParams.FLAG_SHOW_WHEN_LOCKED or
                android.view.WindowManager.LayoutParams.FLAG_TURN_SCREEN_ON,
        )
        if (intent.getBooleanExtra(EXTRA_DISMISS, false)) {
            if (isForAnEarlierSos(intent)) finish() else closeSos()
            return
        }
        // Not when Android builds the screen anew, or our service brings it back.
        if (savedInstanceState == null && !intent.getBooleanExtra(EXTRA_REOPEN, false)) SosCountdown.reset()
        press = SosCountdown.press
        onBackPressedDispatcher.addCallback(this, object : OnBackPressedCallback(true) {
            override fun handleOnBackPressed() {
                closeSos()
            }
        })
        setContent {
            MaterialTheme {
                Surface(modifier = Modifier.fillMaxSize(), color = Color(0xFF131318)) {
                    key(press) {
                        SosScreen(
                            progress = press?.progress ?: remember { SosDeliveryProgress() },
                            onSos = ::startCountdown,
                            onCancel = { SosCountdown.cancel(this, untilItLeaves = true) },
                            onRetry = { press?.retry?.invoke() },
                            onClose = ::closeSos,
                        )
                    }
                }
            }
        }
    }

    /**
     * Returns directly to [LockActivity] when Device Lock or scheduled bedtime is active so closing
     * SOS (via Close or Back) never flashes the launcher or exposes another app in between.
     */
    private fun returnToLockIfActive() {
        val manual = LockState.mode(this)
        val bedtime = runCatching {
            val ep = EntryPointAccessors.fromApplication(applicationContext, WorkerEntryPoint::class.java)
            BedtimeLockOverrideStore.resolveEffectiveMode(
                context = this,
                rules = ep.ruleRepository(),
                settings = ep.agentSettings(),
                consent = ep.consentState(),
            )
        }.getOrDefault(manual)
        val returnMode = LockSosReturnPolicy.returnModeFor(
            manualMode = manual,
            bedtimeEffectiveMode = bedtime,
        )
        if (returnMode != null) {
            runCatching {
                startActivity(
                    Intent(this, LockActivity::class.java)
                        .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                        .putExtra(LockActivity.EXTRA_MODE, returnMode),
                )
            }
        }
    }

    /** The SOS button, or an SOS tapped again while this screen is open. */
    private fun startCountdown() {
        press = SosCountdown.start(applicationContext, alertFor = { alertFor(it, fix = null) }, send = ::sendSos)
    }

    /** A parent's clear can't mean an SOS that still counts down: its alert has not gone out. The countdown goes on. */
    private fun isForAnEarlierSos(dismiss: Intent): Boolean =
        dismiss.getBooleanExtra(EXTRA_BY_PARENT, false) && SosCountdown.isCounting

    private fun closeSos() {
        SosCountdown.cancel(this)
        opening.closed()
        returnToLockIfActive()
        finish()
    }

    override fun onStart() {
        super.onStart()
        opening.started()
        SosCountdownNotice.remove(this)
        // #1852: expose live SOS visibility in-process so Lock, Bedtime, Block, Filter Recovery,
        // and Location-off overlays never re-raise over SOS during task-switch transitions.
        if (!markedVisible) {
            markedVisible = true
            onStartedVisible()
        }
    }

    override fun onResume() {
        super.onResume()
        resumed.started()
        SosCountdownNotice.remove(this) // back without having been stopped
        resumedAtMs = SystemClock.uptimeMillis()
        opening.started()
    }

    override fun onPause() {
        super.onPause()
        resumed.stopped()
        pausedAtMs = SystemClock.uptimeMillis()
        // Not in onStop: Android can take seconds until then, and this is the way to cancel from outside.
        val counting = SosCountdown.state.value as? SosStateMachine.State.Counting
        if (counting != null) SosCountdownNotice.show(this, SosCountdown.press?.dedupeKey, counting.remainingMs)
        if (!isFinishing) com.familyshield.agent.services.AccessibilityMonitorService.checkSosLeft()
    }

    override fun onStop() {
        super.onStop()
        if (markedVisible) {
            markedVisible = false
            onStoppedVisible()
        }
        if (!isFinishing && getSystemService(android.os.PowerManager::class.java)?.isInteractive == false) opening.leftInTheDark()
    }

    override fun onDestroy() {
        if (markedVisible) {
            markedVisible = false
            onStoppedVisible()
        }
        super.onDestroy()
    }

    override fun onNewIntent(intent: android.content.Intent) {
        super.onNewIntent(intent)
        if (intent.getBooleanExtra(EXTRA_DISMISS, false)) {
            if (!isForAnEarlierSos(intent)) closeSos()
            return
        }
        if (intent.getBooleanExtra(EXTRA_REOPEN, false)) return
        startCountdown()
    }

    /**
     * Critical sos alert with the phone's last known fix: fast tries here, then the persistent [SosRetryWorker]
     * queue (#1507) until the server confirms or a day has passed.
     */
    private fun sendSos(press: SosCountdown.Press) {
        val delivery = press.progress
        scope.launch {
            // Issue #672: the parent needs "where" in the same breath as the SOS. The fix is waited for at
            // most [LAST_FIX_WAIT_MS] — a phone that cannot say where it is must still send the SOS, and the
            // 10 s budget from the tap does not survive a longer wait.
            val fix = lastKnownFix()
            Log.i(TAG, SosSendLogger.startedLine(hasFix = fix != null))
            val alert = alertFor(press, fix)
            // Cancelled in the last moment, or the phone was unpaired meanwhile.
            if (press.dedupeKey.let { it != null && it != alert.dedupeKey } || !press.leave()) return@launch
            withContext(Dispatchers.Main.immediate) {
                press.retry = {
                    if (delivery.retry()) scope.launch { deliver(alert, press.atMs, delivery) }
                }
            }
            deliver(alert, press.atMs, delivery)
        }
        requestFreshFix()
    }

    /** The alert of one press. It is built twice, saved at the press and sent after the countdown, with one key. */
    private suspend fun alertFor(press: SosCountdown.Press, fix: SosLocationPolicy.Fix?): AlertDto {
        val sentAtMs = press.atMs
        val deviceId = settings.deviceId()
        // #1405 (Codex/Ahmed): a fast `503 overloaded` used to lose the SOS on the one request. Every
        // retry of this tap carries the same dedupeKey, so the server stores and pages once.
        return AlertDto(
            childId = settings.childId(),
            deviceId = deviceId,
            severity = "critical",
            category = "sos",
            title = "SOS from ${Build.MODEL}",
            body = "Your child pressed the SOS button",
            // Issue #672: the five location keys join the id, and are simply absent when the phone has
            // no fix — an SOS without a place is still an SOS.
            metadata = mapOf("deviceId" to (deviceId ?: "")) +
                SosLocationPolicy.metadata(fix, sentAtMs) +
                // #1507: a queued SOS can land hours later; the tap time travels even with no fix.
                SosDeliveryPolicy.tappedAtMetadata(sentAtMs),
            dedupeKey = SosDeliveryPolicy.dedupeKey(deviceId, sentAtMs),
        )
    }

    private suspend fun deliver(alert: AlertDto, sentAtMs: Long, delivery: SosDeliveryProgress) {
        // #1507: persist the SOS before the first try. A multi-minute outage (3 Dec failover: ~5 min of 503s)
        // outlasts the fast tries below, and the app can be closed mid-send; the WorkManager queue keeps
        // posting this same AlertDto until the server has it, and is cancelled when a fast try succeeds.
        var queued = SosRetryWorker.enqueue(applicationContext, alert, sentAtMs, delivery)
        var attempt = 0
        while (true) {
            if (alert.deviceId.isNullOrBlank() || alert.deviceId != settings.deviceId() || alert.childId != settings.childId()) {
                delivery.failed()
                return
            }
            try {
                api.postInternalAlert(alert)
                Log.i(TAG, SosSendLogger.successLine())
                delivery.delivered()
                SosRetryWorker.cancel(applicationContext, alert.dedupeKey)
                return
            } catch (err: kotlinx.coroutines.CancellationException) {
                throw err
            } catch (err: Exception) {
                val retryable = when (err) {
                    is retrofit2.HttpException -> SosDeliveryPolicy.isRetryableStatus(err.code())
                    is java.io.IOException -> true
                    else -> false
                }
                val waitMs = SosDeliveryPolicy.retryDelayMs(attempt)
                if (!retryable || waitMs == null) {
                    // #1507: the queued worker takes over from here (it retries 401/403/408/429/5xx and stops only on a validation 4xx).
                    Log.w(TAG, SosSendLogger.failureLine(err))
                    // #1507 (Codex review): the queue must be confirmed before the activity lets go.
                    if (!queued) queued = SosRetryWorker.enqueue(applicationContext, alert, sentAtMs, delivery)
                    if (!queued) delivery.failed()
                    Log.i(TAG, "sos send handoff=queue queued=$queued")
                    return
                }
                attempt += 1
                Log.w(
                    TAG,
                    "SOS delivery retry $attempt/${SosDeliveryPolicy.MAX_ATTEMPTS} in $waitMs ms " +
                        "(${err.javaClass.simpleName})",
                )
                delay(waitMs)
            }
        }
    }

    /**
     * Issue #672: the platform's last known fix, the same source `locate_now` falls back to, bounded so the
     * alert is never held up by a location task that does not answer.
     */
    private suspend fun lastKnownFix(): SosLocationPolicy.Fix? = try {
        withTimeoutOrNull(LAST_FIX_WAIT_MS) {
            suspendCancellableCoroutine { cont ->
                try {
                    fused.lastLocation
                        .addOnSuccessListener { location ->
                            if (!cont.isActive) return@addOnSuccessListener
                            cont.resume(
                                location?.let {
                                    SosLocationPolicy.Fix(it.latitude, it.longitude, it.accuracy, it.time)
                                },
                            ) {}
                        }
                        .addOnFailureListener { if (cont.isActive) cont.resume(null) {} }
                } catch (e: SecurityException) {
                    if (cont.isActive) cont.resume(null) {}
                }
            }
        }
    } catch (e: Exception) {
        null
    }

    /**
     * Issue #672: a fresh high-accuracy fix as a follow-up ping, the `locate_now` path without a command —
     * [LocationService] takes one fix and flushes it at once, so the parent's map moves seconds after the
     * alert rather than at the next batch.
     *
     * Started from this resumed activity, so the while-in-use grant is enough and `ACCESS_BACKGROUND_LOCATION`
     * is not a precondition (`LocationServiceStartSitesTest`'s foreground list says the same). No
     * `LocationStartPolicy` gate: this is not a background start. [SosFreshFixPolicy] is the narrower rule
     * that still applies — an unpaired phone has nobody to show the ping to (#672 review, Fable note 1).
     */
    private fun requestFreshFix() {
        if (!SosFreshFixPolicy.shouldRequest(settings.isPairedSync(), hasLocationPermission())) return
        // The countdown can end outside this screen, and then the start is one from the background (#132).
        if (!isShowing && !mayStartFromBackground()) return
        runCatching {
            ContextCompat.startForegroundService(
                this,
                Intent(this, LocationService::class.java).setAction(LocationService.ACTION_PING_NOW),
            )
        }.onFailure { Log.w(TAG, "SOS: the OS refused the location service start", it) }
    }

    private fun mayStartFromBackground(): Boolean = LocationStartPolicy.shouldStart(
        isPaired = settings.isPairedSync(),
        hasFineLocation = granted(Manifest.permission.ACCESS_FINE_LOCATION),
        hasCoarseLocation = granted(Manifest.permission.ACCESS_COARSE_LOCATION),
        hasBackgroundLocation = Build.VERSION.SDK_INT < Build.VERSION_CODES.Q ||
            granted(Manifest.permission.ACCESS_BACKGROUND_LOCATION),
        apiLevel = Build.VERSION.SDK_INT,
    )

    private fun granted(permission: String): Boolean =
        ContextCompat.checkSelfPermission(this, permission) == PackageManager.PERMISSION_GRANTED

    private fun hasLocationPermission(): Boolean =
        ContextCompat.checkSelfPermission(this, Manifest.permission.ACCESS_FINE_LOCATION) ==
            PackageManager.PERMISSION_GRANTED ||
            ContextCompat.checkSelfPermission(this, Manifest.permission.ACCESS_COARSE_LOCATION) ==
            PackageManager.PERMISSION_GRANTED

    companion object {
        /** Intent extra: dismiss the SOS screen (parent-side sos_clear command). */
        const val EXTRA_DISMISS: String = "dismiss"

        /** With [EXTRA_DISMISS]: it comes from the parent, not from the child. */
        const val EXTRA_BY_PARENT: String = "by_parent"

        /** Intent extra: bring the screen back as it is. It is no new press, so it starts no countdown. */
        const val EXTRA_REOPEN: String = "reopen"

        private const val TAG = "SosActivity"

        /** #672: how long the alert waits for the platform's last fix before going without one. */
        internal const val LAST_FIX_WAIT_MS: Long = 1_500L

        /** #1852: tracks started SOS instances matching [com.familyshield.agent.commands.LockActivity.isShowing]. */
        private val visible = VisibleScreens()

        /** True while at least one instance of [SosActivity] is visible on screen. */
        val isShowing: Boolean
            get() = visible.isShowing

        /** Brings the screen of a running countdown back. It is no new press, and the countdown goes on as it is. */
        fun showIfCounting(context: android.content.Context) {
            // Not asked whether it is showing: Android can tell the old screen seconds late that it is gone.
            if (!SosCountdown.isCounting) return
            runCatching {
                context.startActivity(
                    Intent(context, SosActivity::class.java)
                        .addFlags(android.content.Intent.FLAG_ACTIVITY_NEW_TASK).putExtra(EXTRA_REOPEN, true),
                )
            }.onFailure { Log.w(TAG, "the countdown could not be shown again", it) }
        }

        private val resumed = VisibleScreens()

        internal val isResumed: Boolean
            get() = resumed.isShowing

        /** On the clock of accessibility events. */
        @Volatile
        internal var pausedAtMs: Long? = null
            private set

        @Volatile
        private var resumedAtMs: Long? = null

        /** Lock was started because the child had left SOS at [leftAtMs], and SOS was in front again before Lock was. */
        internal fun isBackSince(leftAtMs: Long): Boolean = isShowing && resumedAtMs.let { it != null && it > leftAtMs }

        private val opening = SosOpening()

        /** SOS was tapped and its screen is about to start. */
        fun noteOpening() {
            opening.asked(SystemClock.elapsedRealtime())
            com.familyshield.agent.services.AccessibilityMonitorService.checkSosSoon()
            com.familyshield.agent.services.AccessibilityMonitorService.checkAfterSosHold()
        }

        /** The child cancelled the countdown. */
        internal fun noteCancelled() = opening.closed()

        internal fun nextOpening(busy: Boolean): SosOpening.Next =
            opening.next(SystemClock.elapsedRealtime(), visible = isShowing, busy = busy)

        /** The phone was just switched on: how long SOS, in front when it went dark, still has to be there again. */
        internal fun comesBackWithinMs(): Long =
            if (isShowing) 0L else opening.comesBackWithinMs(SystemClock.elapsedRealtime())

        /** SOS is paused and nothing of it is pending. With something else in front the child has left it, also before Android stops it. */
        internal val canBeLeft: Boolean
            get() = !resumed.isShowing && opening.canBeLeft(
                SystemClock.elapsedRealtime(),
                pending = SosCountdown.isCounting ||
                    (SosCountdown.press?.progress ?: SosDeliveryProgress()).isPending(SosCountdown.state.value),
            )

        /** The same while a countdown runs or its alert is on its way. That goes on, but only [canBeLeft] lets Home end it. */
        internal val canBeLeftForAnotherApp: Boolean
            get() = !resumed.isShowing && opening.canBeLeft(SystemClock.elapsedRealtime(), pending = false)

        internal fun endWaitAfterDark() = opening.endWaitAfterDark()

        internal fun noteCounting() {
            opening.counting(SystemClock.elapsedRealtime())
            com.familyshield.agent.services.AccessibilityMonitorService.checkAfterSosHold()
        }

        /** SOS is visible, was tapped and is about to be, or its countdown has just started. Until it is closed, nothing of ours covers it or goes Home. */
        val isOpenOrOpening: Boolean
            get() = SystemClock.elapsedRealtime().let { now ->
                isShowing || opening.isOpening(now) || opening.holdsForCountdown(now)
            }

        /** The countdown was started a moment ago and SOS has not been closed since. */
        val isCounting: Boolean
            get() = opening.isCounting(SystemClock.elapsedRealtime())

        internal fun onStartedVisible() = visible.started()

        internal fun onStoppedVisible() = visible.stopped()
    }
}

@Composable
private fun SosScreen(
    progress: SosDeliveryProgress,
    onSos: () -> Unit,
    onCancel: () -> Unit,
    onRetry: () -> Unit,
    onClose: () -> Unit,
) {
    val state by SosCountdown.state.collectAsState()
    val delivery by progress.status.collectAsState()

    // #489: drawn edge to edge at targetSdk 35; keep the content clear of the status bar and the cutout.
    Column(
        modifier = Modifier.fillMaxSize().windowInsetsPadding(WindowInsets.safeDrawing).padding(32.dp),
        verticalArrangement = Arrangement.Center,
        horizontalAlignment = Alignment.CenterHorizontally,
    ) {
        when (val s = state) {
            is SosStateMachine.State.Counting -> {
                Text(
                    text = stringResource(R.string.sos_sending, (s.remainingMs + 999) / 1000),
                    style = MaterialTheme.typography.headlineMedium,
                    color = Color.White,
                    textAlign = TextAlign.Center,
                )
                Spacer(modifier = Modifier.height(16.dp))
                Text(
                    text = stringResource(R.string.sos_stay_calm),
                    color = Color(0xFFAEB0B8),
                    textAlign = TextAlign.Center,
                )
                Spacer(modifier = Modifier.height(40.dp))
                TextButton(onClick = onCancel) {
                    Text(stringResource(R.string.sos_cancel), color = Color.White)
                }
            }
            SosStateMachine.State.Fired -> {
                val title = when (delivery) {
                    SosDeliveryProgress.Status.SENDING -> R.string.sos_sending_title
                    SosDeliveryProgress.Status.QUEUED -> R.string.sos_queued_title
                    SosDeliveryProgress.Status.DELIVERED -> R.string.sos_sent_title
                    SosDeliveryProgress.Status.FAILED -> R.string.sos_failed_title
                }
                Text(
                    text = stringResource(title),
                    style = MaterialTheme.typography.headlineMedium,
                    color = Color(0xFFEF9A9A),
                    textAlign = TextAlign.Center,
                )
                if (delivery == SosDeliveryProgress.Status.DELIVERED) {
                    Spacer(modifier = Modifier.height(16.dp))
                    Text(
                        text = stringResource(R.string.sos_sent_body),
                        color = Color(0xFFAEB0B8),
                        textAlign = TextAlign.Center,
                    )
                }
                if (delivery == SosDeliveryProgress.Status.FAILED) {
                    TextButton(onClick = onRetry) {
                        Text(stringResource(R.string.sos_retry), color = Color.White)
                    }
                }
                TextButton(onClick = onClose) {
                    Text(stringResource(R.string.sos_close), color = Color.White)
                }
            }
            else -> {
                Text(
                    text = stringResource(R.string.sos_need_help),
                    style = MaterialTheme.typography.headlineMedium,
                    color = Color.White,
                    textAlign = TextAlign.Center,
                )
                Spacer(modifier = Modifier.height(40.dp))
                Button(
                    onClick = onSos,
                    colors = ButtonDefaults.buttonColors(containerColor = Color(0xFFD32F2F)),
                ) {
                    Text(stringResource(R.string.sos_button), style = MaterialTheme.typography.displaySmall)
                }
                if (s == SosStateMachine.State.Cancelled) {
                    Spacer(modifier = Modifier.height(16.dp))
                    Text(text = stringResource(R.string.sos_cancelled), color = Color(0xFFAEB0B8))
                }
                Spacer(modifier = Modifier.height(40.dp))
                TextButton(onClick = onClose) {
                    Text(stringResource(R.string.sos_close), color = Color.White)
                }
            }
        }
    }
}
