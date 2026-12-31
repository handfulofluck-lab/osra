package com.familyshield.agent.enforcement

import android.content.Context
import com.familyshield.agent.data.AgentSettings
import com.familyshield.agent.data.ConsentState
import com.familyshield.agent.data.RuleEngine
import com.familyshield.agent.data.RuleRepository
import com.familyshield.agent.network.dto.RuleSetDto
import com.familyshield.agent.setup.SetupCompletionStore
import java.time.Duration
import java.time.Instant
import java.time.LocalDateTime
import java.time.LocalTime
import java.time.ZonedDateTime

/**
 * #1445: Pure JVM policy turning a child's scheduled bedtime window into a full-screen lock
 * (`MODE_BEDTIME`) via `LockActivity` (with Emergency call, Call a parent, and `alwaysAllowedApps`
 * shortcuts), while preserving:
 * - Manual parent `lock`/`pause` precedence (bedtime ending never clears a manual lock).
 * - Unpaired, consent-paused (ADR-0008 §3), and incomplete-onboarding (#1096/#1174) exemptions.
 * - Per-window parent `unlock` suppression: an `unlock` command sent during bedtime suppresses
 *   re-locking for the rest of **that** bedtime window (including across midnight) without
 *   disabling the next night's bedtime or a newly edited bedtime schedule.
 */
object BedtimeLockPolicy {

    const val MODE_BEDTIME: String = "bedtime"

    /** Upper cap for scheduled boundary timers so clock/timezone drift is reconciled promptly. */
    const val MAX_BOUNDARY_DELAY_MS: Long = 15 * 60_000L

    /** Minimum delay for a boundary wake-up so tight loops are impossible. */
    const val MIN_BOUNDARY_DELAY_MS: Long = 1_000L

    private val ruleEngine = RuleEngine()

    /**
     * Returns a stable identifier for the currently active bedtime window (e.g.
     * `"2026-12-03|21:00-07:00"`), or `null` when bedtime is inactive, disabled (`start == end`),
     * or malformed.
     *
     * Overnight windows (`start > end`, such as `21:00`–`07:00`) anchor their date to the calendar
     * day the window **started**, so `23:30` on Dec 3 and `02:00` on Dec 4 share one window id.
     */
    fun activeWindowId(ruleSet: RuleSetDto?, now: ZonedDateTime): String? {
        val screenTime = ruleSet?.screenTime ?: return null
        val startStr = screenTime.bedtimeStart.trim()
        val endStr = screenTime.bedtimeEnd.trim()
        val start = parseHhMm(startStr) ?: return null
        val end = parseHhMm(endStr) ?: return null
        if (start == end) return null
        val local = now.toLocalDateTime()
        val time = local.toLocalTime()
        if (!ruleEngine.inWindow(time, startStr, endStr)) return null
        val startDate = if (start.isAfter(end) && time.isBefore(end)) {
            local.toLocalDate().minusDays(1)
        } else {
            local.toLocalDate()
        }
        return "$startDate|$startStr-$endStr"
    }

    /**
     * #1445 + osra-security#118 + Claude 7370842551:
     * Returns the bedtime window id to suppress when a parent command is handled at [handledAt],
     * or `null` when bedtime MUST stay enforced:
     * - Only an explicit `"unlock"` command can suppress tonight's bedtime lock — `"resume"` ends
     *   a manual Pause only and returns the phone to the active bedtime lock.
     * - The command must carry a parseable ISO-8601 issue timestamp ([issuedAtIso]) that falls
     *   inside the **same** active bedtime window as [handledAt]. A late-delivered afternoon or
     *   previous-night unlock (or a command with no usable timestamp) clears any manual lock only.
     */
    fun bedtimeWindowToSuppressOnUnlock(
        ruleSet: RuleSetDto?,
        commandType: String,
        issuedAtIso: String?,
        handledAt: ZonedDateTime,
    ): String? {
        if (commandType != "unlock") return null
        val rawTs = issuedAtIso?.trim()?.takeIf { it.isNotEmpty() } ?: return null
        val issuedAt = runCatching { Instant.parse(rawTs).atZone(handledAt.zone) }.getOrNull() ?: return null
        val handledWindow = activeWindowId(ruleSet, handledAt) ?: return null
        val issuedWindow = activeWindowId(ruleSet, issuedAt) ?: return null
        return handledWindow.takeIf { it == issuedWindow }
    }

    /**
     * Resolves the effective lock mode for the device from the manual [LockState] mode and the
     * scheduled bedtime window. Manual parent `locked`/`paused` always takes precedence.
     */
    fun effectiveLockMode(
        manualLockMode: String?,
        ruleSet: RuleSetDto?,
        now: ZonedDateTime,
        paired: Boolean,
        consentPaused: Boolean,
        setupIncomplete: Boolean,
        suppressedWindowId: String?,
    ): String {
        if (manualLockMode != null && LockEnforcementPolicy.isLockingMode(manualLockMode) && manualLockMode != MODE_BEDTIME) {
            return manualLockMode
        }
        if (!paired || consentPaused || setupIncomplete) return LockState.MODE_NONE
        val windowId = activeWindowId(ruleSet, now) ?: return LockState.MODE_NONE
        if (!suppressedWindowId.isNullOrBlank() && suppressedWindowId == windowId) {
            return LockState.MODE_NONE
        }
        return MODE_BEDTIME
    }

    /**
     * Milliseconds until the next bedtime start or end boundary, clamped to
     * [[MIN_BOUNDARY_DELAY_MS], [MAX_BOUNDARY_DELAY_MS]], or `null` when bedtime is unconfigured
     * or empty (`start == end`).
     */
    fun millisUntilNextBoundary(ruleSet: RuleSetDto?, now: ZonedDateTime): Long? {
        val screenTime = ruleSet?.screenTime ?: return null
        val start = parseHhMm(screenTime.bedtimeStart) ?: return null
        val end = parseHhMm(screenTime.bedtimeEnd) ?: return null
        if (start == end) return null
        val local = now.toLocalDateTime()
        val candidates = listOf(start, end).map { boundary ->
            val todayBoundary = LocalDateTime.of(local.toLocalDate(), boundary)
            if (todayBoundary.isAfter(local)) todayBoundary else todayBoundary.plusDays(1)
        }
        val next = candidates.minOrNull() ?: return null
        val ms = Duration.between(local, next).toMillis()
        return ms.coerceIn(MIN_BOUNDARY_DELAY_MS, MAX_BOUNDARY_DELAY_MS)
    }

    private fun parseHhMm(value: String): LocalTime? =
        runCatching {
            val parts = value.trim().split(":")
            if (parts.size != 2) return null
            LocalTime.of(parts[0].toInt(), parts[1].toInt())
        }.getOrNull()
}

/**
 * #1445: Lightweight SharedPreferences store for the per-window parent `unlock` override during
 * scheduled bedtime, plus a shared helper resolving the device's effective lock mode.
 */
object BedtimeLockOverrideStore {
    private const val PREFS = "osra_bedtime_lock"
    private const val KEY_SUPPRESSED_WINDOW = "suppressed_window_id"
    private const val KEY_PENDING_UNLOCK_ISSUED = "pending_unlock_issued_ms"
    private const val KEY_PENDING_UNLOCK_HANDLED = "pending_unlock_handled_ms"

    fun suppress(context: Context, windowId: String) {
        prefs(context).edit().putString(KEY_SUPPRESSED_WINDOW, windowId).apply()
    }

    /**
     * #2610 repair (Codex 8253967797 point 3): #1445 stays the single decision. When a handled Unlock arrived
     * while the rules were not cached yet, its two instants (issued by the server, handled on the phone) are kept
     * so the same decision can be made when the right rules are there. Cleared by any newer command or unlink.
     */
    fun notePendingUnlock(context: Context, issuedAtMs: Long, handledAtMs: Long) {
        runCatching {
            prefs(context).edit()
                .putLong(KEY_PENDING_UNLOCK_ISSUED, issuedAtMs)
                .putLong(KEY_PENDING_UNLOCK_HANDLED, handledAtMs)
                .apply()
        }
    }

    fun clearPendingUnlock(context: Context) {
        runCatching {
            prefs(context).edit().remove(KEY_PENDING_UNLOCK_ISSUED).remove(KEY_PENDING_UNLOCK_HANDLED).apply()
        }
    }

    /** The pending Unlock's (issued, handled) instants in epoch ms, or null when none waits. */
    fun pendingUnlock(context: Context): Pair<Long, Long>? {
        val p = runCatching { prefs(context) }.getOrNull() ?: return null
        val issued = p.getLong(KEY_PENDING_UNLOCK_ISSUED, 0L)
        val handled = p.getLong(KEY_PENDING_UNLOCK_HANDLED, 0L)
        return if (issued > 0L && handled > 0L) issued to handled else null
    }

    /**
     * Evaluates a pending Unlock against [ruleSet] with the instants it was handled at (never a fresh "now"):
     * the matching window is suppressed through #1445's own rule; otherwise nothing is suppressed. A null rule
     * set keeps it pending. Returns true when a pending Unlock existed.
     */
    fun resolvePendingUnlock(context: Context, ruleSet: RuleSetDto?): Boolean {
        val (issuedMs, handledMs) = pendingUnlock(context) ?: return false
        if (ruleSet == null) return true
        val handledAt = ZonedDateTime.ofInstant(Instant.ofEpochMilli(handledMs), java.time.ZoneId.systemDefault())
        val windowId = BedtimeLockPolicy.bedtimeWindowToSuppressOnUnlock(
            ruleSet = ruleSet,
            commandType = "unlock",
            issuedAtIso = java.time.Instant.ofEpochMilli(issuedMs).toString(),
            handledAt = handledAt,
        )
        if (windowId != null) suppress(context, windowId)
        clearPendingUnlock(context)
        return true
    }

    fun suppressedWindowId(context: Context): String? =
        prefs(context).getString(KEY_SUPPRESSED_WINDOW, null)?.takeIf { it.isNotBlank() }

    fun clear(context: Context) {
        prefs(context).edit()
            .remove(KEY_SUPPRESSED_WINDOW)
            .remove(KEY_PENDING_UNLOCK_ISSUED)
            .remove(KEY_PENDING_UNLOCK_HANDLED)
            .apply()
    }

    /**
     * Computes the device's effective lock mode from manual [LockState] and scheduled bedtime.
     * When [setupIncompleteOverride] is null (e.g. inside `LockActivity`), setup completion is
     * checked from [SetupCompletionStore.isCompletedForDevice].
     */
    fun resolveEffectiveMode(
        context: Context,
        rules: RuleRepository,
        settings: AgentSettings,
        consent: ConsentState,
        setupIncompleteOverride: Boolean? = null,
        now: ZonedDateTime = ZonedDateTime.now(),
    ): String {
        val manualMode = LockState.mode(context)
        if (LockEnforcementPolicy.isLockingMode(manualMode) && manualMode != BedtimeLockPolicy.MODE_BEDTIME) {
            return manualMode
        }
        val paired = settings.isManagedToStartNewSync()
        val deviceId = settings.deviceIdSync()
        val setupIncomplete = setupIncompleteOverride
            ?: (paired && deviceId != null && !SetupCompletionStore.isCompletedForDevice(context, deviceId))
        return BedtimeLockPolicy.effectiveLockMode(
            manualLockMode = manualMode,
            ruleSet = rules.cachedRules(),
            now = now,
            paired = paired,
            consentPaused = consent.isPaused(),
            setupIncomplete = setupIncomplete,
            suppressedWindowId = suppressedWindowId(context),
        )
    }

    /**
     * #1085: the lock mode that holds without the parent's manual Lock — bedtime from the rules, or none.
     * Asked while a stored manual lock is being settled with the server at a service start, so a bedtime lock
     * that holds without the parent's Lock is still raised at once.
     */
    fun ruleModeWithoutManualLock(
        context: Context,
        rules: RuleRepository,
        settings: AgentSettings,
        consent: ConsentState,
        setupIncompleteOverride: Boolean? = null,
        now: ZonedDateTime = ZonedDateTime.now(),
    ): String {
        val paired = settings.isManagedToStartNewSync()
        val deviceId = settings.deviceIdSync()
        val setupIncomplete = setupIncompleteOverride
            ?: (paired && deviceId != null && !SetupCompletionStore.isCompletedForDevice(context, deviceId))
        return BedtimeLockPolicy.effectiveLockMode(
            manualLockMode = LockState.MODE_NONE,
            ruleSet = rules.cachedRules(),
            now = now,
            paired = paired,
            consentPaused = consent.isPaused(),
            setupIncomplete = setupIncomplete,
            suppressedWindowId = suppressedWindowId(context),
        )
    }

    private fun prefs(context: Context) = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
}
