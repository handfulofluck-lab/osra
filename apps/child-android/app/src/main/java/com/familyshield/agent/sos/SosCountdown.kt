package com.familyshield.agent.sos

import android.content.Context
import android.os.SystemClock
import android.util.Log
import com.familyshield.agent.network.dto.AlertDto
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancelAndJoin
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.launch
import kotlinx.coroutines.withTimeoutOrNull

/**
 * The SOS countdown. It belongs to the app and not to the SOS screen, so it goes on when the child leaves the screen
 * or Android removes it. Only the child ([cancel]) or a parent's clear ends it early.
 *
 * The press is saved at once ([SosRetryWorker.hold]). If the app itself is ended during the countdown, the saved press
 * is sent: in doubt an SOS goes out. The countdown sends the same press with the same key, so it stays one alert.
 *
 * Used on the main thread only, where the screen, the notification's button and the ticker all run.
 */
internal object SosCountdown {

    /** One press of the SOS button. */
    class Press(val atMs: Long) {
        val progress = SosDeliveryProgress()

        /** Set as soon as the press is about to be saved. */
        @Volatile
        var dedupeKey: String? = null

        var retry: (() -> Unit)? = null

        private var left = false
        private var cancelled = false

        /** The alert is about to leave the phone. False when it was cancelled first; from then on it can't be. */
        @Synchronized
        fun leave(): Boolean {
            if (!cancelled) left = true
            return left
        }

        /** False when the alert has left already. */
        @Synchronized
        fun cancel(): Boolean {
            if (!left) cancelled = true
            return cancelled
        }
    }

    private const val TAG = "SosCountdown"
    private const val TICK_MS = 100L

    /** Storage that doesn't answer must not keep an SOS from starting. Normally the press is on disk within milliseconds. */
    private const val SAVE_WAIT_MS = 1_000L

    private val main = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)
    private val io = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private val machine = SosStateMachine()
    private val current = MutableStateFlow(machine.state)
    val state = current.asStateFlow()

    var press: Press? = null
        private set
    private var saving: Job? = null
    private var ticker: Job? = null

    /** The press is being written; the five seconds begin right after it. */
    private var starting = false

    val isCounting: Boolean
        get() = starting || current.value is SosStateMachine.State.Counting

    /** Starts the countdown for a new press. A press while one is running changes nothing: the first one goes out. */
    fun start(context: Context, alertFor: suspend (Press) -> AlertDto, send: (Press) -> Unit): Press {
        press?.takeIf { isCounting }?.let { return it }
        val app = context.applicationContext
        val started = Press(System.currentTimeMillis())
        press = started
        starting = true
        SosActivity.noteCounting()
        val written = CompletableDeferred<Unit>()
        saving = io.launch {
            try {
                val alert = alertFor(started)
                started.dedupeKey = alert.dedupeKey
                val saved = SosRetryWorker.hold(app, alert, started.atMs, onWritten = { written.complete(Unit) })
                if (!saved) Log.w(TAG, "sos press could not be saved")
            } finally {
                written.complete(Unit)
            }
        }
        ticker?.cancel()
        ticker = main.launch {
            withTimeoutOrNull(SAVE_WAIT_MS) { written.await() }
            current.value = machine.restart(SystemClock.elapsedRealtime())
            starting = false
            // The child has left already, while the press was being written.
            (current.value as? SosStateMachine.State.Counting)?.takeIf { !SosActivity.isResumed }
                ?.let { SosCountdownNotice.show(app, started.dedupeKey, it.remainingMs) }
            while (isCounting) {
                delay(TICK_MS)
                current.value = machine.tick(SystemClock.elapsedRealtime())
            }
            if (current.value != SosStateMachine.State.Fired) return@launch
            SosCountdownNotice.remove(app)
            saving?.cancel() // From here on the alert is saved with its place.
            send(started)
        }
        return started
    }

    /**
     * The child, or a parent's clear, ends the countdown. Nothing is sent, and the saved press is deleted.
     *
     * With [untilItLeaves] (the "Cancel" buttons) that also works in the moment after the countdown, while the alert is
     * still on the phone. Closing the screen in that moment doesn't stop it. False when there was nothing to cancel.
     */
    fun cancel(context: Context, untilItLeaves: Boolean = false, done: () -> Unit = {}): Boolean {
        val ending = press
        val open = isCounting || (untilItLeaves && current.value == SosStateMachine.State.Fired)
        if (ending == null || !open || !ending.cancel()) {
            done()
            return false
        }
        val app = context.applicationContext
        ticker?.cancel()
        starting = false
        machine.reset()
        current.value = SosStateMachine.State.Cancelled
        SosActivity.noteCancelled()
        SosCountdownNotice.remove(app)
        val save = saving
        io.launch {
            save?.cancelAndJoin()
            SosRetryWorker.forget(app, ending.dedupeKey)
            done()
        }
        return true
    }

    /** The phone is unpaired: a running countdown ends, and no press of the old pairing is left. */
    fun unpaired(context: Context) {
        val app = context.applicationContext
        main.launch { cancel(app, untilItLeaves = true) }
        for (waiting in SosPendingStore.pending(app)) SosRetryWorker.giveUp(app, waiting.alert.dedupeKey)
    }

    /** For a screen that is opened anew: it doesn't show how the last SOS ended. */
    fun reset() {
        if (isCounting) return
        press = null
        current.value = machine.reset()
    }

    /** "Cancel" in the notification. After the app was ended and started again only the saved press is left. */
    fun cancelFromNotice(context: Context, dedupeKey: String?, done: () -> Unit) {
        val running = press
        when {
            running == null -> io.launch {
                SosRetryWorker.forget(context.applicationContext, dedupeKey)
                done()
            }
            running.dedupeKey == dedupeKey -> cancel(context, untilItLeaves = true, done)
            else -> done()
        }
    }
}
