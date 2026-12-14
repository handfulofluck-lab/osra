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
    fun `zero-event upload with UsageStats backfill sends 0 totalMinutes and no orphan backfill window while logging backfillMin`() {
        val start = ms(11, 0, 0)
        val end = ms(11, 5, 0)
        val emptySplit = splitUsageAcrossMidnight(
            events = emptyList(),
            windowStartMs = start,
            windowEndMs = end,
            zoneId = dubai,
            ownPackage = own,
        )
        val batch = appendTodayBackfill(
            batch = emptySplit,
            windowStartMs = start,
            nowMs = end,
            todayLocalDate = today.toString(),
            backfillPerApp = mapOf("com.missed.app" to 3),
            backfillAddedMinutes = 3,
        )
        assertEquals(0, batch.eventTotalMinutes)
        assertEquals(3, batch.backfillMinutes)
        assertEquals(0, batch.legacyTotalMinutes)
        assertTrue("No orphan backfill-only window should inflate server total before first event", batch.windows.isEmpty())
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
