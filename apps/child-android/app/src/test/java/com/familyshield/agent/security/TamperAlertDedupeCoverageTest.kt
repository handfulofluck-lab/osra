package com.familyshield.agent.security

import java.io.File
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * #1305 Item 30 / B3 (Ahmed 7298977662 Option 2b): every tamper alert path must carry a deterministic
 * dedupe key so retries and lost responses never duplicate pages, while keeping the existing #227 /
 * osra-security#6 5-minute cross-screen guard aggregate intact and logging masked IDs with `count`
 * and `screens` in [TamperAlertWorker].
 *
 * Mutants:
 * - Drop the `TYPE_VPN_REVOKED` branch from [TamperAlertWorker.dedupeKeyFor] → [vpn revocation carries a deterministic dedupe key per event instant] fails.
 * - Drop `TYPE_VPN_REVOKED` from [TamperAlertWorker.workNameInstant] / [TamperAlertWorker.uniqueWorkName] → [vpn revocation work name carries its event instant] fails.
 * - Drop `eventAtMs` from `FilterVpnService` enqueue calls → [FilterVpnService passes eventAtMs on every VPN revocation enqueue] fails.
 * - Drop `dedupeKey` from `LocationService.overlayCheckOnce` or `postTamperOnce` → the LocationService wiring tests fail.
 * - Drop `dedupeKey` from `PackageReplacedReceiver` → [PackageReplacedReceiver keys self-replace alerts on lastUpdateMs] fails.
 * - Log raw `dedupeKey=$dedupeKey` in `TamperAlertWorker` or omit masked-ID formatter → [TamperAlertWorker logs masked dedupe keys with count and screens] fails.
 */
class TamperAlertDedupeCoverageTest {

    private fun sourceFile(relative: String): String {
        var dir: File? = File(System.getProperty("user.dir") ?: ".").absoluteFile
        while (dir != null) {
            val candidate = File(dir, relative)
            if (candidate.isFile) return candidate.readText()
            dir = dir.parentFile
        }
        throw AssertionError("could not find $relative from ${System.getProperty("user.dir")}")
    }

    @Test
    fun `vpn revocation carries a deterministic dedupe key per event instant`() {
        val first = TamperAlertWorker.dedupeKeyFor(
            type = TamperAlertWorker.TYPE_VPN_REVOKED,
            deviceId = "dev-1",
            guardWindow = null,
            app = "",
            layout = "",
            eventAtMs = 5_000L,
            adminRemovedAtMs = 0L,
        )
        val retry = TamperAlertWorker.dedupeKeyFor(
            type = TamperAlertWorker.TYPE_VPN_REVOKED,
            deviceId = "dev-1",
            guardWindow = null,
            app = "",
            layout = "",
            eventAtMs = 5_000L,
            adminRemovedAtMs = 0L,
        )
        val later = TamperAlertWorker.dedupeKeyFor(
            type = TamperAlertWorker.TYPE_VPN_REVOKED,
            deviceId = "dev-1",
            guardWindow = null,
            app = "",
            layout = "",
            eventAtMs = 65_000L,
            adminRemovedAtMs = 0L,
        )

        assertNotNull("VPN revocation must produce a non-null dedupe key", first)
        assertTrue("key names the device", first!!.contains("dev-1"))
        assertTrue("key names the alert type", first.contains(TamperAlertWorker.TYPE_VPN_REVOKED))
        assertTrue("key names the revocation instant", first.contains("5000"))
        assertEquals("a retry of the same revocation shares the exact key", first, retry)
        assertNotEquals("a later revocation after reconnect produces a new key", first, later)
    }

    @Test
    fun `vpn revocation work name carries its event instant`() {
        assertEquals(
            "VPN revocation must name its work item from eventAtMs",
            5_000L,
            TamperAlertWorker.workNameInstant(TamperAlertWorker.TYPE_VPN_REVOKED, 5_000L, 0L),
        )
        val first = TamperAlertWorker.uniqueWorkName(TamperAlertWorker.TYPE_VPN_REVOKED, 5_000L)
        val second = TamperAlertWorker.uniqueWorkName(TamperAlertWorker.TYPE_VPN_REVOKED, 65_000L)
        assertTrue("work name contains event instant", first.contains("5000"))
        assertNotEquals("a second VPN revocation must not cancel the first offline retry", first, second)
    }

    @Test
    fun `FilterVpnService passes eventAtMs on every VPN revocation enqueue`() {
        val vpnSource = sourceFile("app/src/main/java/com/familyshield/agent/vpn/FilterVpnService.kt")
        val enqueueLines = vpnSource.lines().filter { it.contains("TamperAlertWorker.TYPE_VPN_REVOKED") }
        assertTrue("expected at least two VPN revocation enqueue sites", enqueueLines.size >= 2)
        for (line in enqueueLines) {
            assertTrue("every TYPE_VPN_REVOKED enqueue must pass eventAtMs: $line", line.contains("eventAtMs"))
        }
    }

    @Test
    fun `LocationService overlayCheckOnce attaches an overlay_revoked dedupe key`() {
        val locSource = sourceFile("app/src/main/java/com/familyshield/agent/services/ForegroundCommandHost.kt")
        val overlayBody = locSource
            .substringAfter("private suspend fun overlayCheckOnce(", missingDelimiterValue = "")
            .substringBefore("private suspend fun postTamperOnce(", missingDelimiterValue = "")
        assertTrue("overlayCheckOnce must compute overlayRevokedKey", overlayBody.contains("TamperAlertDedupe.overlayRevokedKey("))
        assertTrue("overlayCheckOnce must pass dedupeKey to AlertDto", overlayBody.contains("dedupeKey ="))
        assertTrue("overlayCheckOnce must persist/reuse pending overlay timestamp", overlayBody.contains("TamperState.overlayRevokedAtMs"))
    }

    @Test
    fun `LocationService privateDnsCheckOnce attaches a private_dns_bypass dedupe key`() {
        val locSource = sourceFile("app/src/main/java/com/familyshield/agent/services/ForegroundCommandHost.kt")
        val dnsBody = locSource
            .substringAfter("private suspend fun privateDnsCheckOnce(", missingDelimiterValue = "")
            .substringBefore("private suspend fun overlayCheckOnce(", missingDelimiterValue = "")
        val postBody = locSource
            .substringAfter("private suspend fun postTamperOnce(", missingDelimiterValue = "")
            .substringBefore("private fun deviceAdminCheckOnce(", missingDelimiterValue = "")
        assertTrue("privateDnsCheckOnce must wire privateDnsBypassKey", dnsBody.contains("TamperAlertDedupe.privateDnsBypassKey(") || postBody.contains("dedupeKey ="))
        assertTrue("postTamperOnce must forward dedupeKey into AlertDto", postBody.contains("dedupeKey = dedupeKey"))
        assertTrue("privateDnsCheckOnce must track pending bypass timestamp", dnsBody.contains("TamperState.privateDnsBypassAtMs"))
    }

    @Test
    fun `PackageReplacedReceiver keys self-replace alerts on lastUpdateMs`() {
        val pkgSource = sourceFile("app/src/main/java/com/familyshield/agent/receivers/PackageReplacedReceiver.kt")
        assertTrue("PackageReplacedReceiver must compute packageReplacedKey", pkgSource.contains("TamperAlertDedupe.packageReplacedKey("))
        assertTrue("PackageReplacedReceiver must pass dedupeKey into AlertDto", pkgSource.contains("dedupeKey ="))
    }

    @Test
    fun `TamperAlertWorker logs masked dedupe keys with count and screens`() {
        val workerSource = sourceFile("app/src/main/java/com/familyshield/agent/security/TamperAlertWorker.kt")
        assertFalse(
            "TamperAlertWorker must not log unmasked dedupeKey directly",
            workerSource.contains("dedupeKey=\$dedupeKey"),
        )
        assertTrue(
            "TamperAlertWorker must format sent logs with masked IDs and count/screens",
            workerSource.contains("TamperAlertDedupe.formatWorkerSentLog("),
        )
        assertTrue(
            "direct guard path must also log masked IDs and screens",
            workerSource.contains("TamperAlertDedupe.formatDirectGuardSentFields("),
        )
    }

    @Test
    fun `pure dedupe builders key overlay, private DNS, VPN, and package replace deterministically`() {
        val dev = "dev-abcdef123456"
        assertEquals("$dev|content_filter_disconnected|1000", TamperAlertDedupe.vpnRevokedKey(dev, 1_000L))
        assertEquals("$dev|overlay_revoked|2000", TamperAlertDedupe.overlayRevokedKey(dev, 2_000L))
        assertEquals("$dev|private_dns_bypass|3000", TamperAlertDedupe.privateDnsBypassKey(dev, 3_000L))
        assertEquals("$dev|replaced|4000", TamperAlertDedupe.packageReplacedKey(dev, 4_000L))
        assertEquals("unknown|overlay_revoked|2000", TamperAlertDedupe.overlayRevokedKey(null, 2_000L))
        assertNotEquals(
            TamperAlertDedupe.packageReplacedKey(dev, 4_000L),
            TamperAlertDedupe.packageReplacedKey(dev, 9_000L),
        )
    }

    @Test
    fun `resolvePendingEventAtMs reuses pending timestamp on lost-response retry and advances after success or recovery`() {
        // First failure: no alert recorded yet -> pending timestamp 1000 is reused at retry time 61000.
        assertEquals(1_000L, TamperAlertDedupe.resolvePendingEventAtMs(pendingAtMs = 1_000L, lastRecordedAlertMs = null, nowMs = 61_000L))
        // Still pending after an earlier recorded alert at 500 -> pending timestamp 1000 is reused.
        assertEquals(1_000L, TamperAlertDedupe.resolvePendingEventAtMs(pendingAtMs = 1_000L, lastRecordedAlertMs = 500L, nowMs = 61_000L))
        // Once the POST succeeded at 61000 -> next throttle window at 3_700_000 stamps a fresh timestamp.
        assertEquals(3_700_000L, TamperAlertDedupe.resolvePendingEventAtMs(pendingAtMs = 1_000L, lastRecordedAlertMs = 61_000L, nowMs = 3_700_000L))
        // After recovery cleared pendingAtMs to 0 -> fresh incident stamps nowMs.
        assertEquals(90_000L, TamperAlertDedupe.resolvePendingEventAtMs(pendingAtMs = 0L, lastRecordedAlertMs = 61_000L, nowMs = 90_000L))
    }

    @Test
    fun `log formatters mask device IDs and include count and screens for aggregated guard alerts`() {
        val rawDeviceId = "550e8400-e29b-41d4-a716-446655440000"
        assertEquals("****0000", TamperAlertDedupe.maskDeviceId(rawDeviceId))
        assertEquals("****", TamperAlertDedupe.maskDeviceId("dev1"))
        assertEquals("unknown", TamperAlertDedupe.maskDeviceId(null))

        val window = GuardAttemptWindow.State(
            windowStartMs = 1_796_060_805_877L,
            count = 2,
            screens = listOf("app_info", "accessibility"),
        )
        val key = TamperAlertDedupe.guardAggregateKey(rawDeviceId, window.windowStartMs)

        val workerLog = TamperAlertDedupe.formatWorkerSentLog(
            type = TamperAlertWorker.TYPE_GUARD_TRIGGERED,
            dedupeKey = key,
            deviceId = rawDeviceId,
            guardWindow = window,
        )
        assertFalse("raw device UUID must never appear in worker log", workerLog.contains(rawDeviceId))
        assertTrue("masked suffix appears in worker log", workerLog.contains("****0000|protection_screen_opened|1796060805877"))
        assertTrue("count appears in worker log", workerLog.contains("count=2"))
        assertTrue("screens appear in worker log", workerLog.contains("screens=[app_info, accessibility]"))

        val directLog = TamperAlertDedupe.formatDirectGuardSentLog(
            dedupeKey = key,
            deviceId = rawDeviceId,
            window = window,
            detail = "Screen: accessibility in com.android.settings",
        )
        assertFalse("raw device UUID must never appear in direct guard log", directLog.contains(rawDeviceId))
        assertTrue("masked key appears in direct guard log", directLog.contains("****0000|protection_screen_opened|1796060805877"))
        assertTrue("screens appear in direct guard log", directLog.contains("screens=[app_info, accessibility]"))

        // Setup-incomplete prefix format is also masked cleanly.
        val setupMasked = TamperAlertDedupe.maskDedupeKey("setup_incomplete:$rawDeviceId", rawDeviceId)
        assertEquals("setup_incomplete:****0000", setupMasked)
        assertFalse(setupMasked.contains(rawDeviceId))
    }
}
