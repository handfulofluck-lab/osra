package com.familyshield.agent.enforcement

import android.content.Context
import com.familyshield.agent.commands.LockActivity

/**
 * #287 (osra-security#287), Android part (b): the parent's current Lock decision, carried in the device's poll
 * answer header `X-Lock-Decision: {"state","revision","decidedAt"}` (server part (a), draft #2615). The revision is
 * the server's own time of the decision, in epoch milliseconds (the createdAt of the Lock/Unlock command).
 *
 * The phone's rules (lead 8249331435 accepting the design 8249285286; Ahmed 8247687361):
 * - Missing, malformed or older-or-equal revision: nothing changes (an old server, a record gap, an old answer).
 * - `locked` never locks on its own: it only moves the stored revision forward, so an older `unlocked` cannot open
 *   the phone later. Raising a Lock stays the command's job.
 * - `unlocked` lifts only the parent's own manual Lock, and only when it is later than that Lock's own server time
 *   (`LockState.issuedAtMs`, stored by #2610). A Lock with no server time (stored before the app update) is never
 *   opened by an old answer; a fresh Unlock from the parent opens it as today.
 * - The lift takes the manual Lock away only; bedtime, school hours, daily limit and blocked apps are worked out
 *   again at once through the #2610 lift path (LockRebindProcessSettle.onManualLockLifted).
 * - The store is keyed to the pairing's device id; a new pairing starts with no decision.
 */
data class ParentLockDecision(val state: String, val revision: Long) {
    companion object {
        const val STATE_LOCKED = "locked"
        const val STATE_UNLOCKED = "unlocked"
    }
}

enum class LockDecisionAction { IGNORE, RECORD_ONLY, LIFT_MANUAL_LOCK }

object LockDecisionPolicy {
    private val STATE_FIELD = Regex("\"state\"\\s*:\\s*\"(locked|unlocked)\"")
    private val REVISION_FIELD = Regex("\"revision\"\\s*:\\s*(\\d+)")

    /**
     * Parses the poll answer's header value without a JSON library (plain JVM-testable): null on anything missing
     * or malformed — doubt means nothing changes.
     */
    fun parse(headerValue: String?): ParentLockDecision? {
        val value = headerValue?.trim()
        if (value.isNullOrEmpty() || !value.startsWith("{") || !value.endsWith("}")) return null
        val state = STATE_FIELD.find(value)?.groupValues?.get(1) ?: return null
        val revision = REVISION_FIELD.find(value)?.groupValues?.get(1)?.toLongOrNull() ?: return null
        if (revision <= 0L || revision == Long.MAX_VALUE) return null
        return ParentLockDecision(state, revision)
    }

    /**
     * What one answer does, given what this pairing already holds ([storedRevision] = the later of the last
     * recorded decision and any local end's watermark), the stored manual Lock's mode and its own server time
     * [lockIssuedAtMs] (null when the Lock predates the update).
     */
    fun decide(
        storedRevision: Long,
        decision: ParentLockDecision,
        lockMode: String,
        lockIssuedAtMs: Long?,
    ): LockDecisionAction {
        if (decision.revision <= storedRevision) return LockDecisionAction.IGNORE
        if (decision.state == ParentLockDecision.STATE_LOCKED) return LockDecisionAction.RECORD_ONLY
        if (lockMode != LockActivity.MODE_LOCKED) return LockDecisionAction.RECORD_ONLY
        if (lockIssuedAtMs == null) return LockDecisionAction.RECORD_ONLY
        return if (decision.revision > lockIssuedAtMs) LockDecisionAction.LIFT_MANUAL_LOCK else LockDecisionAction.RECORD_ONLY
    }
}

/** The decision last recorded for this pairing on the phone, and the local end's watermark. */
object LockDecisionStore {
    private const val PREFS = "osra_lock_decision"
    private const val KEY_DEVICE = "device_id"
    private const val KEY_STATE = "state"
    private const val KEY_REVISION = "revision_ms"
    private const val KEY_LOCAL_END = "local_end_ms"

    data class Stored(val state: String?, val revision: Long, val localEnd: Long) {
        /** The revision the phone holds: the later of the last recorded decision and any local end. */
        val watermark: Long get() = maxOf(revision, localEnd)
    }

    /** Loads what [deviceId] holds; anything stored for another pairing is dropped (a new pairing starts clean). */
    fun load(context: Context, deviceId: String): Stored {
        val prefs = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
        val storedDevice = prefs.getString(KEY_DEVICE, null)
        if (storedDevice != deviceId) {
            if (storedDevice != null) prefs.edit().clear().apply()
            return Stored(null, 0L, 0L)
        }
        return Stored(
            prefs.getString(KEY_STATE, null),
            prefs.getLong(KEY_REVISION, 0L),
            prefs.getLong(KEY_LOCAL_END, 0L),
        )
    }

    /** Records an answer's revision for [deviceId]; never moves backwards. */
    fun record(context: Context, deviceId: String, state: String, revision: Long) {
        val current = load(context, deviceId)
        if (revision <= current.revision) {
            context.getSharedPreferences(PREFS, Context.MODE_PRIVATE).edit().putString(KEY_DEVICE, deviceId).apply()
            return
        }
        context.getSharedPreferences(PREFS, Context.MODE_PRIVATE).edit()
            .putString(KEY_DEVICE, deviceId)
            .putString(KEY_STATE, state)
            .putLong(KEY_REVISION, revision)
            .apply()
    }

    /** A local end (the phone's own automatic end) is effective at once and across a reboot while its report is pending. */
    fun rememberLocalEnd(context: Context, deviceId: String, endedRevisionMs: Long) {
        val current = load(context, deviceId)
        val next = maxOf(current.localEnd, endedRevisionMs)
        context.getSharedPreferences(PREFS, Context.MODE_PRIVATE).edit()
            .putString(KEY_DEVICE, deviceId)
            .putLong(KEY_LOCAL_END, next)
            .apply()
    }

    fun clear(context: Context) {
        context.getSharedPreferences(PREFS, Context.MODE_PRIVATE).edit().clear().apply()
    }
}

/** Applies one poll answer to the phone (part (b)). */
object LockDecisionApplier {
    /** The wire header of the server part (a), draft #2615. */
    const val HEADER = "X-Lock-Decision"

    /**
     * Called with each successful poll answer. Returns the action taken (for tests and logs; no text is logged).
     */
    fun onPollAnswer(
        context: Context,
        deviceId: String,
        headerValue: String?,
        liftManualLock: () -> Unit,
    ): LockDecisionAction {
        val decision = LockDecisionPolicy.parse(headerValue) ?: return LockDecisionAction.IGNORE
        val stored = LockDecisionStore.load(context, deviceId)
        val action = LockDecisionPolicy.decide(
            storedRevision = stored.watermark,
            decision = decision,
            lockMode = LockState.mode(context),
            lockIssuedAtMs = LockState.issuedAtMs(context),
        )
        if (action == LockDecisionAction.IGNORE) return action
        LockDecisionStore.record(context, deviceId, decision.state, decision.revision)
        if (action == LockDecisionAction.LIFT_MANUAL_LOCK) {
            runCatching { liftManualLock() }
            // The manual Lock is gone: dismiss what was shown and raise what still holds without it (bedtime, …).
            LockRebindProcessSettle.onManualLockLifted(context)
        }
        return action
    }
}
