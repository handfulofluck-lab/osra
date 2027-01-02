package com.familyshield.agent.recovery

import androidx.work.Data
import com.familyshield.agent.security.TamperAlertWorker
import java.io.File
import java.io.IOException
import java.net.SocketTimeoutException
import java.net.UnknownHostException
import javax.net.ssl.SSLException
import javax.net.ssl.SSLHandshakeException
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test

/**
 * #1658 Part B tests:
 * - Item 3: direct POST first (sharing DISPATCH_MUTEX + dedupeKey + WorkManager fallback) for all
 *   5 previously WorkManager-only tamper alert types (`VPN_REVOKED`, `ACCESSIBILITY_OFF`,
 *   `BLOCK_BYPASS`, `PIN_LOCKOUT`, `SETUP_INCOMPLETE`).
 * - Item 4: 30-min foreground worker stall watchdog (`WorkerStallWatchdogPolicy`, `WorkerHeartbeat`,
 *   privacy-safe `worker_stall_detected` log formatting, and in-process recovery wiring).
 * - Item 5: honest 15-min periodic interval for `CommandPollWorker` (matching WorkManager's clamp).
 * - Part B follow-ups from #1659 review: `PendingPingWorker.schedule` inside `WorkScheduler.scheduleAll`,
 *   one-time `WorkConstraintMigration` in `FamilyShieldApp.onCreate`, and Ahmed's TLS retry cap on
 *   `TamperAlertWorker.shouldRetry`.
 *
 * Mutants:
 * - Revert any of the 8 tamper call sites back to `TamperAlertWorker.enqueue(` -> direct-send wiring row fails.
 * - Return `GIVE_UP` (`Result.failure()`) on TLS past `MAX_TLS_ATTEMPTS_PER_ALERT` instead of
 *   `SLOW_BACKOFF_REENQUEUE` -> TLS slow-backoff row fails for all 5 types + accessibility-off/restored.
 * - Remove `STALL_THRESHOLD_MS` or `RECOVERY_COOLDOWN_MS` check in `WorkerStallWatchdogPolicy` -> watchdog policy rows fail.
 * - Drop allowlist filtering in `formatStallLogLine` -> privacy-safe log row fails.
 * - Drop `PendingPingWorker.schedule(context)` from `WorkScheduler.scheduleAll` or `WorkConstraintMigration.runOnceIfNeeded`
 *   from `FamilyShieldApp.onCreate` -> migration wiring row fails.
 */
class WorkerStallPartB1658Test {

    @Before
    fun resetHeartbeat() {
        WorkerHeartbeat.resetForTest()
    }

    @Test
    fun `TLS exceptions slow to 15-minute re-enqueue past cap and never drop any tamper alert`() {
        assertTrue(TamperAlertWorker.isTlsException(SSLHandshakeException("cert mismatch")))
        assertTrue(TamperAlertWorker.isTlsException(SSLException("tls alert")))
        assertTrue(TamperAlertWorker.isTlsException(IOException("wrapped", SSLHandshakeException("bad chain"))))
        assertFalse(TamperAlertWorker.isTlsException(UnknownHostException("offline")))
        assertFalse(TamperAlertWorker.isTlsException(SocketTimeoutException("timeout")))
        assertEquals(15L * 60L, TamperAlertWorker.TLS_SLOW_RETRY_DELAY_SECONDS)

        // Offline network error still retries linearly forever (Part A invariant).
        assertEquals(
            TamperAlertWorker.RetryAction.RETRY_LINEAR,
            TamperAlertWorker.retryActionFor(
                TamperAlertWorker.TYPE_ADMIN_REMOVED,
                runAttemptCount = 50,
                networkError = true,
                tlsError = false,
            ),
        )

        // All 5 direct-send tamper types + accessibility_restored + admin_removed + guard_triggered:
        // TLS errors use linear retry below the cap, then slow to 15-minute re-enqueue — NEVER GIVE_UP.
        val allTypes = listOf(
            TamperAlertWorker.TYPE_ACCESSIBILITY_OFF,
            TamperAlertWorker.TYPE_ACCESSIBILITY_RESTORED,
            TamperAlertWorker.TYPE_VPN_REVOKED,
            TamperAlertWorker.TYPE_BLOCK_BYPASS,
            TamperAlertWorker.TYPE_PIN_LOCKOUT,
            TamperAlertWorker.TYPE_SETUP_INCOMPLETE,
            TamperAlertWorker.TYPE_ADMIN_REMOVED,
            TamperAlertWorker.TYPE_GUARD_TRIGGERED,
        )
        for (type in allTypes) {
            assertEquals(
                "$type below TLS cap uses linear retry",
                TamperAlertWorker.RetryAction.RETRY_LINEAR,
                TamperAlertWorker.retryActionFor(
                    type = type,
                    runAttemptCount = TamperAlertWorker.MAX_TLS_ATTEMPTS_PER_ALERT - 1,
                    networkError = false,
                    tlsError = true,
                    tlsSlowMode = false,
                ),
            )
            assertEquals(
                "$type at TLS cap slows to 15-min re-enqueue instead of dropping",
                TamperAlertWorker.RetryAction.SLOW_BACKOFF_REENQUEUE,
                TamperAlertWorker.retryActionFor(
                    type = type,
                    runAttemptCount = TamperAlertWorker.MAX_TLS_ATTEMPTS_PER_ALERT,
                    networkError = false,
                    tlsError = true,
                    tlsSlowMode = false,
                ),
            )
            assertEquals(
                "$type already in TLS slow mode stays on 15-min re-enqueue at attempt 0",
                TamperAlertWorker.RetryAction.SLOW_BACKOFF_REENQUEUE,
                TamperAlertWorker.retryActionFor(
                    type = type,
                    runAttemptCount = 0,
                    networkError = false,
                    tlsError = true,
                    tlsSlowMode = true,
                ),
            )
            assertTrue(
                "$type past TLS cap must keep retrying (never Result.failure)",
                TamperAlertWorker.shouldRetry(
                    type = type,
                    runAttemptCount = 50,
                    networkError = false,
                    tlsError = true,
                    tlsSlowMode = true,
                ),
            )
        }

        // Ordinary non-network, non-TLS errors still cap at MAX_ATTEMPTS_PER_ALERT while accessibility never gives up.
        assertEquals(
            TamperAlertWorker.RetryAction.GIVE_UP,
            TamperAlertWorker.retryActionFor(
                TamperAlertWorker.TYPE_VPN_REVOKED,
                runAttemptCount = TamperAlertWorker.MAX_ATTEMPTS_PER_ALERT,
                networkError = false,
                tlsError = false,
            ),
        )
        assertEquals(
            TamperAlertWorker.RetryAction.RETRY_LINEAR,
            TamperAlertWorker.retryActionFor(
                TamperAlertWorker.TYPE_ACCESSIBILITY_OFF,
                runAttemptCount = TamperAlertWorker.MAX_ATTEMPTS_PER_ALERT,
                networkError = false,
                tlsError = false,
            ),
        )

        // Verify production worker catch block wires SLOW_BACKOFF_REENQUEUE to 15-min delayed re-enqueue.
        val workerSrc = readSource("app/src/main/java/com/familyshield/agent/security/TamperAlertWorker.kt")
        assertTrue(workerSrc.contains("RetryAction.SLOW_BACKOFF_REENQUEUE ->"))
        assertTrue(workerSrc.contains("reenqueueWithSlowTlsBackoff(type)"))
        assertTrue(workerSrc.contains("setInitialDelay(TLS_SLOW_RETRY_DELAY_SECONDS, TimeUnit.SECONDS)"))
        assertTrue(workerSrc.contains("ExistingWorkPolicy.APPEND_OR_REPLACE"))
        assertTrue(workerSrc.contains("setInputData(copyOfInput(inputData))"))
        assertTrue(TamperAlertWorker.copyOfInput(Data.EMPTY).getBoolean("tls_slow_mode", false))
    }

    @Test
    fun `WorkerHeartbeat tracks monotonic latest worker completion`() {
        assertNull(WorkerHeartbeat.lastCompletedElapsedMs())
        WorkerHeartbeat.recordWorkerCompleted(10_000L)
        assertEquals(10_000L, WorkerHeartbeat.lastCompletedElapsedMs())
        WorkerHeartbeat.recordWorkerCompleted(5_000L)
        assertEquals("older timestamp does not move heartbeat backwards", 10_000L, WorkerHeartbeat.lastCompletedElapsedMs())
        WorkerHeartbeat.recordWorkerCompleted(25_000L)
        assertEquals(25_000L, WorkerHeartbeat.lastCompletedElapsedMs())
    }

    @Test
    fun `stall watchdog triggers only when paired, active, online, silent 30 min, and past cooldown`() {
        val start = 100_000L
        val thirtyMin = WorkerStallWatchdogPolicy.STALL_THRESHOLD_MS

        // Before 30 min since service start -> no alarm on startup.
        assertFalse(
            WorkerStallWatchdogPolicy.shouldRecover(
                paired = true,
                consentPaused = false,
                online = true,
                lastWorkerCompletedElapsedMs = null,
                serviceStartedElapsedMs = start,
                lastRecoveryElapsedMs = null,
                nowElapsedMs = start + thirtyMin - 1L,
            ),
        )
        // At exactly 30 min with zero worker completions -> trigger.
        assertTrue(
            WorkerStallWatchdogPolicy.shouldRecover(
                paired = true,
                consentPaused = false,
                online = true,
                lastWorkerCompletedElapsedMs = null,
                serviceStartedElapsedMs = start,
                lastRecoveryElapsedMs = null,
                nowElapsedMs = start + thirtyMin,
            ),
        )
        // Unpaired, paused, or offline -> never trigger.
        assertFalse(WorkerStallWatchdogPolicy.shouldRecover(false, false, true, null, start, null, start + thirtyMin))
        assertFalse(WorkerStallWatchdogPolicy.shouldRecover(true, true, true, null, start, null, start + thirtyMin))
        assertFalse(WorkerStallWatchdogPolicy.shouldRecover(true, false, false, null, start, null, start + thirtyMin))

        // Worker completion resets the 30-min window.
        val workerDone = start + 10 * 60_000L
        assertFalse(
            WorkerStallWatchdogPolicy.shouldRecover(
                paired = true,
                consentPaused = false,
                online = true,
                lastWorkerCompletedElapsedMs = workerDone,
                serviceStartedElapsedMs = start,
                lastRecoveryElapsedMs = null,
                nowElapsedMs = workerDone + thirtyMin - 1L,
            ),
        )
        assertTrue(
            WorkerStallWatchdogPolicy.shouldRecover(
                paired = true,
                consentPaused = false,
                online = true,
                lastWorkerCompletedElapsedMs = workerDone,
                serviceStartedElapsedMs = start,
                lastRecoveryElapsedMs = null,
                nowElapsedMs = workerDone + thirtyMin,
            ),
        )

        // Cooldown prevents 60 s recovery spam during a persistent stall.
        val firstRecovery = workerDone + thirtyMin
        assertFalse(
            WorkerStallWatchdogPolicy.shouldRecover(
                paired = true,
                consentPaused = false,
                online = true,
                lastWorkerCompletedElapsedMs = workerDone,
                serviceStartedElapsedMs = start,
                lastRecoveryElapsedMs = firstRecovery,
                nowElapsedMs = firstRecovery + WorkerStallWatchdogPolicy.RECOVERY_COOLDOWN_MS - 1L,
            ),
        )
        assertTrue(
            WorkerStallWatchdogPolicy.shouldRecover(
                paired = true,
                consentPaused = false,
                online = true,
                lastWorkerCompletedElapsedMs = workerDone,
                serviceStartedElapsedMs = start,
                lastRecoveryElapsedMs = firstRecovery,
                nowElapsedMs = firstRecovery + WorkerStallWatchdogPolicy.RECOVERY_COOLDOWN_MS,
            ),
        )
    }

    @Test
    fun `watchdog online check works with underlying transport or recent HTTP without trusting VALIDATED`() {
        val now = 2_000_000L
        assertTrue(WorkerStallWatchdogPolicy.isOnline(null, hasUnderlyingInternetTransport = true, nowElapsedMs = now))
        assertTrue(
            WorkerStallWatchdogPolicy.isOnline(
                lastSuccessfulHttpElapsedMs = now - 60_000L,
                hasUnderlyingInternetTransport = false,
                nowElapsedMs = now,
            ),
        )
        assertFalse(
            WorkerStallWatchdogPolicy.isOnline(
                lastSuccessfulHttpElapsedMs = now - WorkerStallWatchdogPolicy.STALL_THRESHOLD_MS - 1L,
                hasUnderlyingInternetTransport = false,
                nowElapsedMs = now,
            ),
        )
        assertFalse(WorkerStallWatchdogPolicy.isOnline(null, hasUnderlyingInternetTransport = false, nowElapsedMs = now))
    }

    @Test
    fun `worker_stall_detected log line keeps only allowlisted transports and capabilities`() {
        val line = WorkerStallWatchdogPolicy.formatStallLogLine(
            stallMinutes = 37L,
            transports = listOf("wifi", "vpn", "HomeWiFi-5G", "192.168.1.42"),
            capabilities = listOf("internet", "not_metered", "dev-abc-123", "child-name"),
        )
        assertEquals(
            "worker_stall_detected stallMin=37 transports=[vpn,wifi] capabilities=[internet,not_metered]",
            line,
        )
        assertFalse(line.contains("HomeWiFi"))
        assertFalse(line.contains("192.168"))
        assertFalse(line.contains("dev-abc"))
        assertFalse(line.contains("child-name"))
    }

    @Test
    fun `WorkConstraintMigration runs once only when paired and not unlinking`() {
        assertTrue(WorkConstraintMigration.shouldRun(paired = true, unlinkPending = false, alreadyMigrated = false))
        assertFalse(WorkConstraintMigration.shouldRun(paired = false, unlinkPending = false, alreadyMigrated = false))
        assertFalse(WorkConstraintMigration.shouldRun(paired = true, unlinkPending = true, alreadyMigrated = false))
        assertFalse(WorkConstraintMigration.shouldRun(paired = true, unlinkPending = false, alreadyMigrated = true))
    }

    @Test
    fun `all 5 previously WorkManager-only tamper alert types route through enqueueAndPostImmediately`() {
        val directCallSites = listOf(
            "app/src/main/java/com/familyshield/agent/vpn/FilterVpnService.kt" to "TYPE_VPN_REVOKED",
            "app/src/main/java/com/familyshield/agent/services/AccessibilityMonitorService.kt" to "TYPE_ACCESSIBILITY_OFF",
            "app/src/main/java/com/familyshield/agent/services/AccessibilityMonitorService.kt" to "TYPE_BLOCK_BYPASS",
            "app/src/main/java/com/familyshield/agent/services/AccessibilityMonitorService.kt" to "TYPE_SETUP_INCOMPLETE",
            "app/src/main/java/com/familyshield/agent/recovery/ServiceRecovery.kt" to "TYPE_ACCESSIBILITY_OFF",
            "app/src/main/java/com/familyshield/agent/services/CallEnforcer.kt" to "TYPE_BLOCK_BYPASS",
            "app/src/main/java/com/familyshield/agent/security/TamperGuardActivity.kt" to "TYPE_PIN_LOCKOUT",
        )
        val delayedAccessibilityGraceAllowed = setOf(
            "app/src/main/java/com/familyshield/agent/services/AccessibilityMonitorService.kt",
            "app/src/main/java/com/familyshield/agent/recovery/ServiceRecovery.kt",
        )
        for ((path, typeConst) in directCallSites) {
            val src = readSource(path)
            assertTrue("$path must call enqueueAndPostImmediately for $typeConst", src.contains("TamperAlertWorker.enqueueAndPostImmediately("))
            assertTrue("$path must still reference $typeConst", src.contains(typeConst))
            if (path in delayedAccessibilityGraceAllowed) {
                // #1706: ENABLED_BUT_NOT_BOUND waits a 90s grace period via delayed WorkManager enqueue;
                // once delaySeconds == 0 (or on explicit DISABLED) it must route through enqueueAndPostImmediately.
                assertTrue(
                    "$path may only call bare TamperAlertWorker.enqueue( inside the delaySeconds > 0L grace branch",
                    src.contains("if (delaySeconds > 0L)") && src.contains("initialDelaySeconds = delaySeconds"),
                )
            } else {
                assertFalse(
                    "$path must not leave bare WorkManager-only TamperAlertWorker.enqueue( behind",
                    src.contains("TamperAlertWorker.enqueue("),
                )
            }
        }

        val workerSrc = readSource("app/src/main/java/com/familyshield/agent/security/TamperAlertWorker.kt")
        val helper = workerSrc.substringAfter("fun enqueueAndPostImmediately(")
        val enqueueAt = helper.indexOf("enqueue(")
        val launchAt = helper.indexOf("directAlertScope.launch")
        assertTrue("enqueueAndPostImmediately enqueues durable fallback before direct POST", enqueueAt in 0 until launchAt)
        assertTrue("enqueueAndPostImmediately shares DISPATCH_MUTEX", helper.contains("DISPATCH_MUTEX.withLock"))
        assertTrue("enqueueAndPostImmediately shares TamperAlertDispatcher", helper.contains("TamperAlertDispatcher("))
        assertTrue("enqueueAndPostImmediately checks setup completion", helper.contains("SetupCompletionStore.isCompletedForDevice("))
        assertTrue("enqueueAndPostImmediately stamps accessibilityOffReportedAt on direct send", helper.contains("TamperState.setAccessibilityOffReportedAt("))
        assertTrue("doWork classifies TLS errors separately", workerSrc.contains("val tlsError = isTlsException(e)"))
    }

    @Test
    fun `LocationService runs the 30-min watchdog and all child workers record WorkerHeartbeat`() {
        val locationSrc = readSource("app/src/main/java/com/familyshield/agent/services/LocationService.kt")
        val a11ySrc = readSource("app/src/main/java/com/familyshield/agent/services/AccessibilityMonitorService.kt")
        val hostSrc = readSource("app/src/main/java/com/familyshield/agent/services/ForegroundCommandHost.kt")
        assertTrue("LocationService registers with ForegroundCommandHost", locationSrc.contains("foregroundHost.registerLocationHost("))
        assertTrue("AccessibilityMonitorService registers with ForegroundCommandHost", a11ySrc.contains("foregroundHost.registerAccessibilityHost()"))
        assertTrue("ForegroundCommandHost invokes checkWorkerStallWatchdog", hostSrc.contains("checkWorkerStallWatchdog = ::checkWorkerStallWatchdog"))
        assertTrue("ForegroundCommandHost wires pollCommandsOnce into engine", hostSrc.contains("pollOnce = ::pollCommandsOnce"))
        val watchdogBody = hostSrc.substringAfter("private suspend fun checkWorkerStallWatchdog(")
        assertTrue("watchdog logs via formatStallLogLine", watchdogBody.contains("WorkerStallWatchdogPolicy.formatStallLogLine("))
        assertTrue("watchdog polls commands in-process", watchdogBody.contains("engine.runSinglePollStep(host)"))
        assertTrue("watchdog flushes social scan queue in-process", watchdogBody.contains("socialScanQueue().flush()"))
        assertTrue("watchdog drains pending tamper alerts in-process", watchdogBody.contains("drainPendingTamperAlertsInProcess()"))

        val workerPaths = listOf(
            "app/src/main/java/com/familyshield/agent/data/RulesSyncWorker.kt",
            "app/src/main/java/com/familyshield/agent/commands/CommandPollWorker.kt",
            "app/src/main/java/com/familyshield/agent/telemetry/TelemetryWorker.kt",
            "app/src/main/java/com/familyshield/agent/services/PendingPingWorker.kt",
            "app/src/main/java/com/familyshield/agent/social/ScanFlushWorker.kt",
            "app/src/main/java/com/familyshield/agent/services/LocationFallbackWorker.kt",
            "app/src/main/java/com/familyshield/agent/security/TamperAlertWorker.kt",
            "app/src/main/java/com/familyshield/agent/security/ProtectionRemovedWorker.kt",
            "app/src/full/java/com/familyshield/agent/update/FullUpdateWorker.kt",
        )
        for (path in workerPaths) {
            val src = readSource(path)
            assertTrue("$path must record WorkerHeartbeat completion", src.contains("WorkerHeartbeat.recordWorkerCompleted()"))
        }
    }

    @Test
    fun `WorkScheduler registers PendingPingWorker, uses honest 15-min CommandPollWorker interval, and FamilyShieldApp migrates once`() {
        val scheduler = readSource("app/src/main/java/com/familyshield/agent/data/WorkScheduler.kt")
        val scheduleAll = scheduler.substringAfter("fun scheduleAll(").substringBefore("fun syncNow(")
        assertTrue("scheduleAll registers PendingPingWorker so fresh pairing schedules it", scheduleAll.contains("PendingPingWorker.schedule(context)"))
        assertTrue(
            "CommandPollWorker periodic interval honestly uses 15 min (WorkManager floor)",
            scheduleAll.contains("PeriodicWorkRequestBuilder<CommandPollWorker>(15, TimeUnit.MINUTES)"),
        )
        assertFalse(
            "no misleading 60-second periodic CommandPollWorker request left",
            scheduleAll.contains("PeriodicWorkRequestBuilder<CommandPollWorker>(60, TimeUnit.SECONDS)"),
        )

        val appSrc = readSource("app/src/main/java/com/familyshield/agent/FamilyShieldApp.kt")
        assertTrue(
            "FamilyShieldApp.onCreate runs one-time WorkConstraintMigration for paired devices",
            appSrc.contains("WorkConstraintMigration.runOnceIfNeeded("),
        )
    }

    private fun readSource(relative: String): String {
        var dir: File? = File(System.getProperty("user.dir")).absoluteFile
        while (dir != null) {
            val candidate = File(dir, relative)
            if (candidate.isFile) return candidate.readText()
            dir = dir.parentFile
        }
        throw AssertionError("could not find $relative from ${System.getProperty("user.dir")}")
    }
}
