package com.familyshield.agent.comms

import java.io.File
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * #1435: SMS sent and received bodies (full flavor only, ADR-0021) must feed [SocialScanQueue]
 * through the same scan, consent, parent-switch, and dedupe path as chat messages.
 *
 * `CommsLogger` requires Android's ContentResolver and Room and lives strictly in `src/full/`
 * (ADR-0021), so these wiring tests pin the full-flavor integration alongside the pure-JVM tests
 * in `CommsSmsScanPolicyTest` and `ScanDedupeTrackerTest`.
 */
class CommsSmsScanWiringTest {

    private val logger = sourceFile("app/src/full/java/com/familyshield/agent/comms/CommsLogger.kt")
    private val scanQueue = sourceFile("app/src/main/java/com/familyshield/agent/social/SocialScanQueue.kt")
    private val queuePolicy = sourceFile("app/src/main/java/com/familyshield/agent/social/ScanQueuePolicy.kt")

    @Test
    fun `ScanQueuePolicy defines SOURCE_SMS`() {
        // Mutant: removing SOURCE_SMS breaks the explicit source="sms" wire contract.
        assertTrue(
            "ScanQueuePolicy must declare SOURCE_SMS = \"sms\"",
            queuePolicy.contains("const val SOURCE_SMS = \"sms\""),
        )
    }

    @Test
    fun `CommsLogger stays in full flavor only and enqueues harvested SMS into SocialScanQueue`() {
        // Mutant: dropping scanQueue.enqueue or CommsSmsScanPolicy.decide from harvestSms leaves SMS unscanned.
        assertFalse("CommsLogger must not exist in src/main (ADR-0021)", fileExists("app/src/main/java/com/familyshield/agent/comms/CommsLogger.kt"))
        assertFalse("CommsLogger must not exist in src/play (ADR-0021)", fileExists("app/src/play/java/com/familyshield/agent/comms/CommsLogger.kt"))

        assertTrue("CommsLogger must inject SocialScanQueue", logger.contains("private val scanQueue: SocialScanQueue"))
        val harvest = harvestSmsBody()
        assertTrue("harvestSms must consult CommsSmsScanPolicy.decide", harvest.contains("CommsSmsScanPolicy.decide("))
        assertTrue("harvestSms must gate SMS scans on BuildConfig.CAPTURE_CALL_SMS", harvest.contains("BuildConfig.CAPTURE_CALL_SMS"))
        assertTrue("harvestSms must gate SMS scans on consent.isPaused()", harvest.contains("consent.isPaused()"))
        assertTrue("harvestSms must gate SMS scans on rules.socialMonitoringEnabled(CommsSmsScanPolicy.APP_KEY)", harvest.contains("rules.socialMonitoringEnabled(CommsSmsScanPolicy.APP_KEY)"))
        assertTrue("harvestSms must commit via CommsSmsHarvestCommitter", harvest.contains("CommsSmsHarvestCommitter.commit("))
        assertTrue("harvestSms must admit Insights atomically via insertSmsOnce", harvest.contains("db.commsEventDao().insertSmsOnce("))
        assertTrue("harvestSms must admit scans durably via scanQueue.enqueueDurable", harvest.contains("scanQueue.enqueueDurable("))
        val moment = harvest.indexOf("val readAt = scanQueue.readMoment(CommsSmsScanPolicy.APP_KEY)")
        assertTrue("ADR-0094: an SMS carries the moment the harvest began", moment in 0 until harvest.indexOf("scanQueue.enqueueDurable(") && harvest.contains("readAtMs = readAt,"))
        assertTrue("harvestSms must load durable pending-outbound watch set", harvest.contains("db.commsEventDao().pendingOutboundWatch()"))
        assertTrue("harvestSms must reconcile pending-outbound watch via CommsSmsHarvestCommitter", harvest.contains("CommsSmsHarvestCommitter.reconcileOutboundWatch("))
        assertTrue("harvestSms must pass maxPrunableTs to pruneOccurrenceMarkers", harvest.contains("maxPrunableTs = maxPrunableTs"))
        assertTrue(
            "commsConsentReset must clear watch, reset floors, and advance epoch atomically (osra-security#117)",
            logger.contains("db.commsEventDao().resetCommsConsentAtomically("),
        )
        assertTrue(
            "harvestSms must preserve null watch cursor instead of treating provider failure as empty",
            harvest.contains("val watchCursor: Cursor? = context.contentResolver.query("),
        )
        assertTrue(
            "SocialScanQueue must admit SMS scans with their occurrence in one transaction (SevenDaysWaitingTest runs it)",
            scanQueue.contains("dao.insertAndMakeRoom(entity, onceId, markerTimestampMs,"),
        )
        assertTrue("SocialScanQueue must define IMMEDIATE_DROP_REASONS", scanQueue.contains("val IMMEDIATE_DROP_REASONS"))
        assertTrue("harvestSms must pass candidate.occurrenceId for dedupe", harvest.contains("occurrenceId = candidate.occurrenceId"))
        assertTrue("harvestSms must pass candidate.source", harvest.contains("source = candidate.source"))
        assertTrue("harvestSms must feed admitted scans into context", harvest.contains("scanQueue.recordContextLine("))
        assertTrue("harvestSms must preserve candidate direction", harvest.contains("direction = candidate.direction"))
        assertTrue("harvestSms must pass candidate senderIsService boolean only (#1575)", harvest.contains("senderIsService = candidate.senderIsService"))
        assertTrue("SMS scans must preserve the provider sender identity and existing mute keys", harvest.contains("contactUncertain = false"))
        assertFalse("harvestSms must not use fire-and-forget scanQueue.enqueue", harvest.contains("scanQueue.enqueue("))

        // #1505 (R-1457-1): both the main DATE > watermark cursor and the _ID IN (...) watch cursor
        // must project Telephony.Sms.THREAD_ID and forward threadId into occurrenceId/decide.
        val threadIdCount = "Telephony.Sms.THREAD_ID".toRegex().findAll(harvest).count()
        assertTrue(
            "harvestSms must project Telephony.Sms.THREAD_ID in both main and outbound-watch cursors (found $threadIdCount)",
            threadIdCount >= 2,
        )
        assertTrue("harvestSms must pass threadId into CommsSmsScanPolicy.decide", harvest.contains("threadId = threadId"))
        assertTrue(
            "harvestSms must pass threadId into CommsSmsScanPolicy.occurrenceId",
            harvest.contains("CommsSmsScanPolicy.occurrenceId(rowId, ts, address, rawBody, threadId)"),
        )
    }

    @Test
    fun `SocialScanQueue avoids double unknown_contact alert for SMS rows already alerted by CommsLogger`() {
        // Mutant: removing the SMS guard would fire two unknown_contact alerts (CommsLogger + SocialScanQueue).
        assertTrue(
            "SocialScanQueue must skip duplicate unknown_contact alerting for app == sms",
            scanQueue.contains("row.app != CommsSmsScanPolicy.APP_KEY"),
        )
    }

    private fun harvestSmsBody(): String {
        val start = logger.indexOf("private suspend fun harvestSms()")
        assertTrue("harvestSms() must exist", start > 0)
        val end = logger.indexOf("private suspend fun persist(", start)
        assertTrue("persist() marks the end of harvestSms()", end > start)
        return logger.substring(start, end)
    }

    private fun fileExists(relative: String): Boolean {
        var dir: File? = File(System.getProperty("user.dir")).absoluteFile
        while (dir != null) {
            if (File(dir, relative).isFile) return true
            dir = dir.parentFile
        }
        return false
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
