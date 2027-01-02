package com.familyshield.agent.telemetry

import com.familyshield.agent.data.db.UsageEventEntity
import com.familyshield.agent.enforcement.EssentialPackages
import com.familyshield.agent.network.dto.AppUsageDto
import com.familyshield.agent.network.dto.UsageWindowDto
import com.squareup.moshi.Moshi
import com.squareup.moshi.kotlin.reflect.KotlinJsonAdapterFactory
import java.time.Instant
import java.time.LocalDate
import java.time.ZoneId

/** Maximum number of dated usage windows carried in one telemetry POST (#1729). */
internal const val MAX_USAGE_WINDOWS_PER_BATCH: Int = 14

/**
 * Client-side eligibility horizon matching the server's 30-day window age limit (`MAX_WINDOW_AGE_MS`),
 * minus a 60-second clock-skew safety margin so an expired sealed batch never wedges newer usage
 * behind repeated `400 stale_window_timestamp` rejections (Codex #1837 7665058132).
 */
internal const val MAX_CLIENT_USAGE_WINDOW_AGE_MS: Long = 30L * 86_400_000L - 60_000L

/** Maximum batches drained in one flush cycle to keep a single wake bounded. */
private const val MAX_DRAIN_BATCHES_PER_FLUSH: Int = 8

/**
 * A sealed, immutable outgoing telemetry usage batch persisted before its first HTTP send (#1729).
 *
 * Retrying a dropped response resends these exact [windows] (same `windowId`s, timestamps, and
 * minutes) until the API acknowledges with `2xx`, and only then advances the watermark to
 * [batchEndMs] and updates carried sub-minute remainders to [finalRemainderMap] / [finalRemainderDay].
 */
internal data class SealedUsageBatch(
    val windows: List<UsageWindowDto>,
    val legacyTotalMinutes: Int,
    val legacyAppUsage: List<AppUsageDto>,
    val batchEndMs: Long,
    val finalRemainderMap: Map<String, Long>,
    val finalRemainderDay: String,
    val hasMoreWindows: Boolean,
    val eventPackages: Set<String> = emptySet(),
    val continuationPkgAtBatchEnd: String? = null,
    val eventTotalMinutes: Int = legacyTotalMinutes,
    val backfillMinutes: Int = 0,
    /** ADR-0094: when the oldest event in each window was read, by window id, on the waiting clock. */
    val readAt: Map<String, Long> = emptyMap(),
    /** The same for [finalRemainderMap]. */
    val remainderReadAt: Long? = null,
    /** ADR-0099: the plan number of its events, the lowest when they differ, null when one has none. */
    val planVersion: Int? = null,
) {
    /** The same batch when all windows stay. */
    fun keepWindows(keep: (UsageWindowDto) -> Boolean): SealedUsageBatch {
        val left = windows.filter(keep)
        if (left.size == windows.size) return this
        val total = left.sumOf { it.totalMinutes }.coerceAtMost(1440)
        return copy(
            windows = left,
            legacyTotalMinutes = total,
            eventTotalMinutes = total,
            legacyAppUsage = left
                .flatMap { it.appUsage }
                .groupBy { it.packageId }
                .map { (pkg, list) -> AppUsageDto(pkg, list.sumOf { it.minutes }.coerceAtMost(1440)) }
                .sortedBy { it.packageId },
        )
    }
}

private data class LocalDaySlice(
    val childLocalDate: String,
    val startMs: Long,
    val endMs: Long,
)

/**
 * Pure-JVM midnight splitter (#1729): partitions `[windowStartMs, windowEndMs)` along every child
 * local midnight boundary in [zoneId] (handling 23h spring-forward and 25h fall-back DST days
 * natively via `LocalDate.plusDays(1).atStartOfDay(zoneId)`).
 *
 * - Foreground event gaps (capped at [MAX_GAP_MS]) that straddle local midnight are split at the
 *   exact `00:00:00.000` instant so pre-midnight milliseconds stay on day D and post-midnight
 *   milliseconds go to day D+1.
 * - Sub-minute remainders carry only within the same child local day and reset at local midnight
 *   (or when [carriedRemainderDay] differs from the first slice's date).
 * - At most [maxWindows] non-empty dated windows are sealed into one batch; if more active days
 *   remain in `[windowStartMs, windowEndMs)`, [SealedUsageBatch.hasMoreWindows] is `true` and
 *   [SealedUsageBatch.batchEndMs] stops at the exact end of the `maxWindows`-th active day so later
 *   days stay pending in Room until the earlier batch is acknowledged.
 */
internal fun splitUsageAcrossMidnight(
    events: List<UsageEventEntity>,
    windowStartMs: Long,
    windowEndMs: Long,
    zoneId: ZoneId,
    ownPackage: String,
    carriedMs: Map<String, Long> = emptyMap(),
    carriedRemainderDay: String? = null,
    maxWindows: Int = MAX_USAGE_WINDOWS_PER_BATCH,
): SealedUsageBatch {
    val endLocalDate = Instant.ofEpochMilli(windowEndMs).atZone(zoneId).toLocalDate().toString()
    if (windowEndMs <= windowStartMs) {
        val keepCarry = carriedRemainderDay == null || carriedRemainderDay == endLocalDate
        return SealedUsageBatch(
            windows = emptyList(),
            legacyTotalMinutes = 0,
            legacyAppUsage = emptyList(),
            batchEndMs = windowEndMs,
            finalRemainderMap = if (keepCarry) carriedMs else emptyMap(),
            finalRemainderDay = endLocalDate,
            hasMoreWindows = false,
            eventPackages = emptySet(),
        )
    }

    // Enumerate local-day slices covering [windowStartMs, windowEndMs).
    val allSlices = mutableListOf<LocalDaySlice>()
    var cur = windowStartMs
    var safety = 0
    while (cur < windowEndMs && safety < 400) {
        val localDate = Instant.ofEpochMilli(cur).atZone(zoneId).toLocalDate()
        val nextMidnight = localDate.plusDays(1).atStartOfDay(zoneId).toInstant().toEpochMilli()
        val sliceEnd = minOf(nextMidnight, windowEndMs)
        if (sliceEnd > cur) {
            allSlices.add(LocalDaySlice(localDate.toString(), cur, sliceEnd))
        }
        cur = sliceEnd
        safety += 1
    }

    if (allSlices.isEmpty()) {
        return SealedUsageBatch(
            windows = emptyList(),
            legacyTotalMinutes = 0,
            legacyAppUsage = emptyList(),
            batchEndMs = windowEndMs,
            finalRemainderMap = emptyMap(),
            finalRemainderDay = endLocalDate,
            hasMoreWindows = false,
            eventPackages = emptySet(),
        )
    }

    // Pre-bucket raw event millisecond intervals across slices.
    val slicePerAppMs = Array(allSlices.size) { HashMap<String, Long>() }
    val sliceTotalMs = LongArray(allSlices.size)
    val sliceEventPackages = Array(allSlices.size) { HashSet<String>() }
    // Track which raw interval crossed each slice's end so >14-window truncation never drops a straddling tail.
    val straddlingPkgAtSliceEnd = arrayOfNulls<String>(allSlices.size)

    for (i in events.indices) {
        val ev = events[i]
        val pkg = ev.packageId
        if (pkg == ownPackage || pkg == TOTAL_USAGE_REMAINDER_KEY) continue
        val gapStart = ev.timestamp
        val rawNext = if (i + 1 < events.size) events[i + 1].timestamp else windowEndMs
        val gapEnd = minOf(rawNext, gapStart + MAX_GAP_MS)
        if (gapEnd <= gapStart) continue

        for (sIdx in allSlices.indices) {
            val slice = allSlices[sIdx]
            if (slice.endMs <= gapStart) continue
            if (slice.startMs >= gapEnd) break
            val overlapStart = maxOf(gapStart, slice.startMs)
            val overlapEnd = minOf(gapEnd, slice.endMs)
            if (overlapEnd > overlapStart) {
                val delta = overlapEnd - overlapStart
                slicePerAppMs[sIdx].merge(pkg, delta) { a, b -> a + b }
                sliceTotalMs[sIdx] += delta
                sliceEventPackages[sIdx].add(pkg)
                if (gapEnd > slice.endMs) {
                    straddlingPkgAtSliceEnd[sIdx] = pkg
                }
            }
        }
    }

    val windows = mutableListOf<UsageWindowDto>()
    val legacyPerApp = HashMap<String, Int>()
    var legacyTotal = 0
    val allEventPackages = HashSet<String>()
    var finalRemainderMap: Map<String, Long> = emptyMap()
    var finalRemainderDay: String = allSlices.first().childLocalDate
    var batchEndMs = windowEndMs
    var hasMoreWindows = false
    var continuationPkg: String? = null

    for (sIdx in allSlices.indices) {
        val slice = allSlices[sIdx]
        val isFirstSlice = sIdx == 0
        // Reset carried sub-minute remainders whenever crossing local midnight (or if stored carry was for another day).
        val sliceCarry: Map<String, Long> =
            if (isFirstSlice && (carriedRemainderDay == null || carriedRemainderDay == slice.childLocalDate)) {
                carriedMs
            } else {
                emptyMap()
            }

        val perAppMs = HashMap(slicePerAppMs[sIdx])
        val effectiveCarriedTotalMs = (sliceCarry[TOTAL_USAGE_REMAINDER_KEY] ?: 0L).coerceAtLeast(0L)
        val combinedTotalMs = sliceTotalMs[sIdx] + effectiveCarriedTotalMs
        val sliceTotalMinutes = (combinedTotalMs / 60_000L).toInt().coerceAtMost(1440)
        val sliceTotalRemainderMs = combinedTotalMs % 60_000L

        for ((pkg, carried) in sliceCarry) {
            if (pkg == ownPackage || pkg == TOTAL_USAGE_REMAINDER_KEY) continue
            if (carried > 0L) perAppMs.merge(pkg, carried) { a, b -> a + b }
        }

        val appMinutes = HashMap<String, Int>()
        val nextRemainder = HashMap<String, Long>()
        for ((pkg, totalMs) in perAppMs) {
            val mins = (totalMs / 60_000L).toInt().coerceAtMost(1440)
            if (mins > 0) appMinutes[pkg] = mins
            val rem = totalMs % 60_000L
            if (rem > 0L) nextRemainder[pkg] = rem
        }
        if (sliceTotalRemainderMs > 0L) {
            nextRemainder[TOTAL_USAGE_REMAINDER_KEY] = sliceTotalRemainderMs
        }

        val appDtos = appMinutes.entries
            .filter { (pkg, mins) ->
                mins > 0 &&
                    pkg != EssentialPackages.SCREEN_ON_HOME_BUCKET &&
                    pkg != TOTAL_USAGE_REMAINDER_KEY
            }
            .sortedBy { it.key }
            .map { (pkg, mins) -> AppUsageDto(pkg, mins) }

        val nonEmpty = sliceTotalMinutes > 0 || appDtos.isNotEmpty()
        if (nonEmpty && windows.size >= maxWindows) {
            // Leave this active slice (and any later ones) pending in Room until the first batch is acknowledged.
            hasMoreWindows = true
            break
        }

        if (nonEmpty) {
            windows.add(
                UsageWindowDto(
                    windowId = "android:${slice.startMs}-${slice.endMs}",
                    startedAt = Instant.ofEpochMilli(slice.startMs).toString(),
                    endedAt = Instant.ofEpochMilli(slice.endMs).toString(),
                    childLocalDate = slice.childLocalDate,
                    totalMinutes = sliceTotalMinutes,
                    appUsage = appDtos,
                ),
            )
            legacyTotal = (legacyTotal + sliceTotalMinutes).coerceAtMost(1440)
            for (dto in appDtos) {
                legacyPerApp[dto.packageId] = ((legacyPerApp[dto.packageId] ?: 0) + dto.minutes).coerceAtMost(1440)
            }
        }

        allEventPackages.addAll(sliceEventPackages[sIdx])
        finalRemainderMap = nextRemainder
        finalRemainderDay = slice.childLocalDate
        batchEndMs = slice.endMs
        continuationPkg = straddlingPkgAtSliceEnd[sIdx]
    }

    val legacyAppDtos = legacyPerApp.entries
        .sortedBy { it.key }
        .map { (pkg, mins) -> AppUsageDto(pkg, mins) }

    return SealedUsageBatch(
        windows = windows,
        legacyTotalMinutes = legacyTotal,
        legacyAppUsage = legacyAppDtos,
        batchEndMs = batchEndMs,
        finalRemainderMap = finalRemainderMap,
        finalRemainderDay = finalRemainderDay,
        hasMoreWindows = hasMoreWindows,
        eventPackages = allEventPackages,
        continuationPkgAtBatchEnd = if (hasMoreWindows) continuationPkg else null,
    )
}

/**
 * Attaches today's UsageStatsManager backfill metadata onto a sealed batch (#1865 / Codex 7678109845).
 *
 * Uploaded `totalMinutes` (both `UsageWindowDto.totalMinutes` and `legacyTotalMinutes`) stays
 * strictly on the foreground-event definition so Parent's "time left" matches Child Home's
 * `RuleRepository.totalMinutesUsedToday()` (`UsageCounters.totalMinutes`). Per-app backfill deltas
 * are preserved in `appUsage` when an event window for today exists, while `backfillMinutes` is
 * recorded on the sealed batch for the zero-PII upload INFO log.
 */
@Suppress("UNUSED_PARAMETER")
internal fun appendTodayBackfill(
    batch: SealedUsageBatch,
    windowStartMs: Long,
    nowMs: Long,
    todayLocalDate: String,
    backfillPerApp: Map<String, Int>,
    backfillAddedMinutes: Int,
): SealedUsageBatch {
    val cleanBackfillMinutes = backfillAddedMinutes.coerceAtLeast(0)
    if (cleanBackfillMinutes <= 0 && backfillPerApp.isEmpty()) return batch
    val cleanBackfill = backfillPerApp.filter { (pkg, mins) ->
        mins > 0 &&
            pkg != EssentialPackages.SCREEN_ON_HOME_BUCKET &&
            pkg != TOTAL_USAGE_REMAINDER_KEY
    }
    if (cleanBackfillMinutes <= 0 && cleanBackfill.isEmpty()) return batch

    val updatedWindows = batch.windows.toMutableList()
    val lastIdx = updatedWindows.indexOfLast { it.childLocalDate == todayLocalDate }
    if (lastIdx >= 0 && cleanBackfill.isNotEmpty()) {
        val existing = updatedWindows[lastIdx]
        val mergedApps = existing.appUsage.associate { it.packageId to it.minutes }.toMutableMap()
        for ((pkg, mins) in cleanBackfill) {
            mergedApps[pkg] = ((mergedApps[pkg] ?: 0) + mins).coerceAtMost(1440)
        }
        updatedWindows[lastIdx] = existing.copy(
            // Keep totalMinutes strictly event-derived so Parent and Child Home stay aligned (#1865).
            appUsage = mergedApps.entries.sortedBy { it.key }.map { (p, m) -> AppUsageDto(p, m) },
        )
    }

    val mergedLegacy = batch.legacyAppUsage.associate { it.packageId to it.minutes }.toMutableMap()
    if (lastIdx >= 0 && cleanBackfill.isNotEmpty()) {
        for ((pkg, mins) in cleanBackfill) {
            mergedLegacy[pkg] = ((mergedLegacy[pkg] ?: 0) + mins).coerceAtMost(1440)
        }
    }
    return batch.copy(
        windows = updatedWindows,
        legacyAppUsage = mergedLegacy.entries.sortedBy { it.key }.map { (p, m) -> AppUsageDto(p, m) },
        eventTotalMinutes = batch.eventTotalMinutes,
        backfillMinutes = batch.backfillMinutes + cleanBackfillMinutes,
    )
}

/** Moshi JSON codec for persisting [SealedUsageBatch] in DataStore before the first HTTP send. */
internal object SealedUsageBatchCodec {
    private val moshi = Moshi.Builder().add(KotlinJsonAdapterFactory()).build()
    private val adapter = moshi.adapter(SealedUsageBatch::class.java)

    fun encode(batch: SealedUsageBatch): String = adapter.toJson(batch)

    fun decode(json: String?): SealedUsageBatch? {
        if (json.isNullOrBlank()) return null
        return runCatching { adapter.fromJson(json) }.getOrNull()
    }
}

/**
 * Pure-JVM coordinator for exact sealed-batch telemetry retries and bounded multi-day drains (#1729).
 *
 * Invariants:
 * 1. If a pending sealed batch is already persisted, resend its EXACT bytes/windowIds before
 *    reading new events or advancing the watermark.
 * 2. Persist any newly sealed non-empty batch BEFORE calling [postBatch].
 * 3. Only after [postBatch] returns normally (`2xx`), commit watermark/remainders via
 *    [onBatchCommitted] and clear the persisted pending batch.
 * 4. If [SealedUsageBatch.hasMoreWindows] is true (backlog > 14 active days) or a pending replay
 *    completed while newer usage exists up to [nowMs], drain the next batch in a bounded loop.
 */
internal class UsageTelemetryBatchCoordinator(
    private val zoneIdProvider: () -> ZoneId,
    private val ownPackage: String,
    private val readEvents: suspend (fromMs: Long, endMs: Long) -> List<UsageEventEntity>,
    private val readPendingBatchJson: suspend () -> String?,
    private val writePendingBatchJson: suspend (String?) -> Unit,
    private val postBatch: suspend (batch: SealedUsageBatch, currentChildLocalDate: String) -> Unit,
    private val onBatchCommitted: suspend (batch: SealedUsageBatch) -> Unit,
    private val buildBatchOverride: (suspend (events: List<UsageEventEntity>, fromMs: Long, endMs: Long, zoneId: ZoneId, carriedMs: Map<String, Long>, carriedDay: String?) -> SealedUsageBatch)? = null,
    private val persistBuiltBatch: (suspend (batch: SealedUsageBatch, encodedPendingBatchJson: String?) -> Unit)? = null,
) {
    suspend fun flush(
        windowStartMs: Long,
        nowMs: Long,
        carriedMs: Map<String, Long>,
        carriedRemainderDay: String?,
        /** Where counting stops when that is not now, see [WaitingUsage.firstPause]. */
        endMs: Long = nowMs,
    ) {
        val zoneId = zoneIdProvider()
        val currentChildLocalDate = Instant.ofEpochMilli(nowMs).atZone(zoneId).toLocalDate().toString()

        var cursorStartMs = windowStartMs
        var cursorRemainders = carriedMs
        var cursorRemainderDay = carriedRemainderDay
        var batchesSent = 0

        while (batchesSent < MAX_DRAIN_BATCHES_PER_FLUSH) {
            val minEligibleMs = nowMs - MAX_CLIENT_USAGE_WINDOW_AGE_MS
            val rawPending = SealedUsageBatchCodec.decode(readPendingBatchJson())
            // Codex #1837 (7665058132): drop windows that have aged past the server's 30-day retention
            // horizon so an expired sealed batch can never wedge newer eligible usage forever.
            val pending = if (rawPending != null) {
                val pruned = rawPending.keepWindows { w ->
                    val startMs = runCatching { Instant.parse(w.startedAt).toEpochMilli() }.getOrDefault(Long.MIN_VALUE)
                    startMs >= minEligibleMs
                }
                when {
                    pruned === rawPending -> rawPending
                    pruned.windows.isEmpty() -> {
                        // Entire persisted batch expired outside 30-day retention: advance past it cleanly
                        // without posting expired data, then continue to any newer eligible events.
                        onBatchCommitted(pruned)
                        writePendingBatchJson(null)
                        cursorStartMs = maxOf(cursorStartMs, rawPending.batchEndMs)
                        cursorRemainders = emptyMap()
                        cursorRemainderDay = currentChildLocalDate
                        continue
                    }
                    else -> {
                        writePendingBatchJson(SealedUsageBatchCodec.encode(pruned))
                        pruned
                    }
                }
            } else {
                null
            }
            val wasPendingReplay = pending != null
            val batch = if (pending != null) {
                pending
            } else {
                if (cursorStartMs < minEligibleMs) {
                    cursorStartMs = minEligibleMs
                    cursorRemainders = emptyMap()
                    cursorRemainderDay = currentChildLocalDate
                }
                val events = readEvents(cursorStartMs, endMs)
                val built = buildBatchOverride?.invoke(
                    events,
                    cursorStartMs,
                    endMs,
                    zoneId,
                    cursorRemainders,
                    cursorRemainderDay,
                ) ?: splitUsageAcrossMidnight(
                    events = events,
                    windowStartMs = cursorStartMs,
                    windowEndMs = endMs,
                    zoneId = zoneId,
                    ownPackage = ownPackage,
                    carriedMs = cursorRemainders,
                    carriedRemainderDay = cursorRemainderDay,
                )
                val encodedPending = if (built.windows.isNotEmpty()) SealedUsageBatchCodec.encode(built) else null
                if (persistBuiltBatch != null) {
                    persistBuiltBatch.invoke(built, encodedPending)
                } else if (encodedPending != null) {
                    writePendingBatchJson(encodedPending)
                }
                built
            }

            postBatch(batch, currentChildLocalDate)

            // Commit watermark/remainders and clear pending batch ONLY after 2xx.
            onBatchCommitted(batch)
            if (wasPendingReplay || batch.windows.isNotEmpty()) {
                writePendingBatchJson(null)
            }

            cursorStartMs = batch.batchEndMs
            cursorRemainders = batch.finalRemainderMap
            cursorRemainderDay = batch.finalRemainderDay
            batchesSent += 1

            val shouldDrainNext = batch.hasMoreWindows || (wasPendingReplay && endMs > batch.batchEndMs)
            if (!shouldDrainNext) break
        }
    }
}

/** Formats the zero-PII `OsraScreenTime` QA diagnostic line with the child's local date (#1729). */
internal object ScreenTimeDiagnosticFormatter {
    fun format(
        limitMinutes: Int,
        usedMinutes: Int,
        bonusMinutes: Int,
        dayType: String,
        childLocalDate: LocalDate,
    ): String = "limit=$limitMinutes used=$usedMinutes bonus=$bonusMinutes dayType=$dayType childDay=$childLocalDate"
}

/**
 * #1865: Zero-PII INFO log line emitted on each successful usage telemetry upload (2xx only).
 * Records upload timestamp, child local date, event-derived minutes, UsageStats backfill minutes,
 * uploaded total minutes, handset counter minutes, and window count — never package names or IDs.
 */
internal object UsageUploadLogFormatter {
    fun format(
        uploadedAt: Instant,
        childLocalDate: String,
        eventMinutes: Int,
        backfillMinutes: Int,
        uploadedTotalMinutes: Int,
        handsetCounterMinutes: Int,
        windowCount: Int,
    ): String =
        "usage_upload ok at=$uploadedAt childDay=$childLocalDate eventMin=$eventMinutes " +
            "backfillMin=$backfillMinutes uploadedTotalMin=$uploadedTotalMinutes " +
            "handsetCounterMin=$handsetCounterMinutes windows=$windowCount"
}
