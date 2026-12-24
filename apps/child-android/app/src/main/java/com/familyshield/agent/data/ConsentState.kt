package com.familyshield.agent.data

import android.content.Context
import android.util.Log
import com.familyshield.agent.vpn.VpnState
import dagger.hilt.android.qualifiers.ApplicationContext
import javax.inject.Inject
import javax.inject.Singleton
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.launch
import retrofit2.HttpException

/**
 * Pure decision table for the consent-pause lifecycle (ADR-0008 §3), kept free of Android types so
 * it is unit-testable. The agent pauses enforcement and *collection* when the parent withdraws
 * consent and resumes on re-grant; both signals arrive two ways — a queued command
 * (`consent_revoked` / `consent_granted`) and the HTTP status of the next rules/commands poll
 * (428 = paused, 2xx = active). The HTTP status is authoritative because the command is best-effort.
 */
object ConsentPolicy {
    const val COMMAND_REVOKED = "consent_revoked"
    const val COMMAND_GRANTED = "consent_granted"
    const val HTTP_PRECONDITION_REQUIRED = 428

    /** Next paused state after a device command of [type]; unknown commands leave the state unchanged. */
    fun afterCommand(paused: Boolean, type: String): Boolean = when (type) {
        COMMAND_REVOKED -> true
        COMMAND_GRANTED -> false
        else -> paused
    }

    /**
     * Next paused state after a rules/commands poll answered [httpStatus]. Only 428 and success
     * carry meaning: a 401/5xx/network failure says nothing about consent and must not flip state.
     */
    fun afterPoll(paused: Boolean, httpStatus: Int): Boolean = when {
        httpStatus == HTTP_PRECONDITION_REQUIRED -> true
        httpStatus in 200..299 -> false
        else -> paused
    }

    /** Extracts the HTTP status from a Retrofit failure, or null when the failure was not HTTP. */
    fun httpStatusOf(error: Throwable): Int? = (error as? HttpException)?.code()
}

/**
 * Process-wide consent-pause flag, persisted so a reboot while paused stays paused (AND-02 class).
 * Consulted by the accessibility monitor, social capture, comms logger, telemetry and location
 * upload: while [isPaused] every one of them is a no-op, and [RuleRepository.evaluate] answers ALLOW.
 */
@Singleton
class ConsentState @Inject constructor(
    private val settings: AgentSettings,
    @ApplicationContext private val context: Context,
) {
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)

    @Volatile private var paused: Boolean = settings.consentPausedSync()

    /**
     * Issue #257 review: a counter that rises once per observed withdrawal, and the wall-clock moment
     * the phone learned consent came back.
     *
     * The comms watermark reset used to run at the first *harvest* after a re-grant. That missed a
     * pause shorter than the 5-minute loop (nothing looked while paused, so the pause was never
     * recorded — the paused-window rows leaked afterwards) and dropped the first call after a re-grant
     * (the resetting harvest read nothing, including the call that triggered it).
     *
     * Recording the transition here — where the flag actually flips — fixes both: the epoch moves the
     * instant the withdrawal is seen, and the restart point is when the phone learned of the re-grant,
     * not when a later harvest noticed. In memory first, so a harvest that reads `isPaused() == false`
     * also sees the new values without waiting for the DataStore write.
     */
    @Volatile private var pauseEpoch: Long = settings.consentPauseEpochSync()
    @Volatile private var resumedAtMs: Long = settings.consentResumedAtSync()
    @Volatile private var ended: ProtectionEnd.Kind? = settings.protectionEndSync()?.let { stored ->
        ProtectionEnd.Kind.entries.firstOrNull { it.name == stored } ?: ProtectionEnd.Kind.UNKNOWN
    }
    private val endListeners = java.util.concurrent.CopyOnWriteArrayList<(ProtectionEnd.Kind) -> Unit>()
    private val listeners = java.util.concurrent.CopyOnWriteArrayList<(Boolean) -> Unit>()

    init {
        // A new pairing starts protected. [AgentSettings] forgets the stored end with the old pairing; this is the copy
        // in memory. The pause stays: collection waits until the server says yes for the new pairing.
        settings.addPairingListener { _, _ -> ended = null }
    }

    fun addListener(listener: (Boolean) -> Unit) {
        listeners += listener
    }

    /** True while the parent has withdrawn consent; collection and enforcement must stop. */
    fun isPaused(): Boolean = paused

    /** How protection ended, or null while it runs or is only paused. */
    fun protectionEnd(): ProtectionEnd.Kind? = ended

    /**
     * True only after a final end. A phone that is merely paused keeps its removal protection: a payment pause, expired
     * consent or an unknown answer must not let a child remove the app.
     */
    fun removalReleased(): Boolean = ended == ProtectionEnd.Kind.FINAL

    fun addEndListener(listener: (ProtectionEnd.Kind) -> Unit) {
        endListeners += listener
    }

    /**
     * The signed-in read of the rules or commands was refused. Every 428 pauses. One with the server's mark is stored
     * first and released after, so a phone that dies in between finishes at its next start. A marked answer releases
     * every time, because it is a state and the release changes nothing on a phone that already let go.
     *
     * Call it, and [onRulesRead], inside [whilePairedAs]: an answer to an earlier pairing must not reach this one.
     */
    suspend fun onReadRefused(httpStatus: Int, body: String?): ProtectionEnd.Answer? {
        val answer = ProtectionEnd.parse(httpStatus, body) ?: return null
        val kind = answer.kind
        if (kind != null) {
            settings.saveProtectionEnd(kind.name, epochOncePaused())
            ended = kind
        }
        onPollStatus(httpStatus)
        if (kind != null) endListeners.forEach { it(kind) }
        return answer
    }

    /** The rules were read. Only this means that protection is back; a good read of the commands does not. */
    suspend fun onRulesRead() {
        if (ended != null) {
            settings.clearProtectionEnd()
            ended = null
        }
        onPollStatus(200)
    }

    /** Counts observed withdrawals; unchanged since the last one is what tells a harvest to reset. */
    fun pauseEpoch(): Long = pauseEpoch

    /** What [pauseEpoch] will be once this phone is paused. [set] counts only when it was not paused before. */
    @Synchronized
    private fun epochOncePaused(): Long = if (paused) pauseEpoch else pauseEpoch + 1

    /** When the phone learned consent was granted again; the watermarks restart from here. */
    fun resumedAtMs(): Long = resumedAtMs

    /** Applies a queued device command; returns true when the command was a consent command. */
    fun onCommand(type: String): Boolean {
        val next = ConsentPolicy.afterCommand(paused, type)
        val handled = type == ConsentPolicy.COMMAND_REVOKED || type == ConsentPolicy.COMMAND_GRANTED
        if (handled) set(next, "command $type")
        return handled
    }

    /** Applies the outcome of a rules/commands poll: 428 pauses, 2xx resumes, anything else is ignored. */
    fun onPollStatus(httpStatus: Int) {
        set(ConsentPolicy.afterPoll(paused, httpStatus), "poll status $httpStatus")
    }

    /** Convenience for `runCatching { api.x() }.onFailure { consent.onPollFailure(it) }`. */
    fun onPollFailure(error: Throwable) {
        ConsentPolicy.httpStatusOf(error)?.let { onPollStatus(it) }
    }

    /**
     * Applies a transition. [Synchronized] because the command dispatcher and the poll/rules threads
     * both call in, and the check-then-set below races otherwise.
     *
     * **The order of the two writes is load-bearing** (issue #257 review). A harvest reads
     * `pauseEpoch()`, then Room, then `isPaused()`. If the counter moved before the flag, a harvest
     * could see the new epoch while `paused` was still false, store the epoch as applied during the
     * withdrawal, and the re-grant would then find `stored == epoch` and skip the reset — reading the
     * paused window, which is Finding 1 all over again. So:
     *  - withdrawal: the flag first, then the counter — a harvest that sees the new epoch also sees
     *    `paused == true`, and refuses to reset into a paused window;
     *  - re-grant: the time first, then the flag — a harvest that sees `paused == false` also sees the
     *    new `resumedAtMs`, and restarts from it.
     */
    @Synchronized
    private fun set(next: Boolean, reason: String) {
        if (next == paused) return
        if (next) {
            paused = true
            pauseEpoch += 1 // after the flag: a harvest seeing the new epoch also sees paused == true
            VpnState.clearFilterLoss(context)
        } else {
            resumedAtMs = System.currentTimeMillis()
            paused = false // after the time: a harvest seeing paused == false also sees the new resumedAtMs
        }
        runCatching { com.familyshield.agent.vpn.FilterVpnService.onConsentChanged(next) }
        Log.i(TAG, if (next) "consent withdrawn — monitoring paused ($reason)" else "consent active — monitoring resumed ($reason)")
        listeners.forEach { it(next) }
        scope.launch { runCatching { settings.saveConsentState(next, pauseEpoch, resumedAtMs) } }
    }

    private companion object {
        const val TAG = "ConsentState"
    }
}
