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
import androidx.annotation.StringRes
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawing
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.windowInsetsPadding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.res.painterResource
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
import com.familyshield.agent.location.LocationOffController
import com.familyshield.agent.network.ApiService
import com.familyshield.agent.network.dto.AlertDto
import com.familyshield.agent.services.LocationService
import com.familyshield.agent.ui.home.ChildHomePolicy
import com.familyshield.agent.ui.theme.OsraTokens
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

    private val machine = SosStateMachine()
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private var cycle by mutableStateOf(0)
    private var progress = SosDeliveryProgress()
    private var retry: (() -> Unit)? = null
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
            closeSos()
            return
        }
        onBackPressedDispatcher.addCallback(this, object : OnBackPressedCallback(true) {
            override fun handleOnBackPressed() {
                closeSos()
            }
        })
        setContent {
            MaterialTheme {
                Surface(modifier = Modifier.fillMaxSize(), color = Color(0xFF131318)) {
                    key(cycle) {
                        SosScreen(
                            machine = machine,
                            progress = progress,
                            onFired = ::sendSos,
                            onRetry = { retry?.invoke() },
                            onClose = ::closeSos,
                        )
                    }
                }
            }
        }
    }

    /**
     * Returns directly to [LockActivity] when Device Lock or scheduled bedtime is active so closing
     * SOS (via Close or Back) never flashes the launcher or exposes another app in between. The same goes for the
     * page that blocks the phone while Location is off.
     */
    private fun returnToBlockingPage() {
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
        } else {
            LocationOffController.returnToBlockScreenAfterSos(this)
        }
    }

    private fun closeSos() {
        opening.closed()
        returnToBlockingPage()
        finish()
    }

    override fun onStart() {
        super.onStart()
        opening.started()
        latest = java.lang.ref.WeakReference(this)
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
        resumedAtMs = SystemClock.uptimeMillis()
        opening.started()
    }

    override fun onPause() {
        super.onPause()
        resumed.stopped()
        pausedAtMs = SystemClock.uptimeMillis()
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
            opening.closed()
            returnToBlockingPage()
            finish()
            return
        }
        if (intent.getBooleanExtra(EXTRA_REOPEN, false)) return
        progress = SosDeliveryProgress()
        retry = null
        machine.restart(SystemClock.elapsedRealtime())
        noteCounting()
        cycle += 1
    }

    /**
     * Critical sos alert with the phone's last known fix: fast tries here, then the persistent [SosRetryWorker]
     * queue (#1507) until the server confirms or a day has passed.
     */
    private fun sendSos() {
        val sentAtMs = System.currentTimeMillis()
        val tap = SosTap.now(this)
        val delivery = progress
        // Set before anything can fail, so "Try again" always starts a new try, with the pairing as it is then.
        retry = { if (delivery.retry()) scope.launch { send(sentAtMs, tap, delivery) } }
        scope.launch { send(sentAtMs, tap, delivery) }
        requestFreshFix()
    }

    private suspend fun send(sentAtMs: Long, tap: SosTap?, delivery: SosDeliveryProgress) {
        val (deviceId, childId) = settings.idsForSos()
        when (SosPairingPolicy.step(settings, deviceId, childId)) {
            SosPairingStep.SEND, SosPairingStep.HOLD -> Unit
            SosPairingStep.RECONNECT, SosPairingStep.STOP -> return delivery.failed()
        }
        // Issue #672: the parent needs "where" in the same breath as the SOS. The fix is waited for at
        // most [LAST_FIX_WAIT_MS] — a phone that cannot say where it is must still send the SOS, and the
        // 10 s budget from the tap does not survive a longer wait.
        val fix = lastKnownFix()
        Log.i(TAG, SosSendLogger.startedLine(hasFix = fix != null))
        // #1405 (Codex/Ahmed): a fast `503 overloaded` used to lose the SOS on the one request. Every
        // retry of this tap carries the same dedupeKey, so the server stores and pages once.
        val alert = AlertDto(
            childId = childId,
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
        sender(tap).deliver(alert, sentAtMs, delivery)
    }

    /** #2027: for one press. Every try says how long the SOS has waited since [tap]. */
    private fun sender(tap: SosTap?) = SosDelivery(
        pairing = { SosPairingPolicy.step(settings, it.deviceId, it.childId) },
        post = { api.postInternalAlert(it.waitedSince(tap, applicationContext)) },
        enqueue = { alert, tappedAtMs, delivery -> SosRetryWorker.enqueue(applicationContext, alert, tappedAtMs, delivery, tap) },
        finish = { alert, delivered -> SosRetryWorker.finish(applicationContext, alert.dedupeKey, delivered) },
    )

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
        if (!SosFreshFixPolicy.shouldRequest(settings.isSignAndUploadAllowedSync(), hasLocationPermission())) return
        runCatching {
            ContextCompat.startForegroundService(
                this,
                Intent(this, LocationService::class.java).setAction(LocationService.ACTION_PING_NOW),
            )
        }.onFailure { Log.w(TAG, "SOS: the OS refused the location service start", it) }
    }

    private fun hasLocationPermission(): Boolean =
        ContextCompat.checkSelfPermission(this, Manifest.permission.ACCESS_FINE_LOCATION) ==
            PackageManager.PERMISSION_GRANTED ||
            ContextCompat.checkSelfPermission(this, Manifest.permission.ACCESS_COARSE_LOCATION) ==
            PackageManager.PERMISSION_GRANTED

    companion object {
        /** Intent extra: dismiss the SOS screen (parent-side sos_clear command). */
        const val EXTRA_DISMISS: String = "dismiss"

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

        /** "Cancel" was tapped, and this is what the countdown made of it. */
        internal fun noteCancelTapped(state: SosStateMachine.State) = opening.cancelTapped(state)

        internal fun nextOpening(busy: Boolean): SosOpening.Next =
            opening.next(SystemClock.elapsedRealtime(), visible = isShowing, busy = busy)

        /** The phone was just switched on: how long SOS, in front when it went dark, still has to be there again. */
        internal fun comesBackWithinMs(): Long =
            if (isShowing) 0L else opening.comesBackWithinMs(SystemClock.elapsedRealtime())

        /** The screen that was started last. Gone or unknown counts as pending. */
        private var latest: java.lang.ref.WeakReference<SosActivity>? = null

        /** SOS is paused and nothing of it is pending. With something else in front the child has left it, also before Android stops it. */
        internal val canBeLeft: Boolean
            get() = !resumed.isShowing && opening.canBeLeft(
                SystemClock.elapsedRealtime(),
                pending = latest?.get()?.let { it.progress.isPending(it.machine.state) } ?: true,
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

/** The words after an SOS was pressed. [received]: the server has it, so the title is green with a tick. */
internal class SosWords(@StringRes val title: Int, @StringRes val body: Int? = null, val received: Boolean = false)

/**
 * "Alert sent" and "OSRA received the alert" only once the server has confirmed it (#2030). While sending or
 * offline the screen says so. No status says that a parent has seen it, because the phone does not know that.
 */
internal fun sosWordsFor(status: SosDeliveryProgress.Status): SosWords = when (status) {
    SosDeliveryProgress.Status.SENDING -> SosWords(R.string.sos_sending_title)
    SosDeliveryProgress.Status.QUEUED -> SosWords(R.string.sos_queued_title, R.string.sos_queued_body)
    SosDeliveryProgress.Status.DELIVERED -> SosWords(R.string.sos_sent_title, R.string.sos_sent_body, received = true)
    SosDeliveryProgress.Status.FAILED -> SosWords(R.string.sos_failed_title, R.string.sos_failed_body)
}

/** Under stress a small word is hard to hit, so the button is as wide as the page (UI/UX Bureau). */
@Composable
private fun WideButton(@StringRes label: Int, onClick: () -> Unit) {
    Button(
        onClick = onClick,
        modifier = Modifier.fillMaxWidth().heightIn(min = OsraTokens.sizes.primaryButtonHeight),
        colors = ButtonDefaults.buttonColors(
            containerColor = OsraTokens.dark.ink,
            contentColor = OsraTokens.dark.page,
        ),
    ) {
        Text(
            text = stringResource(label),
            style = MaterialTheme.typography.titleMedium,
            textAlign = TextAlign.Center,
        )
    }
}

@Composable
private fun SosScreen(
    machine: SosStateMachine,
    progress: SosDeliveryProgress,
    onFired: () -> Unit,
    onRetry: () -> Unit,
    onClose: () -> Unit,
) {
    var state by remember { mutableStateOf(machine.state) }
    val delivery by progress.status.collectAsState()

    // Countdown ticker, ~10 Hz. The page is drawn again only when the number on it changes: a page that scrolls
    // tells screen readers each time it is drawn, and at 10 Hz they never came to rest during the countdown.
    if (state is SosStateMachine.State.Counting) {
        LaunchedEffect(state) {
            val shown = (state as? SosStateMachine.State.Counting)?.secondsLeft
            do {
                delay(100)
                val next = machine.tick(SystemClock.elapsedRealtime())
            } while ((next as? SosStateMachine.State.Counting)?.secondsLeft == shown)
            state = machine.state
            if (state == SosStateMachine.State.Fired) onFired()
        }
    }

    // #489: drawn edge to edge at targetSdk 35; keep the content clear of the status bar and the cutout.
    // It scrolls, so that "Close" stays reachable with large text on a small phone.
    Column(
        modifier = Modifier.fillMaxSize().windowInsetsPadding(WindowInsets.safeDrawing)
            .verticalScroll(rememberScrollState()).padding(32.dp),
        verticalArrangement = Arrangement.Center,
        horizontalAlignment = Alignment.CenterHorizontally,
    ) {
        when (val s = state) {
            is SosStateMachine.State.Counting -> {
                Text(
                    text = stringResource(R.string.sos_sending, ChildHomePolicy.formatWesternInt(s.secondsLeft.toInt())),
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
                WideButton(
                    R.string.sos_cancel,
                    onClick = {
                        state = machine.cancel(SystemClock.elapsedRealtime())
                        SosActivity.noteCancelTapped(state)
                    },
                )
            }
            SosStateMachine.State.Fired -> {
                val words = sosWordsFor(delivery)
                if (words.received) {
                    Icon(
                        painter = painterResource(R.drawable.ic_check_24),
                        // The title below says it.
                        contentDescription = null,
                        modifier = Modifier.size(48.dp),
                        tint = OsraTokens.dark.ok,
                    )
                    Spacer(modifier = Modifier.height(8.dp))
                }
                Text(
                    text = stringResource(words.title),
                    style = MaterialTheme.typography.headlineMedium,
                    color = if (words.received) OsraTokens.dark.ok else Color(0xFFEF9A9A),
                    textAlign = TextAlign.Center,
                )
                // Above the text, so that it is in view without scrolling, with large text too (UI/UX Bureau).
                if (delivery == SosDeliveryProgress.Status.FAILED) {
                    Spacer(modifier = Modifier.height(24.dp))
                    WideButton(R.string.sos_retry, onClick = onRetry)
                    Spacer(modifier = Modifier.height(8.dp))
                }
                if (words.body != null) {
                    Spacer(modifier = Modifier.height(16.dp))
                    Text(
                        text = stringResource(words.body),
                        color = Color(0xFFAEB0B8),
                        textAlign = TextAlign.Center,
                    )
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
                    onClick = {
                        state = machine.start(SystemClock.elapsedRealtime())
                        SosActivity.noteCounting()
                    },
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
