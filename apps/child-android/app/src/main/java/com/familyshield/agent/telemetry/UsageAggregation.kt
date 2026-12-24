package com.familyshield.agent.telemetry

import com.familyshield.agent.data.db.UsageEventEntity

/** Cap applied to a single inter-event gap (screen-off gaps are not usage). */
internal const val MAX_GAP_MS: Long = 5L * 60L * 1000L

/**
 * Local foreground heartbeat while the screen is interactive (#830 row 5): strictly below [MAX_GAP_MS] so a
 * continuous video or reading session with zero window transitions never loses minutes to the 5-minute gap cap.
 */
internal const val FOREGROUND_HEARTBEAT_MS: Long = 4L * 60L * 1000L

/** Minimum elapsed interval between active-session uploads; idle phones add zero extra requests (roadmap 5.8). */
internal const val ACTIVE_UPLOAD_INTERVAL_MS: Long = 5L * 60L * 1000L

internal fun shouldFlushActiveSession(nowElapsedMs: Long, lastUploadElapsedMs: Long): Boolean =
    nowElapsedMs - lastUploadElapsedMs >= ACTIVE_UPLOAD_INTERVAL_MS

/**
 * Returns the foreground child package to re-anchor at `newWatermark` when an upload window closes (#830 row 5),
 * or null when nothing should continue (consent paused, screen off, or the agent's own block/lock window in front).
 */
internal fun continuationPackage(
    events: List<UsageEventEntity>,
    ownPackage: String,
    activeForegroundPkg: String?,
    screenInteractive: Boolean,
    consentPaused: Boolean,
): String? {
    if (consentPaused || !screenInteractive) return null
    val active = activeForegroundPkg?.takeIf { it.isNotEmpty() && it != ownPackage } ?: return null
    val tail = events.lastOrNull()?.packageId ?: active
    return if (tail == ownPackage) null else tail
}

/**
 * #1442 (Codex #1467): synthetic key inside `remainderMs` / `carriedMs` tracking the combined
 * sub-minute screen-on remainder across all countable packages so sub-minute switches (e.g. 30 s
 * on Child Home + 30 s in Settings) sum to 1 full minute in `totalMinutes` while keeping per-app
 * `appUsage` rounding separate.
 */
internal const val TOTAL_USAGE_REMAINDER_KEY: String = "*"

/**
 * One aggregated window: whole minutes per app, the sub-minute ms left over for the next window,
 * the packages this window's own events credited time to, and the combined whole screen-on minutes
 * summed across all countable packages before per-package rounding (#1442).
 */
internal data class PerAppUsage(
    val minutes: Map<String, Int>,
    val remainderMs: Map<String, Long>,
    /**
     * Packages the window's **events** mentioned, taken before [carriedMs] is merged in. The UsageStats
     * backfill must skip these even when they produced no whole minute: their time is already counted
     * here (as a minute now or as a carry later), and adding Android's increase on top double-counts
     * (review R1 on #281). A package that has only a carried remainder is deliberately absent — the
     * previous upload's snapshot already covered it, so Android's increase since then is real time.
     * The agent's own package is absent too (#284): its window credited nobody.
     */
    val eventPackages: Set<String>,
    /** Combined whole minutes across all countable packages in this window plus carried total remainder. */
    val totalMinutes: Int = minutes.values.sum(),
    /** Combined sub-minute screen-on remainder (0..59,999 ms) kept separate from per-app [remainderMs]. */
    val totalRemainderMs: Long = 0L,
)

/**
 * Pure aggregation (no Android classes — runs on the JVM): converts the ordered foreground-event
 * stream into per-app whole minutes AND combined whole screen-on minutes (#1442). Each event earns
 * the gap to the next event (capped at [MAX_GAP_MS]); the last event earns the gap to [windowEnd].
 * Events must be sorted by timestamp ascending (the DAO guarantees this).
 *
 * Gaps are summed in milliseconds and converted once, not floored gap by gap (#276): the phone's
 * status bar sends an event every ~60 s, so flooring each ~59.9 s gap credited zero all day. The
 * leftover ms of every package is returned in [PerAppUsage.remainderMs], and the combined screen-on
 * remainder is returned in [PerAppUsage.totalRemainderMs] — without it, 15 windows of 59 s each
 * still lose a minute apiece, and mixed sub-minute screen switches (30 s Home + 30 s Settings) would
 * round to zero.
 *
 * [ownPackage] is the agent's own package, which is never credited (#284). Its event still ends the
 * previous app's gap, but the time it spends in front is the child waiting on a block screen, not
 * use of the app behind it.
 */
internal fun computePerAppMinutes(
    events: List<UsageEventEntity>,
    windowEnd: Long,
    ownPackage: String,
    carriedMs: Map<String, Long> = emptyMap(),
    carriedTotalMs: Long? = null,
): PerAppUsage {
    val perAppMs = HashMap<String, Long>()
    var windowTotalMs = 0L
    for (i in events.indices) {
        val next = if (i + 1 < events.size) events[i + 1].timestamp else windowEnd
        val gapMs = (next - events[i].timestamp).coerceIn(0L, MAX_GAP_MS)
        // #284: our own block screen is in front, not the blocked app. Ending the previous gap is all
        // it does — before this, the blocked app was credited the whole stay, capped at five minutes.
        if (gapMs > 0 && events[i].packageId != ownPackage && events[i].packageId != TOTAL_USAGE_REMAINDER_KEY) {
            perAppMs.merge(events[i].packageId, gapMs) { a, b -> a + b }
            windowTotalMs += gapMs
        }
    }
    // Taken before the carry is merged: the backfill's rule is "add only what this window's events did
    // not mention", and a carry is the previous window's time, already snapshotted once.
    //
    // #284: our own package is deliberately absent. This set only says "this window counted this app",
    // and an own-window event counted nobody; keeping it out suppresses no real app, because the check
    // is per package. The backfill instead skips our own package by name (UsageReporter), which also
    // covers a window where the block screen never produced an event at all.
    val eventPackages = perAppMs.keys.toSet()
    val effectiveCarriedTotalMs = (carriedTotalMs ?: carriedMs[TOTAL_USAGE_REMAINDER_KEY] ?: 0L).coerceAtLeast(0L)
    val combinedTotalMs = windowTotalMs + effectiveCarriedTotalMs
    val totalMinutes = (combinedTotalMs / 60_000L).toInt()
    val totalRemainderMs = combinedTotalMs % 60_000L

    for ((pkg, carried) in carriedMs) {
        // #284: a snapshot written before the fix could carry our own package's time — the block screen
        // was foreground time in UsageStats, so the backfill counted it. It is not the child's use
        // either, so it is dropped rather than reported once more.
        if (pkg == ownPackage || pkg == TOTAL_USAGE_REMAINDER_KEY) continue
        if (carried > 0) perAppMs.merge(pkg, carried) { a, b -> a + b }
    }
    val minutes = HashMap<String, Int>()
    val remainderMs = HashMap<String, Long>()
    for ((pkg, totalMs) in perAppMs) {
        val wholeMinutes = (totalMs / 60_000L).toInt()
        if (wholeMinutes > 0) minutes[pkg] = wholeMinutes
        val rest = totalMs % 60_000L
        // Kept even with no minutes yet: that remainder is what makes the next window count.
        if (rest > 0) remainderMs[pkg] = rest
    }
    return PerAppUsage(minutes, remainderMs, eventPackages, totalMinutes, totalRemainderMs)
}

/** Packs per-app and combined remainders for DataStore persistence without polluting [PerAppUsage.remainderMs]. */
internal fun PerAppUsage.persistedRemainderMap(): Map<String, Long> =
    if (totalRemainderMs > 0L) remainderMs + (TOTAL_USAGE_REMAINDER_KEY to totalRemainderMs) else remainderMs
