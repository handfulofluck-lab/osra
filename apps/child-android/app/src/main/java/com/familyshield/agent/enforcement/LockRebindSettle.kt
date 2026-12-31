package com.familyshield.agent.enforcement

import android.content.Context
import android.content.Intent
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.provider.Settings
import com.familyshield.agent.commands.LockActivity
import com.familyshield.agent.di.WorkerEntryPoint
import com.familyshield.agent.recovery.WatchdogNetworkSnapshot
import com.familyshield.agent.services.AccessibilityMonitorService
import dagger.hilt.android.EntryPointAccessors
import java.util.concurrent.atomic.AtomicLong
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Deferred
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.async
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.withTimeoutOrNull

/**
 * #1085 (osra-security#76, 7136981278; lead 8244836921 and 8245448905; Ahmed's key conditions 8245075024,
 * 8245363689 and 8245715530): a manual lock the parent already lifted must not come back when the accessibility
 * service starts again. Whichever comes first — a process start ([LockRebindProcessSettle.onProcessStart]) or the
 * accessibility service connecting ([LockRebindProcessSettle.onServiceStart]) — opens the one gate and asks the
 * server once for the process. The wait is at most one second on the running clock, only with a connection, and
 * not again on a second start within a minute. Without an answer in that time the stored lock is shown as today;
 * nothing opens because the phone is offline; an answer that arrives later lifts the shown lock then.
 */
object LockRebindSettlePolicy {
    /** Ahmed's limit: the lock may wait at most this long from the start, on the running clock. */
    const val WAIT_MS: Long = 1_000L

    /** A second start inside this window does not wait again: the stored lock is raised at once. */
    const val NO_SECOND_WAIT_MS: Long = 60_000L

    /** Only a stored manual lock is settled with the server, and only on a paired phone that has a server to ask. */
    fun shouldAsk(storedMode: String, paired: Boolean): Boolean =
        paired && storedMode == LockActivity.MODE_LOCKED

    /** The part of the one-second bound that is left, measured on the running clock, never negative. */
    fun waitRemainingMs(bindAtElapsedMs: Long, nowElapsedMs: Long): Long =
        (bindAtElapsedMs + WAIT_MS - nowElapsedMs).coerceAtLeast(0L)

    /**
     * Whether this start may hold the stored lock back for the server's answer: only with a connection, only
     * inside the one-second bound from the start, and not on a second start within a minute of a wait.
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
     * What a start does with the stored manual lock (Ahmed 8245715530 and 8246208754). The settle belongs to the
     * process:
     * - [SettleTrigger.PROCESS_START] (recovery at process start, [com.familyshield.agent.recovery.ServiceRecovery])
     *   settles once for the process ([ranThisProcess]); it runs before every poll.
     * - [SettleTrigger.SERVICE_START] (the accessibility service connecting) asks every time: the process can live
     *   for days (the location service) while the accessibility service stops and starts again, which is the case
     *   of #1085. [mayWait] keeps that to one wait a minute; inside the minute it raises at once and keeps listening.
     * - While a settle started by the process start runs, any later start in that second defers to it: the gate
     *   holds and that settle raises the stored lock at the bound or lifts it on the answer.
     * - While a settle started by the service runs, a second service start (the first service is gone) takes the
     *   gate over with its own token and raises the stored lock at once: a second start within a minute does not
     *   wait. Its own ask still lifts the shown lock when the answer arrives later.
     */
    fun action(
        trigger: SettleTrigger,
        storedMode: String,
        paired: Boolean,
        gateSettling: Boolean,
        gateOwnerIsService: Boolean,
        ranThisProcess: Boolean,
        mayWait: Boolean,
    ): SettleAction {
        if (!shouldAsk(storedMode, paired)) return SettleAction.NORMAL
        if (gateSettling) {
            return if (gateOwnerIsService && trigger == SettleTrigger.SERVICE_START) {
                SettleAction.TAKEOVER_NOW
            } else {
                SettleAction.DEFER
            }
        }
        if (ranThisProcess && trigger == SettleTrigger.PROCESS_START) return SettleAction.NORMAL
        return if (mayWait) SettleAction.START_WAIT else SettleAction.START_NOW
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

    /** How long after a handled Unlock the lift path will not raise the rule-based lock again. */
    const val UNLOCK_LIFT_WINDOW_MS: Long = 10_000L

    /**
     * #2610 repair (lead 8253704305 point 3): after a manual Lock is lifted the rule-based lock (bedtime) comes
     * back — except when the lift follows an Unlock the dispatcher has just handled: #1445 suppresses tonight's
     * bedtime for an Unlock issued in the active window, and the lift path must not raise it again (for example
     * when the rules were not cached yet at the moment the Unlock ran). Null means raise nothing.
     */
    fun shouldRaiseRuleLockAfterLift(ruleModeWithoutManual: String, unlockHandledAgoMs: Long?): String? {
        if (!LockEnforcementPolicy.isLockingMode(ruleModeWithoutManual)) return null
        if (unlockHandledAgoMs != null && unlockHandledAgoMs in 0L..UNLOCK_LIFT_WINDOW_MS) return null
        return ruleModeWithoutManual
    }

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

/** What starts (or finds running) a settle: a process start, or the accessibility service connecting. */
enum class SettleTrigger { PROCESS_START, SERVICE_START }

/** What a start does with the stored manual lock: see [LockRebindSettlePolicy.action]. */
enum class SettleAction { NORMAL, DEFER, START_WAIT, START_NOW, TAKEOVER_NOW }

/**
 * The one process-wide gate for the stored manual lock's settle (#1085). True while a start is settling the
 * parent's Lock with the server; every raise path in the process asks [isSettling] (through
 * [LockRebindSettlePolicy.raiseMode] / [StoredLockRaise]).
 *
 * The gate ends by itself: [begin] holds it for at most [LockRebindSettlePolicy.WAIT_MS] on the running clock,
 * whatever happens to the settle coroutine — a settle that is cancelled or never starts cannot keep the gate
 * closed (Ahmed 8245715530 point 1). A new start takes the gate over with its own token (point 2); an older
 * token's [end] no longer affects it.
 */
object LockRebindSettleGate {
    /** Running-clock source; replaced only by unit tests. */
    internal var clock: () -> Long = { SystemClock.elapsedRealtime() }

    private class Hold(val token: String, val expiresAtElapsedMs: Long)

    @Volatile private var hold: Hold? = null

    /**
     * Takes the gate for [token] and holds it for at most [holdMs] on the running clock. Always succeeds: there
     * is one gate and the latest start owns it.
     */
    @Synchronized
    fun begin(token: String, holdMs: Long = LockRebindSettlePolicy.WAIT_MS) {
        hold = Hold(token, clock() + holdMs.coerceAtLeast(0L))
    }

    /** Ends the settle of [token] only; a token that is not the current one leaves the gate as it is. */
    @Synchronized
    fun end(token: String) {
        if (hold?.token == token) hold = null
    }

    /** True only while the gate is held by a settle and its time limit on the running clock has not passed. */
    fun isSettling(): Boolean {
        val h = hold ?: return false
        return clock() < h.expiresAtElapsedMs
    }

    /** The token holding the gate now, or null when the gate is open (never taken, ended, or its time passed). */
    fun currentToken(): String? {
        val h = hold ?: return null
        return if (clock() < h.expiresAtElapsedMs) h.token else null
    }

    internal fun resetForTest() {
        hold = null
    }
}

/**
 * Remembers on the running clock when a start last waited for the server, so a second start within a minute
 * raises the stored lock at once. The running clock resets on a reboot; [LockRebindSettlePolicy.mayWait]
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
 * Settles one stored manual lock against the server's answer.
 *
 * [scope] is the long-lived process scope the ask runs in, so the one-second wait never cancels an ask that is
 * still on its way: the bound only decides to raise the stored lock, and the eventual answer still lifts it then.
 * [liftStoredLock] is called whenever an answer lifts the stored lock, also when this settle never showed it: the
 * caller then dismisses a page shown at the start and raises what holds without the parent's Lock (bedtime).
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
    private val log: (String) -> Unit = {},
) {
    suspend fun settle() {
        val ask: Deferred<Boolean> = scope.async {
            try {
                log("question sent")
                poll()
                log("answer read ok")
                true
            } catch (e: CancellationException) {
                throw e
            } catch (_: Exception) {
                log("answer read error")
                false
            }
        }
        var shown = false
        fun raiseStoredIfStillOurs() {
            if (!shown && currentLock() == targetLock) {
                shown = true
                log("lock raised")
                showStoredLock()
            }
        }
        // An answer lifted the stored lock. Whether or not this settle showed it, take down what was shown and look
        // once at what still holds without the parent's Lock (bedtime) — Ahmed 8246208754 point 2.
        fun liftNowGone() {
            if (currentLock() == null) {
                shown = false
                log("lifted")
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
                liftNowGone()
            } else {
                raiseStoredIfStillOurs()
            }
            return
        }

        // No answer inside the bound: the stored lock is shown now, as today, and the ask keeps listening.
        raiseStoredIfStillOurs()
        val answeredLater = ask.await()
        if (answeredLater && currentLock() == null) liftNowGone()
    }
}

/**
 * The process-owned settle (#1085, Ahmed 8245715530). One instance per process holds what only the process
 * knows — whether it already settled ([ranThisProcess]) and who owns the running settle ([ownerService]) — and
 * runs [LockRebindSettler]s in the process [scope], not in the service: a destroyed service cannot cancel the
 * ask, and its gate ends by itself at the bound even when nothing calls back.
 */
internal class LockRebindSettleCoordinator(
    private val scope: CoroutineScope,
    private val clock: () -> Long,
    private val connected: () -> Boolean,
    private val lastWaitStarted: () -> Long?,
    private val rememberWaitStarted: (Long) -> Unit,
    private val poll: suspend () -> Unit,
    private val currentLock: () -> String?,
    private val showStoredLock: () -> Unit,
    private val liftStoredLock: () -> Unit,
    private val endGate: (String) -> Unit = { token -> LockRebindSettleGate.end(token) },
    private val log: (String) -> Unit = {},
) {
    private val seq = AtomicLong()

    @Volatile private var ranThisProcess = false

    @Volatile private var ownerService = false

    /**
     * The token of the settle that owns the raise. A settle that was taken over never shows: when the old ask or
     * its bound passes later, the settle that took the gate over has already shown (or will), so the stored lock
     * is raised exactly once (Biso 8246849249 on the takeover row).
     */
    @Volatile private var ownerToken: String? = null

    /**
     * A process start or a service start asks what to do with the stored manual lock (trigger [SettleTrigger]).
     * Returns [SettleAction.NORMAL] when the caller raises as today; any other action means the settle has taken
     * this raise (waiting, showing now, taking the gate over, or already running and about to raise at its bound).
     */
    @Synchronized
    fun onTrigger(trigger: SettleTrigger, storedMode: String, paired: Boolean): SettleAction {
        val now = clock()
        val mayWait = LockRebindSettlePolicy.mayWait(connected(), now, now, lastWaitStarted())
        val action = LockRebindSettlePolicy.action(
            trigger = trigger,
            storedMode = storedMode,
            paired = paired,
            gateSettling = LockRebindSettleGate.isSettling(),
            gateOwnerIsService = ownerService,
            ranThisProcess = ranThisProcess,
            mayWait = mayWait,
        )
        if (action == SettleAction.NORMAL || action == SettleAction.DEFER) return action
        val target = currentLock() ?: return SettleAction.NORMAL
        ranThisProcess = true
        ownerService = trigger == SettleTrigger.SERVICE_START
        val token = "$target#${seq.incrementAndGet()}"
        ownerToken = token
        LockRebindSettleGate.begin(token, LockRebindSettlePolicy.WAIT_MS)
        val waitMs = if (action == SettleAction.START_WAIT) {
            rememberWaitStarted(now)
            LockRebindSettlePolicy.waitRemainingMs(now, clock())
        } else {
            0L
        }
        log("gate opened waitMs=$waitMs")
        launch(token, target, waitMs)
        return action
    }

    private fun launch(token: String, target: String, waitMs: Long) {
        scope.launch {
            try {
                LockRebindSettler(
                    scope = scope,
                    targetLock = target,
                    currentLock = currentLock,
                    poll = poll,
                    showStoredLock = {
                        endGate(token)
                        if (ownerToken == token) showStoredLock()
                    },
                    liftStoredLock = {
                        endGate(token)
                        liftStoredLock()
                    },
                    waitMs = waitMs,
                    log = log,
                ).settle()
            } finally {
                endGate(token)
                log("gate ended")
            }
        }
    }
}

/**
 * #1085: the Android side of the process-owned settle. Both starts call it — the accessibility service at bind
 * ([onServiceStart]) and the process-start recovery ([onProcessStart], from [com.familyshield.agent.recovery.ServiceRecovery])
 * — and returns true when the settle has taken the raise (waiting, showing now, taking the gate over or already
 * running for this process); false means no settle runs and the caller raises the stored lock as today. Both
 * callers always go through the gated raise afterwards (Ahmed 8246208754 point 2): during the settle it returns
 * bedtime at once, or nothing for the parent's Lock. When the bound service is connected the stored lock is raised
 * and a late lift dismissed through it (same paths as an accessibility event); without it the stored lock is
 * started directly, with the same rule as the recovery (overlay app-op or bound service).
 */
object LockRebindProcessSettle {
    private const val TAG = "LockRebindSettle"
    private val main = Handler(Looper.getMainLooper())
    private val processScope = CoroutineScope(SupervisorJob() + Dispatchers.Default)
    private val lock = Any()

    @Volatile private var coordinator: LockRebindSettleCoordinator? = null

    /** The accessibility service is connecting: take the settle if the process has not settled yet. */
    fun onServiceStart(context: Context): Boolean = settle(context.applicationContext, SettleTrigger.SERVICE_START)

    /** A process start (recovery): take the settle if no service start has yet, once for the process. */
    fun onProcessStart(context: Context): Boolean = settle(context.applicationContext, SettleTrigger.PROCESS_START)

    private fun settle(app: Context, trigger: SettleTrigger): Boolean {
        val stored = LockState.mode(app)
        val paired = runCatching {
            EntryPointAccessors.fromApplication(app, WorkerEntryPoint::class.java)
                .agentSettings()
                .isManagedWhenAlreadyActiveSync()
        }.getOrDefault(false)
        if (!LockRebindSettlePolicy.shouldAsk(stored, paired)) return false
        val coordinator = synchronized(lock) { coordinatorFor(app) } ?: return false
        return coordinator.onTrigger(trigger, stored, paired) != SettleAction.NORMAL
    }

    private fun coordinatorFor(app: Context): LockRebindSettleCoordinator? {
        coordinator?.let { return it }
        val entry = runCatching { EntryPointAccessors.fromApplication(app, WorkerEntryPoint::class.java) }.getOrNull() ?: return null
        val poller = runCatching { entry.commandPoller() }.getOrNull() ?: return null
        val created = LockRebindSettleCoordinator(
            scope = processScope,
            clock = { SystemClock.elapsedRealtime() },
            connected = {
                runCatching { WatchdogNetworkSnapshot.read(app).hasUnderlyingInternetTransport }.getOrDefault(false)
            },
            lastWaitStarted = { LockRebindWaitMemory.lastWaitStartedElapsed(app) },
            rememberWaitStarted = { elapsed -> LockRebindWaitMemory.rememberWaitStarted(app, elapsed) },
            poll = { poller.pollOnce() },
            currentLock = { lockIdentity(app) },
            showStoredLock = { main.post { raiseStoredNow(app) } },
            liftStoredLock = { main.post { dismissLateLiftedNow(app) } },
            // #2610 repair (lead 8253704305 point 2): four log lines for the A33 row — gate opened, question sent,
            // answer read, lock raised or lifted (and gate ended); fixed words only, no child data.
            log = { line -> runCatching { android.util.Log.i(TAG, line) } },
        )
        coordinator = created
        return created
    }

    private fun lockIdentity(app: Context): String? = LockRebindSettlePolicy.identity(
        LockState.mode(app),
        LockState.sinceMs(app),
        LockState.issuedAtMs(app),
    )

    /** On the main thread, gate already ended for the settle: raise the stored lock the way it is raised today. */
    private fun raiseStoredNow(app: Context) {
        if (AccessibilityMonitorService.raiseStoredLockNow()) return
        val stored = LockState.mode(app)
        if (LockEnforcementPolicy.isLockingMode(stored)) showDirect(app, stored)
    }

    /** On the main thread: a late answer lifted the stored lock; bedtime stays, otherwise the overlay is dismissed. */
    private fun dismissLateLiftedNow(app: Context) {
        if (AccessibilityMonitorService.dismissLateLiftedNow()) return
        if (LockState.mode(app) == LockActivity.MODE_LOCKED) return
        val ruleLock = runCatching { ruleLockModeWithoutManual(app) }.getOrNull()
        val raise = ruleLock?.let {
            LockRebindSettlePolicy.shouldRaiseRuleLockAfterLift(it, BedtimeLockOverrideStore.unlockHandledAgoMs(app))
        }
        if (raise != null && LockEnforcementPolicy.isLockingMode(raise)) {
            showDirect(app, raise)
            return
        }
        if (!LockActivity.isShowing) return
        runCatching {
            app.startActivity(
                Intent(app, LockActivity::class.java)
                    .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                    .putExtra(LockActivity.EXTRA_MODE, LockActivity.MODE_UNLOCK),
            )
        }
    }

    private fun ruleLockModeWithoutManual(app: Context): String {
        val entry = EntryPointAccessors.fromApplication(app, WorkerEntryPoint::class.java)
        return BedtimeLockOverrideStore.ruleModeWithoutManualLock(
            context = app,
            rules = entry.ruleRepository(),
            settings = entry.agentSettings(),
            consent = entry.consentState(),
        )
    }

    private fun showDirect(app: Context, mode: String) {
        // Same rule as ServiceRecovery.showLock: no background launch without the overlay app-op or a bound service.
        val canLaunch = Settings.canDrawOverlays(app) || AccessibilityMonitorService.isRunning
        if (!canLaunch) return
        runCatching {
            app.startActivity(
                Intent(app, LockActivity::class.java)
                    .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_REORDER_TO_FRONT)
                    .putExtra(LockActivity.EXTRA_MODE, mode),
            )
        }
    }
}
