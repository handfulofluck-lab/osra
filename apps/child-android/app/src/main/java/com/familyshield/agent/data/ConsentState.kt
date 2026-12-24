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
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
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
 * #2024: whether the family's plan pauses the service, and the highest version that came with "running", which
 * always counts. "paused" needs a higher one, so an old answer that arrives late cannot switch protection off. An old
 * "running" does not lower it.
 * A server that does not send the field changes nothing.
 */
data class PlanPause(val paused: Boolean = false, val version: Int = 0) {
    /** A "paused" answer that is not newer. Its rules are empty, so all of it is thrown away, not only this field. */
    fun isLate(service: String?, serviceVersion: Int?): Boolean =
        service == "paused" && !paused && (serviceVersion == null || serviceVersion <= version)

    fun after(service: String?, serviceVersion: Int?): PlanPause = when {
        isLate(service, serviceVersion) -> this
        service == "running" -> PlanPause(false, maxOf(version, serviceVersion ?: 0))
        service == "paused" -> PlanPause(true, version)
        else -> this
    }
}

/**
 * Process-wide consent-pause flag, persisted so a reboot while paused stays paused (AND-02 class).
 * Consulted by the accessibility monitor, social capture, comms logger, telemetry and location
 * upload: while [isPaused] every one of them is a no-op, and [RuleRepository.evaluate] answers ALLOW.
 *
 * #2024: a plan pause stops the same things. It does not lift the parent PIN on removal and it does not stop the
 * services, the check-in or the permission reports; those ask [isWithdrawn].
 */
@Singleton
class ConsentState @Inject constructor(
    private val settings: AgentSettings,
    @ApplicationContext private val context: Context,
) {
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)

    /** One write at a time, each reading the newest state, so two quick changes cannot be stored in the wrong order. */
    private val saving = Mutex()

    @Volatile private var withdrawn: Boolean = settings.consentPausedSync()
    @Volatile private var plan = PlanPause(settings.planPausedSync(), settings.planPauseVersionSync())
    @Volatile private var paused: Boolean = withdrawn || plan.paused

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
    private val listeners = java.util.concurrent.CopyOnWriteArrayList<(Boolean) -> Unit>()

    init {
        // Another family's pause does not belong to this pairing.
        settings.addPairingListener { _, _ -> set(plan = PlanPause(), reason = "new pairing") }
    }

    fun addListener(listener: (Boolean) -> Unit) {
        listeners += listener
    }

    /** True while consent is withdrawn or the family's plan is paused; collection and enforcement must stop. */
    fun isPaused(): Boolean = paused

    /** True only while consent is withdrawn. What must outlast a plan pause asks this one. */
    fun isWithdrawn(): Boolean = withdrawn

    /** True for a rules answer that must not be used at all, see [PlanPause.isLate]. */
    fun isLate(service: String?, serviceVersion: Int?): Boolean = plan.isLate(service, serviceVersion)

    /** Applies the two fields of a rules answer. */
    @Synchronized
    fun onService(service: String?, serviceVersion: Int?) =
        set(plan = plan.after(service, serviceVersion), reason = "plan $service $serviceVersion")

    /** Counts observed withdrawals; unchanged since the last one is what tells a harvest to reset. */
    fun pauseEpoch(): Long = pauseEpoch

    /** When the phone learned consent was granted again; the watermarks restart from here. */
    fun resumedAtMs(): Long = resumedAtMs

    /** Applies a queued device command; returns true when the command was a consent command. */
    fun onCommand(type: String): Boolean {
        val next = ConsentPolicy.afterCommand(withdrawn, type)
        val handled = type == ConsentPolicy.COMMAND_REVOKED || type == ConsentPolicy.COMMAND_GRANTED
        if (handled) set(next, reason = "command $type")
        return handled
    }

    /** Applies the outcome of a rules/commands poll: 428 pauses, 2xx resumes, anything else is ignored. */
    fun onPollStatus(httpStatus: Int) {
        set(ConsentPolicy.afterPoll(withdrawn, httpStatus), reason = "poll status $httpStatus")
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
    private fun set(withdrawn: Boolean = this.withdrawn, plan: PlanPause = this.plan, reason: String) {
        if (withdrawn == this.withdrawn && plan == this.plan) return
        this.withdrawn = withdrawn
        this.plan = plan
        val next = withdrawn || plan.paused
        if (next == paused) {
            save()
            return
        }
        if (next) {
            paused = true
            pauseEpoch += 1 // after the flag: a harvest seeing the new epoch also sees paused == true
            VpnState.clearFilterLoss(context)
        } else {
            resumedAtMs = System.currentTimeMillis()
            paused = false // after the time: a harvest seeing paused == false also sees the new resumedAtMs
        }
        runCatching { com.familyshield.agent.vpn.FilterVpnService.onConsentChanged(next) }
        Log.i(TAG, if (next) "monitoring paused ($reason)" else "monitoring resumed ($reason)")
        listeners.forEach { it(next) }
        save()
    }

    private fun save() {
        scope.launch {
            saving.withLock {
                runCatching { settings.saveConsentState(withdrawn, pauseEpoch, resumedAtMs) }
                runCatching { settings.savePlanPause(plan.paused, plan.version) }
            }
        }
    }

    private companion object {
        const val TAG = "ConsentState"
    }
}
