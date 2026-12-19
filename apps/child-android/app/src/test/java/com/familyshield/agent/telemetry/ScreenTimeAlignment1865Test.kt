package com.familyshield.agent.telemetry

import com.familyshield.agent.data.UsageCounters
import com.familyshield.agent.data.db.UsageEventEntity
import com.familyshield.agent.enforcement.EssentialPackages
import java.io.File
import java.time.Instant
import java.time.LocalDate
import java.time.ZoneId
import java.time.ZonedDateTime
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * #1865: Pure-JVM proof that the Child Android daily counter ([UsageCounters.totalMinutes]) and the
 * uploaded telemetry total ([splitUsageAcrossMidnight] + [appendTodayBackfill]) use the exact same
 * foreground-event definition, and that successful usage uploads emit a zero-PII INFO log carrying
 * timestamp, event minutes, backfill minutes, uploaded total, and handset counter.
 *
 * Mutants:
 * - M1: Add `backfillAddedMinutes` onto `window.totalMinutes` or `legacyTotalMinutes` in
 *   `appendTodayBackfill` -> fails the backfill parity test (`uploadedTotal` exceeds `UsageCounters` by +2m).
 * - M2: Create a backfill-only window when `eventMinutes == 0` -> fails the zero-event backfill test
 *   (would trigger server per-app fallback before the first event window).
 * - M3: Move `UsageUploadLogFormatter.format` before `api.postTelemetry` or include package names ->
 *   fails the wiring-order and zero-PII log tests.
 */
class ScreenTimeAlignment1865Test {

    private val own = "com.osratech.child.full"
    private val dubai = ZoneId.of("Asia/Dubai")
    private val today = LocalDate.of(2026, 12, 13)

    private fun ms(h: Int, min: Int, sec: Int = 0): Long =
        ZonedDateTime.of(today.year, today.monthValue, today.dayOfMonth, h, min, sec, 0, dubai)
            .toInstant()
            .toEpochMilli()

    private fun ev(pkg: String, tsMs: Long) = UsageEventEntity(packageId = pkg, timestamp = tsMs)

    @Test
    fun `multi-window uploaded total matches UsageCounters exactly even when UsageStats backfill reports extra minutes`() {
        // Replay identical foreground transitions into BOTH UsageCounters (Child Home budget) and
        // two sequential upload windows (with sub-minute remainders carried between windows):
        // - 10:00:00..10:00:35 (35s) on com.app.a
        // - 10:00:35..10:01:20 (45s) on OSRA Home bucket -> 80s total so far (1m + 20s carry)
        // - 10:01:20..10:03:00 (100s) on com.app.b -> 180s total (3m exact at 10:03:00)
        // - 10:03:00 own overlay closes interval (0s credited during 10:03..10:05)
        // - 10:05:00..10:07:30 (150s) on com.app.a -> 330s total (5m + 30s carry)
        val w1Start = ms(10, 0, 0)
        val w1End = ms(10, 1, 20)
        val w2End = ms(10, 7, 30)

        val allEvents = listOf(
            ev("com.app.a", ms(10, 0, 0)),
            ev(EssentialPackages.SCREEN_ON_HOME_BUCKET, ms(10, 0, 35)),
            ev("com.app.b", ms(10, 1, 20)),
            ev(own, ms(10, 3, 0)),
            ev("com.app.a", ms(10, 5, 0)),
        )

        val counters = UsageCounters()
        counters.rebuildFromEvents(
            events = allEvents.map { it.packageId to it.timestamp },
            today = today,
            ownPackage = own,
        )
        val handsetMinutes = counters.totalMinutes(nowMs = w2End, today = today)
        assertEquals(5, handsetMinutes)

        // Window 1 [10:00:00, 10:01:20): 80s -> 1m uploaded + 20s total carry, plus 2m UsageStats backfill.
        val rawW1 = splitUsageAcrossMidnight(
            events = allEvents.filter { it.timestamp < w1End },
            windowStartMs = w1Start,
            windowEndMs = w1End,
            zoneId = dubai,
            ownPackage = own,
        )
        val batch1 = appendTodayBackfill(
            batch = rawW1,
            windowStartMs = w1Start,
            nowMs = w1End,
            todayLocalDate = today.toString(),
            backfillPerApp = mapOf("com.missed.app" to 2),
            backfillAddedMinutes = 2,
        )
        assertEquals(1, batch1.eventTotalMinutes)
        assertEquals(2, batch1.backfillMinutes)
        assertEquals(1, batch1.legacyTotalMinutes)
        assertEquals(1, batch1.windows.single().totalMinutes)
        // Separately reported per-app usage history still keeps the backfilled app row.
        assertEquals(2, batch1.windows.single().appUsage.first { it.packageId == "com.missed.app" }.minutes)

        // Window 2 [10:01:20, 10:07:30): 100s + 150s + 20s carry = 270s -> 4m uploaded + 30s carry, plus 1m backfill.
        val rawW2 = splitUsageAcrossMidnight(
            events = allEvents.filter { it.timestamp >= w1End && it.timestamp < w2End },
            windowStartMs = w1End,
            windowEndMs = w2End,
            zoneId = dubai,
            ownPackage = own,
            carriedMs = batch1.finalRemainderMap,
            carriedRemainderDay = batch1.finalRemainderDay,
        )
        val batch2 = appendTodayBackfill(
            batch = rawW2,
            windowStartMs = w1End,
            nowMs = w2End,
            todayLocalDate = today.toString(),
            backfillPerApp = mapOf("com.other.missed" to 1),
            backfillAddedMinutes = 1,
        )
        assertEquals(4, batch2.eventTotalMinutes)
        assertEquals(1, batch2.backfillMinutes)
        assertEquals(4, batch2.legacyTotalMinutes)
        assertEquals(4, batch2.windows.single().totalMinutes)

        val cumulativeUploadedTotal = batch1.windows.sumOf { it.totalMinutes } + batch2.windows.sumOf { it.totalMinutes }
        assertEquals(
            "Cumulative uploaded totalMinutes must match handset UsageCounters.totalMinutes exactly",
            handsetMinutes,
            cumulativeUploadedTotal,
        )
    }

    @Test
    fun `zero-event upload defers UsageStats backfill for next same-day event window without double counting`() {
        // Codex #1881#7691655772 exact two-upload regression:
        // Same bucket, synthetic counter 5 -> 8 on upload #1 (no events), then 8 -> 8 with a 1-min
        // event on upload #2, then 8 -> 8 with a 1-min event on upload #3.
        val bucket = ms(0, 0, 0)
        val initialSnapshot = mapOf("com.missed.app" to 5)

        // Upload #1 [11:00, 11:05): 0 foreground events -> hasTodayEventWindow = false
        val u1Start = ms(11, 0, 0)
        val u1End = ms(11, 5, 0)
        val u1Split = splitUsageAcrossMidnight(
            events = emptyList(),
            windowStartMs = u1Start,
            windowEndMs = u1End,
            zoneId = dubai,
            ownPackage = own,
        )
        val u1HasTodayWindow = u1Split.windows.any { it.childLocalDate == today.toString() }
        assertFalse(u1HasTodayWindow)
        val u1FreshDelta = UsageStatsDelta.deltaForUpload(
            totalMinutes = 8,
            lastSeenMinutes = initialSnapshot["com.missed.app"],
            rollover = UsageStatsDelta.isRollover(bucket, bucket, initialSnapshot, mapOf("com.missed.app" to 8)),
            hasSnapshot = true,
        )
        assertEquals(3, u1FreshDelta)
        val u1Resolved = UsageStatsDelta.resolveDeferredBackfill(
            existingDay = null,
            existingDeferred = emptyMap(),
            todayLocalDate = today.toString(),
            freshBackfill = mapOf("com.missed.app" to u1FreshDelta),
            hasTodayEventWindow = u1HasTodayWindow,
            eventPackages = u1Split.eventPackages,
        )
        assertTrue("Upload #1 must not attach backfill without a today event window", u1Resolved.attachedPerApp.isEmpty())
        assertEquals(0, u1Resolved.attachedMinutes)
        assertEquals(today.toString(), u1Resolved.nextDeferredDay)
        assertEquals(mapOf("com.missed.app" to 3), u1Resolved.nextDeferredPerApp)
        val u1Batch = appendTodayBackfill(
            batch = u1Split,
            windowStartMs = u1Start,
            nowMs = u1End,
            todayLocalDate = today.toString(),
            backfillPerApp = u1Resolved.attachedPerApp,
            backfillAddedMinutes = u1Resolved.attachedMinutes,
        )
        assertEquals(0, u1Batch.legacyTotalMinutes)
        assertEquals(0, u1Batch.backfillMinutes)
        assertTrue(u1Batch.windows.isEmpty())
        assertTrue(u1Batch.legacyAppUsage.isEmpty())

        // Upload #2 [11:05, 11:06): 1-min foreground event on com.app.a; snapshot already advanced 8 -> 8 (0 fresh delta)
        val u2Start = ms(11, 5, 0)
        val u2End = ms(11, 6, 0)
        val u2Split = splitUsageAcrossMidnight(
            events = listOf(ev("com.app.a", u2Start)),
            windowStartMs = u2Start,
            windowEndMs = u2End,
            zoneId = dubai,
            ownPackage = own,
        )
        val u2HasTodayWindow = u2Split.windows.any { it.childLocalDate == today.toString() }
        assertTrue(u2HasTodayWindow)
        val u2FreshDelta = UsageStatsDelta.deltaForUpload(
            totalMinutes = 8,
            lastSeenMinutes = 8,
            rollover = false,
            hasSnapshot = true,
        )
        assertEquals(0, u2FreshDelta)
        val u2Resolved = UsageStatsDelta.resolveDeferredBackfill(
            existingDay = u1Resolved.nextDeferredDay,
            existingDeferred = u1Resolved.nextDeferredPerApp,
            todayLocalDate = today.toString(),
            freshBackfill = emptyMap(),
            hasTodayEventWindow = u2HasTodayWindow,
            eventPackages = u2Split.eventPackages,
        )
        assertEquals(mapOf("com.missed.app" to 3), u2Resolved.attachedPerApp)
        assertEquals(3, u2Resolved.attachedMinutes)
        assertEquals(null, u2Resolved.nextDeferredDay)
        assertTrue(u2Resolved.nextDeferredPerApp.isEmpty())
        val u2Batch = appendTodayBackfill(
            batch = u2Split,
            windowStartMs = u2Start,
            nowMs = u2End,
            todayLocalDate = today.toString(),
            backfillPerApp = u2Resolved.attachedPerApp,
            backfillAddedMinutes = u2Resolved.attachedMinutes,
        )
        assertEquals(1, u2Batch.legacyTotalMinutes)
        assertEquals(1, u2Batch.windows.single().totalMinutes)
        assertEquals(3, u2Batch.backfillMinutes)
        assertEquals(3, u2Batch.windows.single().appUsage.first { it.packageId == "com.missed.app" }.minutes)
        assertEquals(3, u2Batch.legacyAppUsage.first { it.packageId == "com.missed.app" }.minutes)

        // Upload #3 [11:06, 11:07): 1-min event, counter stays 8 -> 8 -> deferred store empty, zero double-counting!
        val u3Resolved = UsageStatsDelta.resolveDeferredBackfill(
            existingDay = u2Resolved.nextDeferredDay,
            existingDeferred = u2Resolved.nextDeferredPerApp,
            todayLocalDate = today.toString(),
            freshBackfill = emptyMap(),
            hasTodayEventWindow = true,
            eventPackages = setOf("com.app.a"),
        )
        assertTrue(u3Resolved.attachedPerApp.isEmpty())
        assertEquals(0, u3Resolved.attachedMinutes)
    }

    @Test
    fun `resolveDeferredBackfill resets across day rollover, skips event-covered apps, and dedupes across HTTP retry`() {
        val nextDay = today.plusDays(1).toString()

        // 1. Day rollover drops yesterday's unattached deferred deltas so they never leak into today.
        val afterMidnight = UsageStatsDelta.resolveDeferredBackfill(
            existingDay = today.toString(),
            existingDeferred = mapOf("com.missed.app" to 3),
            todayLocalDate = nextDay,
            freshBackfill = mapOf("com.today.missed" to 2),
            hasTodayEventWindow = true,
        )
        assertEquals(mapOf("com.today.missed" to 2), afterMidnight.attachedPerApp)
        assertEquals(2, afterMidnight.attachedMinutes)

        // 2. Same-day accumulation across two empty uploads sums cleanly (3 + 2 = 5) and clears on attach.
        val secondEmpty = UsageStatsDelta.resolveDeferredBackfill(
            existingDay = today.toString(),
            existingDeferred = mapOf("com.missed.app" to 3),
            todayLocalDate = today.toString(),
            freshBackfill = mapOf("com.missed.app" to 2),
            hasTodayEventWindow = false,
        )
        assertEquals(0, secondEmpty.attachedMinutes)
        assertEquals(mapOf("com.missed.app" to 5), secondEmpty.nextDeferredPerApp)

        // 3. Retry dedupe: once sealed into pendingUsageBatchJson, an HTTP failure + retry replays the
        //    exact sealed batch once without re-reading deferred backfill or double-counting.
        var persistedBatchJson: String? = null
        var deferredDay: String? = today.toString()
        var deferredMap: Map<String, Int> = mapOf("com.missed.app" to 3)
        var postAttempts = 0
        val postedTotals = mutableListOf<Pair<Int, Int>>()
        val start = ms(12, 0, 0)
        val end = ms(12, 1, 0)
        val coordinator = UsageTelemetryBatchCoordinator(
            zoneIdProvider = { dubai },
            ownPackage = own,
            readEvents = { _, _ -> listOf(ev("com.app.a", start)) },
            readPendingBatchJson = { persistedBatchJson },
            writePendingBatchJson = { persistedBatchJson = it },
            buildBatchOverride = { events, fromMs, endMs, tz, carried, carriedDay ->
                val split = splitUsageAcrossMidnight(events, fromMs, endMs, tz, own, carried, carriedDay)
                val day = Instant.ofEpochMilli(endMs).atZone(tz).toLocalDate().toString()
                val res = UsageStatsDelta.resolveDeferredBackfill(
                    existingDay = deferredDay,
                    existingDeferred = deferredMap,
                    todayLocalDate = day,
                    freshBackfill = emptyMap(),
                    hasTodayEventWindow = split.windows.any { it.childLocalDate == day },
                    eventPackages = split.eventPackages,
                )
                deferredDay = res.nextDeferredDay
                deferredMap = res.nextDeferredPerApp
                appendTodayBackfill(split, fromMs, endMs, day, res.attachedPerApp, res.attachedMinutes)
            },
            postBatch = { batch, _ ->
                postAttempts++
                if (postAttempts == 1) throw java.io.IOException("simulated transient failure")
                postedTotals.add(batch.legacyTotalMinutes to batch.backfillMinutes)
            },
            onBatchCommitted = { },
        )
        val failed = runCatching {
            kotlinx.coroutines.runBlocking {
                coordinator.flush(start, end, emptyMap(), today.toString())
            }
        }
        assertTrue("First attempt should propagate HTTP failure", failed.isFailure)
        assertNotNull("Sealed batch must stay persisted for exact retry", persistedBatchJson)
        assertTrue("Deferred store cleared when batch sealed", deferredMap.isEmpty())

        kotlinx.coroutines.runBlocking {
            coordinator.flush(start, end, emptyMap(), today.toString())
        }
        assertEquals(2, postAttempts)
        assertEquals(listOf(1 to 3), postedTotals)
        assertEquals(null, persistedBatchJson)
    }

    @Test
    fun `same-day same-app deferred minutes survive when next window has events for the same app without later replay (#1881 7694013316)`() {
        // Codex #1881#7694013316 finding 1:
        // App A goes 5 -> 8 with no events (deferred 3m), next window has a 1-min event for A
        // (and 0 fresh backfill overlap, plus a synthetic fresh overlap that MUST yield to eventPackages),
        // then upload #3 has another 1-min event for A -> expect 1 budget min, 4 app mins on upload #2
        // and 0 deferred replay on upload #3.
        val appA = "com.same.app"
        val bucket = ms(0, 0, 0)

        // Upload #1 [11:00, 11:05): 0 events, A counter 5 -> 8 (delta = 3)
        val u1Start = ms(11, 0, 0)
        val u1End = ms(11, 5, 0)
        val u1Split = splitUsageAcrossMidnight(emptyList(), u1Start, u1End, dubai, own)
        val u1Delta = UsageStatsDelta.deltaForUpload(8, 5, rollover = false, hasSnapshot = true)
        assertEquals(3, u1Delta)
        val u1Res = UsageStatsDelta.resolveDeferredBackfill(
            existingDay = null,
            existingDeferred = emptyMap(),
            todayLocalDate = today.toString(),
            freshBackfill = mapOf(appA to u1Delta),
            hasTodayEventWindow = u1Split.windows.any { it.childLocalDate == today.toString() },
            eventPackages = u1Split.eventPackages,
        )
        assertEquals(0, u1Res.attachedMinutes)
        assertEquals(mapOf(appA to 3), u1Res.nextDeferredPerApp)

        // Upload #2 [11:05, 11:06): 1-min foreground event for app A; pass a fresh overlap too to prove
        // fresh overlap yields to eventPackages while prior deferred 3m is preserved.
        val u2Start = ms(11, 5, 0)
        val u2End = ms(11, 6, 0)
        val u2Split = splitUsageAcrossMidnight(listOf(ev(appA, u2Start)), u2Start, u2End, dubai, own)
        val u2Res = UsageStatsDelta.resolveDeferredBackfill(
            existingDay = u1Res.nextDeferredDay,
            existingDeferred = u1Res.nextDeferredPerApp,
            todayLocalDate = today.toString(),
            freshBackfill = mapOf(appA to 2), // fresh overlap for A must be skipped by eventPackages
            hasTodayEventWindow = u2Split.windows.any { it.childLocalDate == today.toString() },
            eventPackages = u2Split.eventPackages,
        )
        assertEquals(mapOf(appA to 3), u2Res.attachedPerApp)
        assertEquals(3, u2Res.attachedMinutes)
        assertEquals(null, u2Res.nextDeferredDay)
        assertTrue(u2Res.nextDeferredPerApp.isEmpty())

        val u2Batch = appendTodayBackfill(u2Split, u2Start, u2End, today.toString(), u2Res.attachedPerApp, u2Res.attachedMinutes)
        assertEquals(1, u2Batch.legacyTotalMinutes)
        assertEquals(1, u2Batch.windows.single().totalMinutes)
        assertEquals(3, u2Batch.backfillMinutes)
        assertEquals(4, u2Batch.windows.single().appUsage.first { it.packageId == appA }.minutes)
        assertEquals(4, u2Batch.legacyAppUsage.first { it.packageId == appA }.minutes)

        // Upload #3 [11:06, 11:07): 1-min event for app A, counter flat -> 1 budget min, 1 app min, 0 replay.
        val u3Start = ms(11, 6, 0)
        val u3End = ms(11, 7, 0)
        val u3Split = splitUsageAcrossMidnight(listOf(ev(appA, u3Start)), u3Start, u3End, dubai, own)
        val u3Res = UsageStatsDelta.resolveDeferredBackfill(
            existingDay = u2Res.nextDeferredDay,
            existingDeferred = u2Res.nextDeferredPerApp,
            todayLocalDate = today.toString(),
            freshBackfill = emptyMap(),
            hasTodayEventWindow = u3Split.windows.any { it.childLocalDate == today.toString() },
            eventPackages = u3Split.eventPackages,
        )
        assertEquals(0, u3Res.attachedMinutes)
        val u3Batch = appendTodayBackfill(u3Split, u3Start, u3End, today.toString(), u3Res.attachedPerApp, u3Res.attachedMinutes)
        assertEquals(1, u3Batch.legacyTotalMinutes)
        assertEquals(1, u3Batch.windows.single().appUsage.first { it.packageId == appA }.minutes)
        assertEquals(0, u3Batch.backfillMinutes)
    }

    @Test
    fun `failed atomic save leaves durable snapshot and deferred state intact so next rebuild recovers all minutes (#1881 7694013316)`() {
        // Codex #1881#7694013316 finding 2:
        // Simulate interruption right before durable atomic commit both on empty upload #1 (snapshot -> deferred)
        // and on event upload #2 (deferred -> pendingBatch), then rebuild from the last durable state.
        val appA = "com.same.app"
        val bucket = ms(0, 0, 0)

        // Durable store state (only mutated inside atomic commit).
        var durableSnapshotBucket: Long? = bucket
        var durableSnapshotTotals: Map<String, Int> = mapOf(appA to 5)
        var durableDeferredDay: String? = null
        var durableDeferredMap: Map<String, Int> = emptyMap()
        var durablePendingBatchJson: String? = null

        var currentUsageStats: Map<String, Int> = mapOf(appA to 8)
        var currentEvents: List<UsageEventEntity> = emptyList()
        var failNextAtomicSave = true
        val posted = mutableListOf<Triple<Int, Int, Int>>() // (budget, appA mins, backfillMin)

        // Staged transition computed inside buildBatchOverride, committed ONLY inside persistBuiltBatch.
        var stagedNextSnapshot: Map<String, Int>? = null
        var stagedDeferredDay: String? = null
        var stagedDeferredMap: Map<String, Int>? = null

        val coordinator = UsageTelemetryBatchCoordinator(
            zoneIdProvider = { dubai },
            ownPackage = own,
            readEvents = { _, _ -> currentEvents },
            readPendingBatchJson = { durablePendingBatchJson },
            writePendingBatchJson = { durablePendingBatchJson = it },
            buildBatchOverride = { events, fromMs, endMs, tz, carried, carriedDay ->
                val split = splitUsageAcrossMidnight(events, fromMs, endMs, tz, own, carried, carriedDay)
                val day = Instant.ofEpochMilli(endMs).atZone(tz).toLocalDate().toString()
                val hasToday = split.windows.any { it.childLocalDate == day }
                val fresh = LinkedHashMap<String, Int>()
                val rollover = UsageStatsDelta.isRollover(durableSnapshotBucket, bucket, durableSnapshotTotals, currentUsageStats)
                for ((pkg, total) in currentUsageStats) {
                    if (pkg in split.eventPackages) continue
                    val d = UsageStatsDelta.deltaForUpload(total, durableSnapshotTotals[pkg], rollover, durableSnapshotBucket != null)
                    if (d > 0) fresh[pkg] = d
                }
                val res = UsageStatsDelta.resolveDeferredBackfill(
                    existingDay = durableDeferredDay,
                    existingDeferred = durableDeferredMap,
                    todayLocalDate = day,
                    freshBackfill = fresh,
                    hasTodayEventWindow = hasToday,
                    eventPackages = split.eventPackages,
                )
                stagedNextSnapshot = currentUsageStats
                stagedDeferredDay = res.nextDeferredDay
                stagedDeferredMap = res.nextDeferredPerApp
                appendTodayBackfill(split, fromMs, endMs, day, res.attachedPerApp, res.attachedMinutes)
            },
            persistBuiltBatch = { _, encodedPending ->
                if (failNextAtomicSave) {
                    failNextAtomicSave = false
                    throw java.io.IOException("simulated interruption before atomic DataStore commit")
                }
                // Single atomic commit of all three durable pieces.
                if (encodedPending != null) durablePendingBatchJson = encodedPending
                stagedNextSnapshot?.let {
                    durableSnapshotBucket = bucket
                    durableSnapshotTotals = it
                }
                stagedDeferredMap?.let {
                    durableDeferredDay = stagedDeferredDay
                    durableDeferredMap = it
                }
            },
            postBatch = { batch, _ ->
                val appAMins = batch.windows.singleOrNull()?.appUsage?.firstOrNull { it.packageId == appA }?.minutes ?: 0
                posted.add(Triple(batch.legacyTotalMinutes, appAMins, batch.backfillMinutes))
            },
            onBatchCommitted = { },
        )

        // Phase 1a: Upload #1 (empty, 5->8) interrupted during atomic save -> durable state UNCHANGED.
        val u1Fail = runCatching {
            kotlinx.coroutines.runBlocking { coordinator.flush(ms(11, 0), ms(11, 5), emptyMap(), today.toString()) }
        }
        assertTrue(u1Fail.isFailure)
        assertEquals(mapOf(appA to 5), durableSnapshotTotals)
        assertTrue(durableDeferredMap.isEmpty())
        assertEquals(null, durablePendingBatchJson)

        // Phase 1b: Retry Upload #1 from last durable state -> atomically commits snapshot=8 and deferred={A: 3}.
        kotlinx.coroutines.runBlocking { coordinator.flush(ms(11, 0), ms(11, 5), emptyMap(), today.toString()) }
        assertEquals(mapOf(appA to 8), durableSnapshotTotals)
        assertEquals(mapOf(appA to 3), durableDeferredMap)
        assertEquals(listOf(Triple(0, 0, 0)), posted)

        // Phase 2a: Upload #2 (1-min event for A, 8->8) interrupted during atomic save -> deferred={A: 3} STILL intact!
        currentEvents = listOf(ev(appA, ms(11, 5)))
        failNextAtomicSave = true
        val u2Fail = runCatching {
            kotlinx.coroutines.runBlocking { coordinator.flush(ms(11, 5), ms(11, 6), emptyMap(), today.toString()) }
        }
        assertTrue(u2Fail.isFailure)
        assertEquals(mapOf(appA to 3), durableDeferredMap)
        assertEquals(null, durablePendingBatchJson)

        // Phase 2b: Retry Upload #2 from last durable state -> atomically clears deferred + persists pendingBatch,
        //           posts (budget=1, appA=4, backfill=3), and clears pendingBatch on 2xx.
        kotlinx.coroutines.runBlocking { coordinator.flush(ms(11, 5), ms(11, 6), emptyMap(), today.toString()) }
        assertTrue(durableDeferredMap.isEmpty())
        assertEquals(null, durablePendingBatchJson)
        assertEquals(listOf(Triple(0, 0, 0), Triple(1, 4, 3)), posted)

        // Phase 3: Upload #3 (1-min event for A, 8->8) -> no replay: (budget=1, appA=1, backfill=0).
        currentEvents = listOf(ev(appA, ms(11, 6)))
        kotlinx.coroutines.runBlocking { coordinator.flush(ms(11, 6), ms(11, 7), emptyMap(), today.toString()) }
        assertEquals(listOf(Triple(0, 0, 0), Triple(1, 4, 3), Triple(1, 1, 0)), posted)
    }

    @Test
    fun `UsageReporter and AgentSettings wire atomic batch-backfill transition plus consent and pairing clears`() {
        val reporter = sourceFile("app/src/main/java/com/familyshield/agent/telemetry/UsageReporter.kt")
        val settings = sourceFile("app/src/main/java/com/familyshield/agent/data/AgentSettings.kt")
        assertTrue(
            "buildBatchOverride must resolve deferred backfill through UsageStatsDelta.resolveDeferredBackfill",
            reporter.contains("UsageStatsDelta.resolveDeferredBackfill("),
        )
        assertTrue(
            "buildBatchOverride must stage snapshot without committing separately",
            reporter.contains("persistSnapshot = false"),
        )
        assertTrue(
            "UsageReporter must commit pending batch, snapshot, and deferred state atomically via persistBuiltBatch",
            reporter.contains("persistBuiltBatch =") && reporter.contains("settings.commitUsageBatchTransition("),
        )
        val commitBlock = settings.substringAfter("suspend fun commitUsageBatchTransition(").substringBefore("/** Synchronous snapshot")
        assertTrue("commitUsageBatchTransition must write pending batch in the same store.edit", commitBlock.contains("prefs[KEY_PENDING_USAGE_BATCH]"))
        assertTrue("commitUsageBatchTransition must write UsageStats snapshot in the same store.edit", commitBlock.contains("prefs[KEY_USAGE_STATS_SNAPSHOT]"))
        assertTrue("commitUsageBatchTransition must write deferred backfill in the same store.edit", commitBlock.contains("prefs[KEY_DEFERRED_BACKFILL]"))
        val resetBlock = reporter.substringAfter("CommsConsentPolicy.resetTo(").substringBefore("if (consent.isPaused())")
        val clearIdx = resetBlock.indexOf("settings.resetUsageStateForConsent()")
        val baselineIdx = resetBlock.indexOf("settings.setUsageStatsSnapshot(bucketBegin, totals)")
        val watermarkIdx = resetBlock.indexOf("stateDao.set(AgentStateEntity(KEY_WATERMARK, restartFrom))")
        val deleteIdx = resetBlock.indexOf("dao.deleteOlderThan(restartFrom)")
        val epochIdx = resetBlock.indexOf("stateDao.set(AgentStateEntity(KEY_CONSENT_EPOCH, epoch))")
        assertTrue("consent reset must atomically clear usage state first", clearIdx >= 0)
        assertTrue("fresh UsageStats baseline must run after atomic clear", baselineIdx > clearIdx)
        assertTrue("Room watermark/delete must run before recording KEY_CONSENT_EPOCH", watermarkIdx > baselineIdx && deleteIdx > watermarkIdx)
        assertTrue("KEY_CONSENT_EPOCH must be committed LAST after all clears", epochIdx > deleteIdx)
        val consentClearFn = settings.substringAfter("suspend fun resetUsageStateForConsent()").substringBefore("suspend fun commitUsageBatchTransition(")
        assertTrue(consentClearFn.contains("prefs.remove(KEY_USAGE_REMAINDER_MS)"))
        assertTrue(consentClearFn.contains("prefs.remove(KEY_USAGE_REMAINDER_DAY)"))
        assertTrue(consentClearFn.contains("prefs.remove(KEY_PENDING_USAGE_BATCH)"))
        assertTrue(consentClearFn.contains("prefs.remove(KEY_DEFERRED_BACKFILL_DAY)"))
        assertTrue(consentClearFn.contains("prefs.remove(KEY_DEFERRED_BACKFILL)"))
        assertTrue(consentClearFn.contains("prefs.remove(KEY_USAGE_STATS_SNAPSHOT)"))
        val savePairingBlock = settings.substringAfter("suspend fun savePairing(").substringBefore("suspend fun clearPairing(")
        val clearPairingBlock = settings.substringAfter("suspend fun clearPairing(").substringBefore("fun baseUrlSync(")
        assertTrue("savePairing must clear deferred backfill", savePairingBlock.contains("it.remove(KEY_DEFERRED_BACKFILL)"))
        assertTrue("clearPairing must clear deferred backfill", clearPairingBlock.contains("it.remove(KEY_DEFERRED_BACKFILL)"))
    }

    @Test
    fun `interrupted consent reset retries before upload, invalidates stale snapshot, and keeps post-grant events`() {
        val appOld = "com.pregrant.app"
        val appNew = "com.postgrant.app"
        val bucket = ms(0, 0, 0)
        val resumedAt = ms(12, 0, 0)
        val postGrantEnd = ms(12, 2, 0)

        // Pre-grant durable state before consent withdrawal & re-grant (epoch 0 -> 1).
        var appliedEpoch = 0L
        var durableSnapshotBucket: Long? = bucket
        var durableSnapshotTotals: Map<String, Int> = mapOf(appOld to 5)
        var durableDeferredDay: String? = today.toString()
        var durableDeferredMap: Map<String, Int> = mapOf(appOld to 3)
        var durablePendingBatch: String? = """{"windows":[],"legacyTotalMinutes":9,"legacyAppUsage":[],"batchEndMs":${ms(11, 30)},"finalRemainderMap":{},"finalRemainderDay":"$today","hasMoreWindows":false}"""
        val durableEvents = mutableListOf(
            ev(appOld, ms(11, 10)), // pre-grant event: must be deleted
            ev(appNew, ms(12, 0)),  // post-grant event: must survive
        )

        var failClearOnce = true
        var usageStatsAvailable = false // force unavailable baseline to prove stale snapshot is invalidated

        fun runConsentResetIfDue() {
            val epoch = 1L
            val restartFrom = com.familyshield.agent.comms.CommsConsentPolicy.resetTo(
                storedEpoch = appliedEpoch,
                epoch = epoch,
                paused = false,
                resumedAtMs = resumedAt,
            ) ?: return
            if (failClearOnce) {
                failClearOnce = false
                throw java.io.IOException("simulated interruption during consent clear")
            }
            // Step 1: atomic clear (including invalidating stale UsageStats snapshot).
            durableDeferredDay = null
            durableDeferredMap = emptyMap()
            durablePendingBatch = null
            durableSnapshotBucket = null
            durableSnapshotTotals = emptyMap()
            // Step 2: fresh baseline only if available.
            if (usageStatsAvailable) {
                durableSnapshotBucket = bucket
                durableSnapshotTotals = mapOf(appOld to 12)
            }
            // Step 3: delete older events (< restartFrom); post-grant events survive.
            durableEvents.removeAll { it.timestamp < restartFrom }
            // Step 4: commit KEY_CONSENT_EPOCH LAST.
            appliedEpoch = epoch
        }

        // Attempt 1: interrupted before clear commits -> epoch MUST stay 0 so reset remains due!
        val firstAttempt = runCatching { runConsentResetIfDue() }
        assertTrue(firstAttempt.isFailure)
        assertEquals(0L, appliedEpoch)
        assertNotNull(
            "Reset must remain due after interrupted clear",
            com.familyshield.agent.comms.CommsConsentPolicy.resetTo(appliedEpoch, 1L, paused = false, resumedAtMs = resumedAt),
        )

        // Attempt 2 (after restart): reset retries cleanly before any upload.
        runConsentResetIfDue()
        assertEquals(1L, appliedEpoch)
        assertTrue(durableDeferredMap.isEmpty())
        assertEquals(null, durablePendingBatch)
        assertEquals(null, durableSnapshotBucket)

        // Now run post-grant upload with UsageStats reporting pre-grant/paused counter (12) while
        // snapshot was invalidated (storedBucket == null -> hasSnapshot = false -> 0 paused-window delta).
        val postSplit = splitUsageAcrossMidnight(
            events = durableEvents,
            windowStartMs = resumedAt,
            windowEndMs = postGrantEnd,
            zoneId = dubai,
            ownPackage = own,
        )
        val deltaWithInvalidatedSnapshot = UsageStatsDelta.deltaForUpload(
            totalMinutes = 12,
            lastSeenMinutes = durableSnapshotTotals[appOld],
            rollover = UsageStatsDelta.isRollover(durableSnapshotBucket, bucket, durableSnapshotTotals, mapOf(appOld to 12)),
            hasSnapshot = durableSnapshotBucket != null,
        )
        assertEquals("Invalidated snapshot must not emit paused-window UsageStats totals", 0, deltaWithInvalidatedSnapshot)

        val resolved = UsageStatsDelta.resolveDeferredBackfill(
            existingDay = durableDeferredDay,
            existingDeferred = durableDeferredMap,
            todayLocalDate = today.toString(),
            freshBackfill = emptyMap(),
            hasTodayEventWindow = postSplit.windows.any { it.childLocalDate == today.toString() },
            eventPackages = postSplit.eventPackages,
        )
        assertEquals(0, resolved.attachedMinutes)
        val finalBatch = appendTodayBackfill(postSplit, resumedAt, postGrantEnd, today.toString(), resolved.attachedPerApp, resolved.attachedMinutes)
        assertEquals(2, finalBatch.legacyTotalMinutes)
        assertEquals(listOf(appNew), finalBatch.windows.single().appUsage.map { it.packageId })
    }

    @Test
    fun `UsageUploadLogFormatter emits exact required fields with zero package names or PII`() {
        val line = UsageUploadLogFormatter.format(
            uploadedAt = Instant.parse("2026-12-13T18:28:05Z"),
            childLocalDate = "2026-12-13",
            eventMinutes = 4,
            backfillMinutes = 2,
            uploadedTotalMinutes = 4,
            handsetCounterMinutes = 41,
            windowCount = 1,
        )
        assertEquals(
            "usage_upload ok at=2026-12-13T18:28:05Z childDay=2026-12-13 eventMin=4 backfillMin=2 uploadedTotalMin=4 handsetCounterMin=41 windows=1",
            line,
        )
        assertFalse(line.contains("com."))
        assertFalse(line.contains("packageId"))
    }

    @Test
    fun `SealedUsageBatchCodec preserves eventTotalMinutes and backfillMinutes and decodes legacy JSON`() {
        val start = ms(12, 0, 0)
        val end = ms(12, 3, 0)
        val batch = appendTodayBackfill(
            batch = splitUsageAcrossMidnight(
                events = listOf(ev("com.app.study", start)),
                windowStartMs = start,
                windowEndMs = end,
                zoneId = dubai,
                ownPackage = own,
            ),
            windowStartMs = start,
            nowMs = end,
            todayLocalDate = today.toString(),
            backfillPerApp = mapOf("com.missed.app" to 2),
            backfillAddedMinutes = 2,
        )
        val decoded = SealedUsageBatchCodec.decode(SealedUsageBatchCodec.encode(batch))
        assertEquals(batch, decoded)

        // Legacy persisted JSON written before #1865 (missing eventTotalMinutes / backfillMinutes) decodes safely.
        val legacyJson = """{"windows":[],"legacyTotalMinutes":0,"legacyAppUsage":[],"batchEndMs":$end,"finalRemainderMap":{},"finalRemainderDay":"2026-12-13","hasMoreWindows":false}"""
        val legacyDecoded = SealedUsageBatchCodec.decode(legacyJson)
        assertNotNull(legacyDecoded)
        assertEquals(0, legacyDecoded!!.eventTotalMinutes)
        assertEquals(0, legacyDecoded.backfillMinutes)
    }

    @Test
    fun `UsageReporter logs UsageUploadLogFormatter at INFO strictly after postTelemetry succeeds`() {
        val reporter = sourceFile("app/src/main/java/com/familyshield/agent/telemetry/UsageReporter.kt")
        val postBlock = reporter.substringAfter("postBatch = {").substringBefore("onBatchCommitted = {")
        val postCallIdx = postBlock.indexOf("api.postTelemetry(")
        val logCallIdx = postBlock.indexOf("Log.i(")
        val formatterIdx = postBlock.indexOf("UsageUploadLogFormatter.format(")
        assertTrue("postBatch must call api.postTelemetry", postCallIdx >= 0)
        assertTrue("postBatch must log INFO with UsageUploadLogFormatter", logCallIdx > postCallIdx)
        assertTrue("UsageUploadLogFormatter must be called inside the INFO log after postTelemetry", formatterIdx > logCallIdx)
    }

    private fun sourceFile(relative: String): String {
        var dir: File? = File(System.getProperty("user.dir")).absoluteFile
        while (dir != null) {
            val candidate = File(dir, relative)
            if (candidate.isFile) return candidate.readText()
            dir = dir.parentFile
        }
        throw AssertionError("could not find $relative from ${System.getProperty("user.dir")}")
    }
}
