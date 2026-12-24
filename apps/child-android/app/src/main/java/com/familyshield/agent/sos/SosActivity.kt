package com.familyshield.agent.sos

import android.Manifest
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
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
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawing
import androidx.compose.foundation.layout.windowInsetsPadding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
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

    private val machine = SosStateMachine()
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private var cycle by mutableStateOf(0)
    private var progress = SosDeliveryProgress()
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
        // Not again when Android builds the screen anew, for example after a turn of the phone.
        if (savedInstanceState == null && intent.getBooleanExtra(EXTRA_COUNTDOWN, false)) {
            machine.start(SystemClock.elapsedRealtime())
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
                            onSosAgain = ::startAgain,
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

    private fun closeSos() {
        returnToLockIfActive()
        finish()
    }

    override fun onStart() {
        super.onStart()
        // #1852: expose live SOS visibility in-process so Lock, Bedtime, Block, Filter Recovery,
        // and Location-off overlays never re-raise over SOS during task-switch transitions.
        if (!markedVisible) {
            markedVisible = true
            onStartedVisible()
        }
    }

    override fun onStop() {
        super.onStop()
        if (markedVisible) {
            markedVisible = false
            onStoppedVisible()
        }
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
            returnToLockIfActive()
            finish()
            return
        }
        startAgain()
    }

    /** The SOS button again, for a new SOS. */
    private fun startAgain() {
        progress = SosDeliveryProgress()
        shownKey = null
        machine.restart(SystemClock.elapsedRealtime())
        cycle += 1
    }

    /**
     * Critical sos alert with the phone's last known fix: fast tries here, then the persistent [SosRetryWorker]
     * queue (#1507) until the server confirms or a day has passed.
     */
    private fun sendSos() {
        val sentAtMs = System.currentTimeMillis()
        val delivery = progress
        SosNotSentNotice.clear(this)
        scope.launch {
            // Issue #672: the parent needs "where" in the same breath as the SOS. The fix is waited for at
            // most [LAST_FIX_WAIT_MS] — a phone that cannot say where it is must still send the SOS, and the
            // 10 s budget from the tap does not survive a longer wait.
            val fix = lastKnownFix()
            Log.i(TAG, SosSendLogger.startedLine(hasFix = fix != null))
            val deviceId = settings.deviceId()
            // #1405 (Codex/Ahmed): a fast `503 overloaded` used to lose the SOS on the one request. Every
            // retry of this tap carries the same dedupeKey, so the server stores and pages once.
            val alert = AlertDto(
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
            withContext(Dispatchers.Main.immediate) {
                if (progress === delivery) shownKey = alert.dedupeKey
            }
            deliver(alert, sentAtMs, delivery)
        }
        requestFreshFix()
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
                val httpCode = (err as? retrofit2.HttpException)?.code()
                if (SosDeliveryPolicy.outcome(httpCode, delivered = false) == SosDeliveryPolicy.Outcome.REFUSED) {
                    // The queue would get the same answer 10 s later, and until then the screen would say it keeps trying.
                    Log.w(TAG, SosSendLogger.failureLine(err) + " refused=final")
                    delivery.failed()
                    SosRetryWorker.refused(applicationContext, alert.dedupeKey)
                    return
                }
                val retryable = when (err) {
                    is retrofit2.HttpException -> SosDeliveryPolicy.isRetryableStatus(err.code())
                    is java.io.IOException -> true
                    else -> false
                }
                val waitMs = SosDeliveryPolicy.retryDelayMs(attempt)
                if (!retryable || waitMs == null) {
                    // #1507: the queued worker takes over from here (it retries 401/403/408/429/5xx).
                    Log.w(TAG, SosSendLogger.failureLine(err))
                    // #1507 (Codex review): the queue must be confirmed before the activity lets go.
                    if (!queued) queued = SosRetryWorker.enqueue(applicationContext, alert, sentAtMs, delivery)
                    if (!queued) delivery.failed()
                    delivery.quickTriesOver()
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

        /** Intent extra: the child has already pressed an SOS button, so the countdown starts at once. */
        private const val EXTRA_COUNTDOWN: String = "countdown"

        internal fun countdownIntent(context: Context): Intent =
            Intent(context, SosActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK).putExtra(EXTRA_COUNTDOWN, true)

        private const val TAG = "SosActivity"

        /** #672: how long the alert waits for the platform's last fix before going without one. */
        internal const val LAST_FIX_WAIT_MS: Long = 1_500L

        /** #1852: tracks started SOS instances matching [com.familyshield.agent.commands.LockActivity.isShowing]. */
        private val visible = VisibleScreens()

        /** True while at least one instance of [SosActivity] is visible on screen. */
        val isShowing: Boolean
            get() = visible.isShowing

        /** The SOS whose words are on the screen, so that the child is not told the same twice. */
        @Volatile
        private var shownKey: String? = null

        internal fun isShowing(dedupeKey: String): Boolean = isShowing && shownKey == dedupeKey

        internal fun onStartedVisible() = visible.started()

        internal fun onStoppedVisible() = visible.stopped()
    }
}

/** The words after an SOS was pressed. */
internal class SosWords(@StringRes val title: Int, @StringRes val body: Int? = null)

/**
 * "Alert sent" and "OSRA received the alert" only once the server has confirmed it (#2030). No status says that a
 * parent has seen it, because the phone does not know that.
 *
 * Until then: without any network the child reads that at once, as soon as the SOS is saved on the phone. With a
 * network it reads "Sending SOS…" while [quickTries] run, and after that the phone does not guess why OSRA does not
 * answer.
 */
internal fun sosWordsFor(
    status: SosDeliveryProgress.Status, mayHaveInternet: Boolean, quickTries: Boolean,
): SosWords = when (status) {
    SosDeliveryProgress.Status.SENDING, SosDeliveryProgress.Status.QUEUED -> when {
        !mayHaveInternet && (status == SosDeliveryProgress.Status.QUEUED || !quickTries) ->
            SosWords(R.string.sos_queued_title, R.string.sos_no_internet_body)
        quickTries -> SosWords(R.string.sos_sending_title)
        else -> SosWords(R.string.sos_queued_title, R.string.sos_no_answer_body)
    }
    SosDeliveryProgress.Status.DELIVERED -> SosWords(R.string.sos_sent_title, R.string.sos_sent_body)
    SosDeliveryProgress.Status.EXPIRED -> SosWords(R.string.sos_failed_title, R.string.sos_expired_body)
    SosDeliveryProgress.Status.FAILED -> SosWords(R.string.sos_failed_title, R.string.sos_failed_body)
}

@Composable
internal fun SosButton(onClick: () -> Unit) {
    Button(onClick = onClick, colors = ButtonDefaults.buttonColors(containerColor = Color(0xFFD32F2F))) {
        Text(stringResource(R.string.sos_button), style = MaterialTheme.typography.displaySmall)
    }
}

@Composable
private fun SosScreen(
    machine: SosStateMachine,
    progress: SosDeliveryProgress,
    onFired: () -> Unit,
    onSosAgain: () -> Unit,
    onClose: () -> Unit,
) {
    var state by remember { mutableStateOf(machine.state) }
    val delivery by progress.status.collectAsState()
    val quickTries by progress.quickTries.collectAsState()
    val mayHaveInternet = rememberMayHaveInternet()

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
                    text = stringResource(R.string.sos_sending, s.secondsLeft),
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
                TextButton(onClick = { state = machine.cancel() }) {
                    Text(stringResource(R.string.sos_cancel), color = Color.White)
                }
            }
            SosStateMachine.State.Fired -> {
                LaunchedEffect(delivery.notSent, mayHaveInternet) {
                    progress.quickTriesStart()
                    delay(SosDeliveryPolicy.SENDING_WORDS_MAX_MS)
                    progress.quickTriesOver()
                }
                val words = sosWordsFor(delivery, mayHaveInternet, quickTries)
                Text(
                    text = stringResource(words.title),
                    style = MaterialTheme.typography.headlineMedium,
                    color = Color(0xFFEF9A9A),
                    textAlign = TextAlign.Center,
                )
                if (words.body != null) {
                    Spacer(modifier = Modifier.height(16.dp))
                    Text(
                        text = stringResource(words.body),
                        color = Color(0xFFAEB0B8),
                        textAlign = TextAlign.Center,
                    )
                }
                if (delivery.notSent) {
                    // A new SOS with its countdown, not a silent second try.
                    Spacer(modifier = Modifier.height(40.dp))
                    SosButton(onSosAgain)
                    Spacer(modifier = Modifier.height(40.dp))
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
                SosButton(onClick = { state = machine.start(SystemClock.elapsedRealtime()) })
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
