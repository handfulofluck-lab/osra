package com.familyshield.agent.enforcement

import android.content.Context
import com.familyshield.agent.commands.LockActivity
import java.time.Instant

/**
 * #287 (osra-security#287), Android part (b): the parent's current Lock decision, carried in the device's poll
 * answer header `X-Lock-Decision: {"state","revision","decidedAt"}` (server part (a), draft #2615). The revision is
 * the server's own time of the decision, in epoch milliseconds (the createdAt of the Lock/Unlock command).
 *
 * The phone's rules (lead 8249331435 accepting the design 8249285286; Ahmed 8247687361, 8249529190; Codex
 * 8249694355, 8249668239; Ahmed 8249863118):
 * - The answer's commands run first, its decision field afterwards (Ahmed 8249529190 point 1): a higher revision
 *   never makes the phone skip a command.
 * - The answer belongs to the pairing that asked: the device is noted before the request and compared again when
 *   the answer is applied; only a successful answer counts (Ahmed point 4).
 * - Strict decoding: duplicate keys, non-integral or unsafe numbers, a state outside locked/unlocked, a
 *   `decidedAt` that is not the revision instant, or a revision more than [LockDecisionPolicy.MAX_FUTURE_SKEW_MS]
 *   ahead of the answer's own server time are all malformed -> unknown, nothing changes.
 * - Missing, malformed or older-or-equal revision: nothing changes (an old server, a record gap, an old answer).
 *   "Later" is strictly later: the same number changes nothing.
 * - `locked` never locks on its own: it only moves the stored revision forward, so an older `unlocked` cannot open
 *   the phone later. Raising a Lock stays the command's job. After the end of protection an old `locked` answer
 *   therefore cannot lock again either.
 * - `unlocked` lifts only the parent's own manual Lock, and only when it is later than that Lock's own server time
 *   (`LockState.issuedAtMs`, stored by #2610). A Lock with no server time (stored before the app update) is never
 *   opened by an old answer; a fresh Unlock from the parent opens it as today.
 * - Read, compare and lift are one step under [LockState.withWriteLock], the lock every write of the stored Lock
 *   takes, so a new Lock arriving by push in between stays (Ahmed point 2). Lift first, then store the number
 *   (Ahmed point 3): a failed lift records nothing, so the next identical answer tries again.
 * - The lift takes the manual Lock away only; bedtime, school hours, daily limit and blocked apps are worked out
 *   again at once through the #2610 lift path (LockRebindProcessSettle.onManualLockLifted).
 * - There is no local end on Android: the parent PIN only opens; the Lock ends by a command, by the end of
 *   protection or with the pairing, and the server knows all three (Ahmed 8249863118 point 2).
 * - The store is keyed to the pairing's device id; a new pairing starts with no decision and another pairing's
 *   store is never cleared by a delayed answer (Codex 8249694355).
 */
data class ParentLockDecision(val state: String, val revision: Long) {
    companion object {
        const val STATE_LOCKED = "locked"
        const val STATE_UNLOCKED = "unlocked"
    }
}

enum class LockDecisionAction { IGNORE, RECORD_ONLY, LIFT_MANUAL_LOCK }

object LockDecisionPolicy {
    /** A revision further ahead of the answer's own server time than this is malformed (Ahmed 8249529190 point 5). */
    const val MAX_FUTURE_SKEW_MS: Long = 5 * 60 * 1000L

    /** The largest integer a JSON consumer can tell apart exactly (2^53 - 1); a revision above it is malformed. */
    const val MAX_SAFE_REVISION: Long = 9_007_199_254_740_991L

    private val INTEGER_LITERAL = Regex("^(0|[1-9][0-9]*)$")
    private val HEX4 = Regex("^[0-9a-fA-F]{4}$")
    private val DECIDED_AT_UTC = Regex("""^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}\.\d{3}Z$""")

    private class Field(val text: String, val isString: Boolean)

    /**
     * Decodes the header value strictly without a JSON library (plain JVM-testable): a flat JSON object whose
     * `state` and `decidedAt` are strings and whose `revision` is a non-negative integer literal; duplicate keys,
     * nested values, trailing text and escapes that are not standard JSON are refused. Null on anything malformed
     * — doubt means nothing changes. [serverTimeMs] is the answer's own server time (the HTTP `Date`, through
     * `ServerClock`), when readable; a revision more than [MAX_FUTURE_SKEW_MS] ahead of it is malformed.
     */
    fun parse(headerValue: String?, serverTimeMs: Long? = null): ParentLockDecision? {
        val raw = headerValue?.trim()
        val fields = decodeFlatObject(raw) ?: return null
        val state = fields["state"]?.takeIf { it.isString }?.text ?: return null
        if (state != ParentLockDecision.STATE_LOCKED && state != ParentLockDecision.STATE_UNLOCKED) return null
        val revisionField = fields["revision"] ?: return null
        if (revisionField.isString || !INTEGER_LITERAL.matches(revisionField.text)) return null
        val revision = revisionField.text.toLongOrNull() ?: return null
        if (revision <= 0L || revision > MAX_SAFE_REVISION) return null
        val decidedAt = fields["decidedAt"]?.takeIf { it.isString }?.text ?: return null
        if (!DECIDED_AT_UTC.matches(decidedAt)) return null
        val decidedInstant = try {
            Instant.parse(decidedAt)
        } catch (_: java.time.format.DateTimeParseException) {
            return null
        }
        if (decidedInstant.toEpochMilli() != revision) return null
        if (serverTimeMs != null && revision > serverTimeMs + MAX_FUTURE_SKEW_MS) return null
        return ParentLockDecision(state, revision)
    }

    /** A flat JSON object of string or number values; null on anything else, including a repeated key. */
    private fun decodeFlatObject(raw: String?): Map<String, Field>? {
        if (raw == null || raw.length < 2 || raw[0] != '{' || raw[raw.length - 1] != '}') return null
        val fields = HashMap<String, Field>()
        var i = 1
        fun skipWhitespace() {
            while (i < raw.length - 1 && raw[i].isWhitespace()) i++
        }
        fun readString(): String? {
            if (i >= raw.length || raw[i] != '"') return null
            i++
            val out = StringBuilder()
            while (i < raw.length) {
                val c = raw[i++]
                when {
                    c == '"' -> return out.toString()
                    c == '\\' -> {
                        if (i >= raw.length) return null
                        when (val e = raw[i++]) {
                            '"' -> out.append('"')
                            '\\' -> out.append('\\')
                            '/' -> out.append('/')
                            'b' -> out.append('\b')
                            'f' -> out.append('\u000C')
                            'n' -> out.append('\n')
                            'r' -> out.append('\r')
                            't' -> out.append('\t')
                            'u' -> {
                                if (i + 4 > raw.length) return null
                                val hex = raw.substring(i, i + 4)
                                if (!HEX4.matches(hex)) return null
                                out.append(hex.toInt(16).toChar())
                                i += 4
                            }
                            else -> return null
                        }
                    }
                    c < ' ' -> return null
                    else -> out.append(c)
                }
            }
            return null
        }
        skipWhitespace()
        if (i == raw.length - 1) return fields
        while (true) {
            skipWhitespace()
            val key = readString() ?: return null
            if (fields.containsKey(key)) return null
            skipWhitespace()
            if (i >= raw.length - 1 || raw[i] != ':') return null
            i++
            skipWhitespace()
            if (i >= raw.length - 1) return null
            if (raw[i] == '"') {
                val value = readString() ?: return null
                fields[key] = Field(value, true)
            } else {
                val start = i
                while (i < raw.length - 1 && (raw[i].isDigit() || raw[i] == '-' || raw[i] == '.' || raw[i] == 'e' || raw[i] == 'E')) i++
                if (i == start) return null
                fields[key] = Field(raw.substring(start, i), false)
            }
            skipWhitespace()
            if (i == raw.length - 1) return fields
            if (i >= raw.length - 1 || raw[i] != ',') return null
            i++
        }
    }

    /**
     * What one answer does, given what this pairing already holds ([storedRevision]) and the stored manual Lock's
     * mode and own server time [lockIssuedAtMs] (null when the Lock predates the update).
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

/** The decision last recorded for this pairing on the phone. */
object LockDecisionStore {
    private const val PREFS = "osra_lock_decision"
    private const val KEY_DEVICE = "device_id"
    private const val KEY_STATE = "state"
    private const val KEY_REVISION = "revision_ms"

    data class Stored(val state: String?, val revision: Long)

    /**
     * What [deviceId] holds. Deliberately never clears anything: a delayed answer for the old pairing must not wipe
     * the new pairing's store (Codex 8249694355); a different device id simply starts from nothing.
     */
    fun load(context: Context, deviceId: String): Stored {
        val prefs = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
        if (prefs.getString(KEY_DEVICE, null) != deviceId) return Stored(null, 0L)
        return Stored(prefs.getString(KEY_STATE, null), prefs.getLong(KEY_REVISION, 0L))
    }

    /** Records an answer's revision for [deviceId]; never moves backwards. */
    fun record(context: Context, deviceId: String, state: String, revision: Long) {
        val prefs = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
        val sameDevice = prefs.getString(KEY_DEVICE, null) == deviceId
        if (sameDevice && revision <= prefs.getLong(KEY_REVISION, 0L)) return
        prefs.edit()
            .putString(KEY_DEVICE, deviceId)
            .putString(KEY_STATE, state)
            .putLong(KEY_REVISION, revision)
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
     * Called with each successful poll answer, after its commands were dispatched. Returns the action taken (for
     * tests and logs; no text is logged).
     *
     * @param serverTimeMs the answer's own server time (HTTP `Date` through `ServerClock`), null when unreadable.
     * @param isLivePairing whether the pairing that asked is still the live one now (device id compared).
     * @param liftManualLock clears the parent's manual Lock; success is the manual Lock being gone afterwards.
     * @param onLifted after a successful lift: takes the shown page down and raises what still holds without it.
     */
    fun onPollAnswer(
        context: Context,
        deviceId: String,
        headerValue: String?,
        serverTimeMs: Long? = null,
        isLivePairing: () -> Boolean = { true },
        liftManualLock: () -> Unit,
        onLifted: () -> Unit = { LockRebindProcessSettle.onManualLockLifted(context) },
    ): LockDecisionAction {
        val decision = LockDecisionPolicy.parse(headerValue, serverTimeMs) ?: return LockDecisionAction.IGNORE
        if (!isLivePairing()) return LockDecisionAction.IGNORE
        val action = LockState.withWriteLock {
            val stored = LockDecisionStore.load(context, deviceId)
            when (val decided = LockDecisionPolicy.decide(
                storedRevision = stored.revision,
                decision = decision,
                lockMode = LockState.mode(context),
                lockIssuedAtMs = LockState.issuedAtMs(context),
            )) {
                LockDecisionAction.IGNORE -> LockDecisionAction.IGNORE
                LockDecisionAction.RECORD_ONLY -> {
                    LockDecisionStore.record(context, deviceId, decision.state, decision.revision)
                    LockDecisionAction.RECORD_ONLY
                }
                LockDecisionAction.LIFT_MANUAL_LOCK -> {
                    val cleared = runCatching { liftManualLock() }.isSuccess &&
                        LockState.mode(context) != LockActivity.MODE_LOCKED
                    if (!cleared) {
                        // Lift first, then store the number: nothing is recorded here, so the identical answer
                        // arriving again tries the lift again instead of being ignored as already seen.
                        LockDecisionAction.IGNORE
                    } else {
                        LockDecisionStore.record(context, deviceId, decision.state, decision.revision)
                        LockDecisionAction.LIFT_MANUAL_LOCK
                    }
                }
            }
        }
        if (action == LockDecisionAction.LIFT_MANUAL_LOCK) onLifted()
        return action
    }
}
