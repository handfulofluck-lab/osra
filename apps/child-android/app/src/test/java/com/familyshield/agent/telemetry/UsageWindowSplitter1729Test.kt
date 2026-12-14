package com.familyshield.agent.telemetry

import com.familyshield.agent.data.db.UsageEventEntity
import com.familyshield.agent.enforcement.EssentialPackages
import java.io.File
import java.io.IOException
import java.time.Instant
import java.time.LocalDate
import java.time.ZoneId
import java.time.ZonedDateTime
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * Pure-JVM tests for #1729: child-local midnight splitting, DST boundaries, sub-minute remainder
 * reset at midnight, sealed-batch exact replay after dropped responses, >14-window offline backlog
 * paging, and OsraScreenTime childDay diagnostic formatting.
 */
class UsageWindowSplitter1729Test {

    private val own = "com.familyshield.agent"
    private val dubai = ZoneId.of("Asia/Dubai")
    private val newYork = ZoneId.of("America/New_York")

    private fun ms(zone: ZoneId, y: Int, m: Int, d: Int, h: Int, min: Int, sec: Int = 0): Long =
        ZonedDateTime.of(y, m, d, h, min, sec, 0, zone).toInstant().toEpochMilli()

    private fun ev(pkg: String, tsMs: Long) = UsageEventEntity(packageId = pkg, timestamp = tsMs)

    @Test
    fun `session spanning 23h45 to 00h20 splits at exact local midnight into two dated windows`() {
        val start = ms(dubai, 2026, 12, 12, 23, 45)
        val end = ms(dubai, 2026, 12, 13, 0, 20)
        // Continuous heartbeats every 4 min from 23:45 through 00:17 so no gap hits MAX_GAP_MS.
        val events = mutableListOf<UsageEventEntity>()
        var t = start
        while (t < end) {
            events.add(ev("com.google.android.youtube", t))
            t += 4 * 60_000L
        }

        val batch = splitUsageAcrossMidnight(
            events = events,
            windowStartMs = start,
            windowEndMs = end,
            zoneId = dubai,
            ownPackage = own,
        )

        // Mutant: unsplit aggregation merges all 35 minutes into one window dated 2026-12-13.
        assertFalse(batch.hasMoreWindows)
        assertEquals(end, batch.batchEndMs)
        assertEquals(2, batch.windows.size)

        val day1 = batch.windows[0]
        val day2 = batch.windows[1]
        val midnight = ms(dubai, 2026, 12, 13, 0, 0)
        assertEquals("2026-12-12", day1.childLocalDate)
        assertEquals("android:$start-$midnight", day1.windowId)
        assertEquals(Instant.ofEpochMilli(start).toString(), day1.startedAt)
        assertEquals(Instant.ofEpochMilli(midnight).toString(), day1.endedAt)
        assertEquals(15, day1.totalMinutes)
        assertEquals(15, day1.appUsage.single().minutes)

        assertEquals("2026-12-13", day2.childLocalDate)
        assertEquals("android:$midnight-$end", day2.windowId)
        assertEquals(Instant.ofEpochMilli(midnight).toString(), day2.startedAt)
        assertEquals(Instant.ofEpochMilli(end).toString(), day2.endedAt)
        assertEquals(20, day2.totalMinutes)
        assertEquals(20, day2.appUsage.single().minutes)
    }

    @Test
    fun `single foreground gap straddling midnight and exact-midnight event split cleanly`() {
        val start = ms(dubai, 2026, 12, 12, 23, 58)
        val midnight = ms(dubai, 2026, 12, 13, 0, 0)
        val end = ms(dubai, 2026, 12, 13, 0, 5)
        // Event A at 23:58 runs across midnight to 00:02 (4m total: 2m Dec 12, 2m Dec 13).
        // Event B at exact 00:00:00.000 test: put A at 23:58 -> B at 00:00:00 -> end at 00:05.
        val straddleBatch = splitUsageAcrossMidnight(
            events = listOf(ev("com.app.a", start)),
            windowStartMs = start,
            windowEndMs = ms(dubai, 2026, 12, 13, 0, 2),
            zoneId = dubai,
            ownPackage = own,
        )
        assertEquals(2, straddleBatch.windows.size)
        assertEquals(2, straddleBatch.windows[0].totalMinutes)
        assertEquals("2026-12-12", straddleBatch.windows[0].childLocalDate)
        assertEquals(2, straddleBatch.windows[1].totalMinutes)
        assertEquals("2026-12-13", straddleBatch.windows[1].childLocalDate)

        // Event at exact 00:00:00.000 belongs 100% to Dec 13, never Dec 12.
        val exactMidnightBatch = splitUsageAcrossMidnight(
            events = listOf(ev("com.app.a", start), ev("com.app.b", midnight)),
            windowStartMs = start,
            windowEndMs = end,
            zoneId = dubai,
            ownPackage = own,
        )
        assertEquals(2, exactMidnightBatch.windows.size)
        assertEquals(listOf("com.app.a"), exactMidnightBatch.windows[0].appUsage.map { it.packageId })
        assertEquals(2, exactMidnightBatch.windows[0].totalMinutes)
        assertEquals(listOf("com.app.b"), exactMidnightBatch.windows[1].appUsage.map { it.packageId })
        assertEquals(5, exactMidnightBatch.windows[1].totalMinutes)
    }

    @Test
    fun `DST spring-forward 23h and fall-back 25h days split at exact local midnight`() {
        // 2026-03-08 US spring-forward (23h day): 23:50 Mar 8 -> 00:10 Mar 9
        val springStart = ms(newYork, 2026, 3, 8, 23, 50)
        val springEnd = ms(newYork, 2026, 3, 9, 0, 10)
        val springEvents = (0 until 5).map { i -> ev("com.app.dst", springStart + i * 4 * 60_000L) }
        val springBatch = splitUsageAcrossMidnight(springEvents, springStart, springEnd, newYork, own)
        assertEquals(listOf("2026-03-08", "2026-03-09"), springBatch.windows.map { it.childLocalDate })
        assertEquals(listOf(10, 10), springBatch.windows.map { it.totalMinutes })

        // 2026-11-01 US fall-back (25h day): 23:50 Nov 1 -> 00:10 Nov 2
        val fallStart = ms(newYork, 2026, 11, 1, 23, 50)
        val fallEnd = ms(newYork, 2026, 11, 2, 0, 10)
        val fallEvents = (0 until 5).map { i -> ev("com.app.dst", fallStart + i * 4 * 60_000L) }
        val fallBatch = splitUsageAcrossMidnight(fallEvents, fallStart, fallEnd, newYork, own)
        assertEquals(listOf("2026-11-01", "2026-11-02"), fallBatch.windows.map { it.childLocalDate })
        assertEquals(listOf(10, 10), fallBatch.windows.map { it.totalMinutes })
    }

    @Test
    fun `sub-minute remainder resets at child local midnight both within a batch and across uploads`() {
        // 50s at 23:59:00..23:59:50 + 20s at 00:01:00..00:01:20 must produce 0 minutes on both days.
        val t1 = ms(dubai, 2026, 12, 12, 23, 59, 0)
        val t1End = ms(dubai, 2026, 12, 12, 23, 59, 50)
        val t2 = ms(dubai, 2026, 12, 13, 0, 1, 0)
        val t2End = ms(dubai, 2026, 12, 13, 0, 1, 20)
        val batch = splitUsageAcrossMidnight(
            events = listOf(ev("com.app.x", t1), ev(own, t1End), ev("com.app.x", t2), ev(own, t2End)),
            windowStartMs = t1,
            windowEndMs = t2End,
            zoneId = dubai,
            ownPackage = own,
        )
        // Mutant: carrying yesterday's 50s across midnight turns 20s at 00:01 into 1 minute on Dec 13.
        assertTrue(batch.windows.isEmpty())
        assertEquals(20_000L, batch.finalRemainderMap["com.app.x"])
        assertEquals("2026-12-13", batch.finalRemainderDay)

        // Separate upload starting on Dec 13 with carried 50s from Dec 12 discards yesterday's remainder.
        val nextDayUpload = splitUsageAcrossMidnight(
            events = listOf(ev("com.app.x", t2), ev(own, t2End)),
            windowStartMs = ms(dubai, 2026, 12, 13, 0, 0, 0),
            windowEndMs = t2End,
            zoneId = dubai,
            ownPackage = own,
            carriedMs = mapOf("com.app.x" to 50_000L, TOTAL_USAGE_REMAINDER_KEY to 50_000L),
            carriedRemainderDay = "2026-12-12",
        )
        assertTrue(nextDayUpload.windows.isEmpty())
        assertEquals(20_000L, nextDayUpload.finalRemainderMap["com.app.x"])
        assertEquals("2026-12-13", nextDayUpload.finalRemainderDay)
    }

    @Test
    fun `coordinator replays exact sealed batch after dropped response even when now advances and new usage arrives`() = runBlocking {
        val t0 = ms(dubai, 2026, 12, 12, 10, 0)
        val t1 = ms(dubai, 2026, 12, 12, 10, 12)
        val t2 = ms(dubai, 2026, 12, 12, 10, 20)

        val roomEvents = mutableListOf(
            ev("com.app.vid", t0),
            ev("com.app.vid", t0 + 4 * 60_000L),
            ev("com.app.vid", t0 + 8 * 60_000L),
        )
        var watermark: Long = t0
        var remainders: Map<String, Long> = emptyMap()
        var remainderDay: String? = null
        var pendingJson: String? = null
        val postedBatches = mutableListOf<List<String>>()
        var failFirstPost = true

        val coordinator = UsageTelemetryBatchCoordinator(
            zoneIdProvider = { dubai },
            ownPackage = own,
            readEvents = { fromMs, endMs -> roomEvents.filter { it.timestamp in fromMs until endMs } },
            readPendingBatchJson = { pendingJson },
            writePendingBatchJson = { pendingJson = it },
            postBatch = { batch, _ ->
                // Assert batch was persisted BEFORE the HTTP send.
                if (batch.windows.isNotEmpty()) {
                    assertNotNull("sealed batch must be persisted before POST", pendingJson)
                }
                postedBatches.add(batch.windows.map { "${it.windowId}:${it.totalMinutes}" })
                if (failFirstPost) {
                    failFirstPost = false
                    throw IOException("response dropped after server commit")
                }
            },
            onBatchCommitted = { batch ->
                watermark = batch.batchEndMs
                roomEvents.removeAll { it.timestamp < batch.batchEndMs }
                remainders = batch.finalRemainderMap
                remainderDay = batch.finalRemainderDay
            },
        )

        // Attempt 1 at 10:12: seals [10:00, 10:12) = 12m, persists, then response drops.
        var threw = false
        try {
            coordinator.flush(
                windowStartMs = watermark,
                nowMs = t1,
                carriedMs = remainders,
                carriedRemainderDay = remainderDay,
            )
        } catch (_: IOException) {
            threw = true
        }
        assertTrue(threw)
        assertEquals(t0, watermark)
        assertNotNull(pendingJson)

        // New usage arrives between 10:12 and 10:20 (8 minutes).
        roomEvents.add(ev("com.app.vid", t1))
        roomEvents.add(ev("com.app.vid", t1 + 4 * 60_000L))

        // Attempt 2 at 10:20 ("new now"): MUST replay exact sealed [10:00, 10:12) FIRST,
        // advance watermark to 10:12, and then send only [10:12, 10:20) = 8m.
        // Mutant: recomputing windows at 10:20 changes windowId to android:t0-t2 (20m) and double-counts 12m.
        coordinator.flush(
            windowStartMs = watermark,
            nowMs = t2,
            carriedMs = remainders,
            carriedRemainderDay = remainderDay,
        )

        assertNull(pendingJson)
        assertEquals(t2, watermark)
        assertEquals(
            listOf(
                listOf("android:$t0-$t1:12"), // Attempt 1 (dropped)
                listOf("android:$t0-$t1:12"), // Attempt 2 replay (exact sealed ID + minutes)
                listOf("android:$t1-$t2:8"),  // Attempt 2 follow-up (only new usage)
            ),
            postedBatches,
        )
    }

    @Test
    fun `offline backlog larger than 14 windows drains first 14 and keeps later windows pending until acknowledged`() = runBlocking {
        // 16 active days offline (Dec 1..Dec 16, 4 min on each day).
        val start = ms(dubai, 2026, 12, 1, 10, 0)
        val end = ms(dubai, 2026, 12, 16, 12, 0)
        val roomEvents = mutableListOf<UsageEventEntity>()
        for (d in 1..16) {
            val dayStart = ms(dubai, 2026, 12, d, 10, 0)
            roomEvents.add(ev("com.app.study", dayStart))
            roomEvents.add(ev(own, dayStart + 4 * 60_000L))
        }

        var watermark = start
        var pendingJson: String? = null
        var remainders: Map<String, Long> = emptyMap()
        var remainderDay: String? = null
        val sentSizes = mutableListOf<Int>()
        val sentDates = mutableListOf<List<String>>()
        var failSecondBatch = true

        val coordinator = UsageTelemetryBatchCoordinator(
            zoneIdProvider = { dubai },
            ownPackage = own,
            readEvents = { fromMs, endMs -> roomEvents.filter { it.timestamp in fromMs until endMs } },
            readPendingBatchJson = { pendingJson },
            writePendingBatchJson = { pendingJson = it },
            postBatch = { batch, _ ->
                sentSizes.add(batch.windows.size)
                sentDates.add(batch.windows.map { it.childLocalDate })
                if (sentSizes.size == 2 && failSecondBatch) {
                    failSecondBatch = false
                    throw IOException("network drop on batch 2")
                }
            },
            onBatchCommitted = { batch ->
                watermark = batch.batchEndMs
                roomEvents.removeAll { it.timestamp < batch.batchEndMs }
                remainders = batch.finalRemainderMap
                remainderDay = batch.finalRemainderDay
            },
        )

        // First flush sends Batch 1 (14 windows: Dec 1..Dec 14 -> 2xx!), then Batch 2 (2 windows: Dec 15..16 -> fails!).
        try {
            coordinator.flush(watermark, end, remainders, remainderDay)
        } catch (_: IOException) {
            // expected on Batch 2
        }
        assertEquals(listOf(14, 2), sentSizes)
        assertEquals("2026-12-01", sentDates[0].first())
        assertEquals("2026-12-14", sentDates[0].last())
        assertEquals(listOf("2026-12-15", "2026-12-16"), sentDates[1])
        // Watermark advanced ONLY to end of Dec 14; Dec 15..16 stay pending in pendingJson.
        assertEquals(ms(dubai, 2026, 12, 15, 0, 0), watermark)
        assertNotNull(pendingJson)

        // Next flush replays Batch 2 (Dec 15..16) and completes cleanly without resending Dec 1..14.
        coordinator.flush(watermark, end, remainders, remainderDay)
        assertEquals(listOf(14, 2, 2), sentSizes)
        assertEquals(listOf("2026-12-15", "2026-12-16"), sentDates[2])
        assertEquals(end, watermark)
        assertNull(pendingJson)
    }

    @Test
    fun `sealed batch codec round-trips exact fields and excludes synthetic home bucket from appUsage`() {
        val start = ms(dubai, 2026, 12, 12, 11, 0)
        val end = ms(dubai, 2026, 12, 12, 11, 4)
        val batch = splitUsageAcrossMidnight(
            events = listOf(
                ev(EssentialPackages.SCREEN_ON_HOME_BUCKET, start),
                ev("com.app.one", start + 2 * 60_000L),
            ),
            windowStartMs = start,
            windowEndMs = end,
            zoneId = dubai,
            ownPackage = own,
        )
        assertEquals(4, batch.windows.single().totalMinutes)
        assertEquals(listOf("com.app.one"), batch.windows.single().appUsage.map { it.packageId })

        val encoded = SealedUsageBatchCodec.encode(batch)
        val decoded = SealedUsageBatchCodec.decode(encoded)
        assertEquals(batch, decoded)
    }

    @Test
    fun `expired sealed batch older than 30 days is pruned without blocking newer eligible usage (Codex #1837)`() = runBlocking {
        // Day 0 sealed batch (32 days ago) fails on network drop; phone reconnects 32 days later with fresh usage.
        val oldStart = ms(dubai, 2026, 11, 10, 10, 0)
        val oldEnd = ms(dubai, 2026, 11, 10, 10, 10)
        val freshStart = ms(dubai, 2026, 12, 12, 14, 0)
        val freshEnd = ms(dubai, 2026, 12, 12, 14, 8)

        val expiredBatch = splitUsageAcrossMidnight(
            events = listOf(ev("com.app.old", oldStart), ev("com.app.old", oldStart + 4 * 60_000L), ev("com.app.old", oldStart + 8 * 60_000L)),
            windowStartMs = oldStart,
            windowEndMs = oldEnd,
            zoneId = dubai,
            ownPackage = own,
        )
        assertEquals(1, expiredBatch.windows.size)

        val roomEvents = mutableListOf(
            ev("com.app.old", oldStart),
            ev("com.app.fresh", freshStart),
            ev("com.app.fresh", freshStart + 4 * 60_000L),
        )
        var watermark = oldStart
        var pendingJson: String? = SealedUsageBatchCodec.encode(expiredBatch)
        var remainders: Map<String, Long> = emptyMap()
        var remainderDay: String? = null
        val postedWindowIds = mutableListOf<List<String>>()

        val coordinator = UsageTelemetryBatchCoordinator(
            zoneIdProvider = { dubai },
            ownPackage = own,
            readEvents = { fromMs, endMs -> roomEvents.filter { it.timestamp in fromMs until endMs } },
            readPendingBatchJson = { pendingJson },
            writePendingBatchJson = { pendingJson = it },
            postBatch = { batch, _ ->
                postedWindowIds.add(batch.windows.map { it.windowId })
            },
            onBatchCommitted = { batch ->
                watermark = batch.batchEndMs
                roomEvents.removeAll { it.timestamp < batch.batchEndMs }
                remainders = batch.finalRemainderMap
                remainderDay = batch.finalRemainderDay
            },
        )

        // Mutant: retrying the expired batch forever sends oldStart..oldEnd and never reaches freshStart..freshEnd.
        coordinator.flush(watermark, freshEnd, remainders, remainderDay)

        assertNull(pendingJson)
        assertEquals(freshEnd, watermark)
        assertEquals(1, postedWindowIds.size)
        assertEquals(1, postedWindowIds.single().size)
        assertFalse(
            "expired 32-day-old window must not be posted",
            postedWindowIds.single().single().contains(oldStart.toString()),
        )
        assertTrue(
            "newer eligible window must advance and upload",
            postedWindowIds.single().single().endsWith("-$freshEnd"),
        )
    }

    @Test
    fun `OsraScreenTime diagnostic includes childDay with zero PII`() {
        val line = ScreenTimeDiagnosticFormatter.format(
            limitMinutes = 60,
            usedMinutes = 25,
            bonusMinutes = 10,
            dayType = "school",
            childLocalDate = LocalDate.of(2026, 12, 13),
        )
        assertEquals("limit=60 used=25 bonus=10 dayType=school childDay=2026-12-13", line)
        assertFalse(line.contains("com."))
    }

    @Test
    fun `UsageReporter and PairingActivity wire sealed batches and childDay diagnostic`() {
        val reporter = sourceFile("app/src/main/java/com/familyshield/agent/telemetry/UsageReporter.kt")
        val settings = sourceFile("app/src/main/java/com/familyshield/agent/data/AgentSettings.kt")
        assertTrue(reporter.contains("UsageTelemetryBatchCoordinator("))
        assertTrue(reporter.contains("usageWindows ="))
        assertTrue(reporter.contains("childLocalDate ="))
        // Ordinary flush hook retains exact sealed-batch replay & post-2xx clear.
        assertTrue(reporter.contains("readPendingBatchJson = { settings.pendingUsageBatchJson() }"))
        assertTrue(reporter.contains("writePendingBatchJson = { settings.setPendingUsageBatchJson(it) }"))
        // Consent reset clears pending batch inside the atomic DataStore edit strictly before acknowledging epoch.
        // Mutant: omitting `prefs.remove(KEY_PENDING_USAGE_BATCH)` from `AgentSettings.resetUsageStateForConsent`
        // or moving `settings.resetUsageStateForConsent()` after `KEY_CONSENT_EPOCH` fails this assertion.
        val resetBlock = reporter.substringAfter("CommsConsentPolicy.resetTo(").substringBefore("if (consent.isPaused())")
        val resetCallIdx = resetBlock.indexOf("settings.resetUsageStateForConsent()")
        val epochIdx = resetBlock.indexOf("stateDao.set(AgentStateEntity(KEY_CONSENT_EPOCH, epoch))")
        assertTrue(
            "consent reset must call resetUsageStateForConsent before acknowledging epoch",
            resetCallIdx >= 0 && epochIdx > resetCallIdx,
        )
        val atomicReset = settings.substringAfter("suspend fun resetUsageStateForConsent()")
            .substringBefore("suspend fun commitUsageBatchTransition(")
        assertTrue(
            "atomic consent reset must remove KEY_PENDING_USAGE_BATCH inside store.edit",
            atomicReset.contains("store.edit") && atomicReset.contains("prefs.remove(KEY_PENDING_USAGE_BATCH)"),
        )

        val pairing = sourceFile("app/src/main/java/com/familyshield/agent/setup/PairingActivity.kt")
        assertTrue(pairing.contains("ScreenTimeDiagnosticFormatter.format("))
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
