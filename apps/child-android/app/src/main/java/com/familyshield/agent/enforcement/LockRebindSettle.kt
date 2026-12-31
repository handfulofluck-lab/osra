package com.familyshield.agent.enforcement

import android.content.Context
import com.familyshield.agent.commands.LockActivity
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Deferred
import kotlinx.coroutines.async
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.withTimeoutOrNull

/**
 * #1085 (osra-security#76, 7136981278; lead 8244836921; Ahmed's key conditions 8245075024 and 8245363689):
 * a manual lock the parent already lifted must not come back when the accessibility service starts again.
 * At the service start, with a manual lock stored on a paired phone, the stored lock is settled with the
 * server's answer before it is raised — at most one second, only with a connection, once per start, and not
 * on a second start within a minute. Without an answer in that time the stored lock is shown as today;
 * nothing opens because the phone is offline; an answer that arrives later lifts the shown lock then.
 */
object LockRebindSettlePolicy {
    /** Ahmed's limit: the lock may wait at most this long from the start of the service, on the running clock. */
    const val WAIT_MS: Long = 1_000L

    /** A second service start inside this window does not wait again: the stored lock is raised at once. */
    const val NO_SECOND_WAIT_MS: Long = 60_000L

    /** Only a stored manual lock is settled with the server, and only on a paired phone that has a server to ask. */
    fun shouldAsk(storedMode: String, paired: Boolean): Boolean =
        paired && storedMode == LockActivity.MODE_LOCKED

    /** The part of the one-second bound that is left, measured on the running clock, never negative. */
    fun waitRemainingMs(bindAtElapsedMs: Long, nowElapsedMs: Long): Long =
        (bindAtElapsedMs + WAIT_MS - nowElapsedMs).coerceAtLeast(0L)

    /**
     * Whether this service start may hold the stored lock back for the server's answer: only with a
     * connection, only inside the one-second bound from the start, and not on a second start within a minute.
     * [lastWaitStartedElapsedMs] is on the running clock; a stored value above [nowElapsedMs] comes from
     * before a reboot and blocks nothing.
     */
    fun mayWait(connected: Boolean, bindAtElapsedMs: Long, nowElapsedMs: Long, lastWaitStartedElapsedMs: Long?): Boolean {
        if (!connected) return false
        if (waitRemainingMs(bindAtElapsedMs, nowElapsedMs) <= 0L) return false
        val last = lastWaitStartedElapsedMs ?: return true
        if (last > nowElapsedMs) return true
        return nowElapsedMs - last >= NO_SECOND_WAIT_MS
    }

    /**
     * The one gate every path that can raise a stored lock asks (accessibility events, ACTION_USER_PRESENT,
     * the shade fallback, process-start recovery, the boot receiver). While the stored manual lock is being
     * settled, the parent's Lock is held back — but what holds without the parent's Lock is raised at once:
     * if bedtime (or any rule-based lock) holds without it, that mode is returned. Returns null when nothing
     * may be raised now. Outside the settle, and for every mode that is not the parent's Lock, the effective
     * mode stands.
     */
    fun raiseMode(effectiveMode: String, ruleModeWithoutManual: String, settling: Boolean): String? {
        if (!LockEnforcementPolicy.isLockingMode(effectiveMode)) return effectiveMode
        if (!settling || effectiveMode != LockActivity.MODE_LOCKED) return effectiveMode
        return if (LockEnforcementPolicy.isLockingMode(ruleModeWithoutManual)) ruleModeWithoutManual else null
    }

    /**
     * The same gate for the raise paths outside the accessibility service, which start from the stored state
     * [storedMode]: during the settle only the parent's Lock is held back; bedtime stored or rule-locked mode
     * stands, and a null means raise nothing now.
     */
    fun raiseStoredMode(storedMode: String, ruleModeWithoutManual: String, settling: Boolean): String? =
        raiseMode(storedMode, ruleModeWithoutManual, settling)

    /**
     * Identity of the stored manual lock (its store time and the server issue time of the Lock command, when
     * known), so a late answer can tell the lock it was asked about from a newer one. Null for any other mode.
     */
    fun identity(mode: String, sinceMs: Long, issuedAtMs: Long?): String? =
        if (mode == LockActivity.MODE_LOCKED) "$sinceMs:${issuedAtMs ?: 0L}" else null

    /**
     * Whether an Unlock or legacy Resume, issued by the server at [commandIssuedAtMs], may lift the stored lock
     * issued at [lockIssuedAtMs]. Only a clear, newer answer lifts: an Unlock older than the stored Lock lifts
     * nothing, so a late answer (or a redelivered one) cannot take down a newer Lock. When either time is
     * unknown the old rule stands.
     */
    fun unlockLifts(lockIssuedAtMs: Long?, commandIssuedAtMs: Long?): Boolean {
        if (lockIssuedAtMs == null || commandIssuedAtMs == null) return true
        return commandIssuedAtMs >= lockIssuedAtMs
    }
}

/**
 * The one process-wide gate for the stored manual lock's settle (#1085). True while a service start is settling
 * the parent's Lock with the server; every raise path in the process asks [isSettling] (through
 * [LockRebindSettlePolicy.raiseMode] / [StoredLockRaise]). One settle at a time; its token keeps an older settle's
 * late answer from ending a newer one.
 */
object LockRebindSettleGate {
    @Volatile private var target: String? = null

    /** Starts a settle for [token] unless one is already running; false when another runs. */
    @Synchronized
    fun begin(token: String): Boolean {
        if (target != null) return false
        target = token
        return true
    }

    /** Ends the settle of [token] only; a token that is not the current one leaves the gate as it is. */
    @Synchronized
    fun end(token: String) {
        if (target == token) target = null
    }

    fun isSettling(): Boolean = target != null

    fun currentToken(): String? = target
}

/**
 * Remembers on the running clock when a service start last waited for the server, so a second start within a
 * minute raises the stored lock at once. The running clock resets on a reboot; [LockRebindSettlePolicy.mayWait]
 * treats an older value (above now) as no block.
 */
internal object LockRebindWaitMemory {
    private const val PREFS = "osra_lock_rebind_settle"
    private const val KEY_LAST_WAIT_ELAPSED = "last_wait_started_elapsed_ms"

    fun lastWaitStartedElapsed(context: Context): Long? = runCatching {
        context.getSharedPreferences(PREFS, Context.MODE_PRIVATE).getLong(KEY_LAST_WAIT_ELAPSED, 0L).takeIf { it > 0L }
    }.getOrNull()

    fun rememberWaitStarted(context: Context, elapsedMs: Long) {
        runCatching {
            context.getSharedPreferences(PREFS, Context.MODE_PRIVATE).edit()
                .putLong(KEY_LAST_WAIT_ELAPSED, elapsedMs).apply()
        }
    }
}

/**
 * The raise paths outside the accessibility service — process-start recovery ([com.familyshield.agent.recovery.ServiceRecovery],
 * also run from the command poll, telemetry, revival and admin receivers) and [com.familyshield.agent.receivers.BootReceiver] —
 * ask this one gate before a stored lock is started. During the settle they raise nothing for the parent's manual
 * Lock, while a bedtime lock that holds without it is raised at once; otherwise the stored mode stands as today.
 */
object StoredLockRaise {
    /** The mode to raise now from [context]'s stored state, or null when the settle holds it back. */
    fun modeToRaiseNow(context: Context, ruleModeWithoutManual: () -> String): String? {
        val stored = LockState.mode(context)
        if (!LockEnforcementPolicy.isLockingMode(stored) || stored != LockActivity.MODE_LOCKED || !LockRebindSettleGate.isSettling()) {
            return stored
        }
        val withoutManual = runCatching(ruleModeWithoutManual).getOrNull() ?: return null
        return LockRebindSettlePolicy.raiseStoredMode(stored, withoutManual, settling = true)
    }
}

/**
 * Settles one stored manual lock at a service start against the server's answer.
 *
 * [scope] is the long-lived scope the ask runs in, so the one-second wait never cancels an ask that is still on
 * its way: the bound only decides to raise the stored lock, and the eventual answer still lifts it then.
 * [poll] is the command fetch: it returns when the server answered (a waiting Unlock newer than the stored lock
 * has then already cleared the stored lock through the dispatcher), and throws when no answer came.
 * [targetLock] is the identity of the stored lock at the start; [currentLock] the stored one now, null when
 * none or when it is no longer the manual lock. [waitMs] is the part of the one-second bound left at the start
 * (0 = no wait: raise at once, keep listening).
 */
internal class LockRebindSettler(
    private val scope: CoroutineScope,
    private val targetLock: String,
    private val currentLock: () -> String?,
    private val poll: suspend () -> Unit,
    private val showStoredLock: () -> Unit,
    private val liftStoredLock: () -> Unit,
    private val waitMs: Long,
) {
    suspend fun settle() {
        val ask: Deferred<Boolean> = scope.async {
            try {
                poll()
                true
            } catch (e: CancellationException) {
                throw e
            } catch (_: Exception) {
                false
            }
        }
        var shown = false
        fun raiseStoredIfStillOurs() {
            if (!shown && currentLock() == targetLock) {
                shown = true
                showStoredLock()
            }
        }
        fun liftIfShownAndGone() {
            if (shown && currentLock() == null) {
                shown = false
                liftStoredLock()
            }
        }

        // Wait for the answer only inside what is left of the one-second bound, without cancelling the ask.
        val answeredInTime = if (waitMs > 0L) {
            withTimeoutOrNull(waitMs) { ask.join(); true } ?: false
        } else false
        currentCoroutineContext().ensureActive()

        if (answeredInTime || ask.isCompleted) {
            // The server answered (or the ask failed) inside the wait: the stored lock is raised now if it is
            // still ours; nothing is raised when the answer lifted it; a newer lock is left as it is.
            if (currentLock() == null) {
                liftIfShownAndGone()
            } else {
                raiseStoredIfStillOurs()
            }
            return
        }

        // No answer inside the bound: the stored lock is shown now, as today, and the ask keeps listening.
        raiseStoredIfStillOurs()
        val answeredLater = ask.await()
        if (answeredLater && currentLock() == null) liftIfShownAndGone()
    }
}
