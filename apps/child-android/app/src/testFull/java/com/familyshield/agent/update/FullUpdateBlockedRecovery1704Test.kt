package com.familyshield.agent.update

import android.content.pm.PackageInstaller
import com.familyshield.agent.network.dto.AlertDto
import java.io.File
import java.nio.file.Files
import java.security.MessageDigest
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * #1704 + osra-security#145 + osra-security#146: unit tests for immutable target-and-digest Child
 * Full APK retention, fail-closed atomic publish, single-snapshot locked metadata, scoped cleanup,
 * stale-tap / stale-callback negative cases, enrollment-bound blocked-alert delivery & redelivery,
 * and source wiring invariants.
 *
 * Fail-first mutants:
 * - M1: Drop `retainVerifiedArchive(...)` from `FullUpdater.stage()` ->
 *   `FullUpdater retains verified APK before session commit and wires SYSTEM_FAILURE recovery` fails.
 * - M2: Drop `FullUpdateNotice.show` or `UpdateBlockedNotifier.reportBlocked` from `Outcome.SYSTEM_FAILURE` ->
 *   `FullUpdater retains verified APK before session commit and wires SYSTEM_FAILURE recovery` fails.
 * - M3: Drop `cleanupRetainedUpToVersion` from `Outcome.INSTALLED` ->
 *   `successful install cleans up scoped retained APK without sending blocked alert` fails.
 * - M4: Fall back to `copyTo(dest, overwrite = true)` when atomic rename fails ->
 *   `atomic archive publish fails closed when rename fails and preserves existing files` fails.
 * - M5: Read `retainedUpdate()` outside `retainedLock` or split fields without atomic tuple ->
 *   `retained metadata serializes as one atomic tuple and FullUpdateState reads under retainedLock` fails.
 * - M6: Drop enrollment-key verification in `UpdateBlockedNotifier.deliverForEnrollment` or drop
 *   enrollment scoping from `claimBlockedAlert` / `blockedWorkName` ->
 *   `enrollment epoch change discards queued blocked alert with zero transport calls and allows same-build redelivery` fails.
 * - M7 (#1752 note a): Fail closed on an unreferenced corrupt destination OR delete an active
 *   published destination -> `unreferenced corrupt destination is safely replaced while active corrupt destination fails closed` fails.
 * - M8 (#1752 note b): Retry past `MAX_BLOCKED_RETRY_ATTEMPTS` (8) or retry on non-transient outcome ->
 *   `blocked alert worker retries up to 8 transient attempts then stops cleanly` fails.
 * - M9 (#1752 note c): Drop `requireDeviceId` or pre-send ownership re-check in `deliverForEnrollment` ->
 *   `deliverForEnrollment rejects blank deviceId and mid-flight enrollment flip before calling transport` fails.
 * - M10 (#1755): Skip age floor or `tmp-*` pattern check in `shouldPruneOrphanedTempFile` ->
 *   `pruneOrphanedTempFiles deletes stale tmp leftovers while sparing recent in-flight copies and active archives` fails.
 * - M11 (#1755 / Fable #1753 note): Skip corrupt-dest unlink or leave `tmp-*` behind when atomic rename fails ->
 *   `unreferenced corrupt destination followed by failed atomic rename deletes corrupt file and leaves no half-written file` fails.
 */
class FullUpdateBlockedRecovery1704Test {

    private val hashA = "a".repeat(64)
    private val hashB = "b".repeat(64)

    @Test
    fun `immutable archive filenames isolate distinct builds and digests and refuse regression`() {
        val name1788 = RetainedUpdatePolicy.archiveFileName(1788L, hashA.uppercase())
        val name1790 = RetainedUpdatePolicy.archiveFileName(1790L, hashB)
        assertEquals("osra-update-1788-$hashA.apk", name1788)
        assertEquals("osra-update-1790-$hashB.apk", name1790)
        assertNotEquals(name1788, name1790)
        assertEquals(1788L, RetainedUpdatePolicy.parseArchiveVersion(name1788))
        assertEquals(1790L, RetainedUpdatePolicy.parseArchiveVersion(name1790))
        assertNull(RetainedUpdatePolicy.parseArchiveVersion("pending.apk"))

        val meta1788 = RetainedUpdateMetadata(1788L, hashA, 100L)
        val meta1790 = RetainedUpdateMetadata(1790L, hashB, 200L)
        assertTrue(RetainedUpdatePolicy.shouldPublishRetained(null, meta1788))
        assertTrue(RetainedUpdatePolicy.shouldPublishRetained(meta1788, meta1790))
        // Never regress a newer retained identity back to an older build.
        assertFalse(RetainedUpdatePolicy.shouldPublishRetained(meta1790, meta1788))
        assertEquals(1790L, RetainedUpdatePolicy.effectiveNoticeTargetVersion(1788L, meta1790))
    }

    @Test
    fun `stale notification tap preserves newer retained archive and refreshes notice`() {
        val meta1790 = RetainedUpdateMetadata(versionCode = 1790L, sha256 = hashB, size = 20_000L)
        val resolution = RetainedUpdatePolicy.resolveForTap(
            current = meta1790,
            expectedTargetVersion = 1788L,
            installedVersion = 1688L,
        )
        assertEquals(RetainedUpdatePolicy.TapAction.REFRESH_NOTICE_FOR_NEWER, resolution.action)
        assertEquals(meta1790, resolution.archiveToVerify)
        assertFalse("stale tap must never clear a newer valid slot", resolution.clearObsoleteSlot)

        // Matching target tap proceeds directly to verify & install.
        val exact = RetainedUpdatePolicy.resolveForTap(
            current = meta1790,
            expectedTargetVersion = 1790L,
            installedVersion = 1688L,
        )
        assertEquals(RetainedUpdatePolicy.TapAction.VERIFY_AND_INSTALL, exact.action)
        assertEquals(meta1790, exact.archiveToVerify)
        assertFalse(exact.clearObsoleteSlot)

        // Already-installed build clears obsolete slot.
        val obsolete = RetainedUpdatePolicy.resolveForTap(
            current = meta1790,
            expectedTargetVersion = 1790L,
            installedVersion = 1790L,
        )
        assertEquals(RetainedUpdatePolicy.TapAction.REQUEST_FRESH_CHECK, obsolete.action)
        assertNull(obsolete.archiveToVerify)
        assertTrue(obsolete.clearObsoleteSlot)

        // Verification failure on an older archive must never clear a newer metadata slot.
        val meta1788 = RetainedUpdateMetadata(1788L, hashA, 12_000L)
        assertFalse(RetainedUpdatePolicy.shouldClearMetadataOnVerifyFailure(current = meta1790, failed = meta1788))
        assertTrue(RetainedUpdatePolicy.shouldClearMetadataOnVerifyFailure(current = meta1790, failed = meta1790))
    }

    @Test
    fun `cleanup arriving during a newer retain deletes only older files and preserves newer archive`() {
        val tempDir = Files.createTempDirectory("osra-1704-retain-test").toFile()
        try {
            val meta1790 = RetainedUpdateMetadata(versionCode = 1790L, sha256 = hashB, size = 20_000L)
            val old1788File = File(tempDir, RetainedUpdatePolicy.archiveFileName(1788L, hashA)).apply { writeText("old-1788") }
            val legacyFile = File(tempDir, "pending.apk").apply { writeText("legacy") }
            val newer1790File = File(tempDir, RetainedUpdatePolicy.archiveFileName(1790L, hashB)).apply { writeText("new-1790") }

            // Metadata cleanup for 1788 must NOT clear 1790.
            assertFalse(RetainedUpdatePolicy.shouldClearMetadataOnCleanup(current = meta1790, upToVersion = 1788L))
            assertTrue(RetainedUpdatePolicy.shouldClearMetadataOnCleanup(current = meta1790, upToVersion = 1790L))

            // Directory cleanup scoped to 1788 deletes 1788 + legacy pending.apk and keeps 1790 untouched.
            val deleted = FullUpdater.pruneRetainedArchivesUpTo(tempDir, upToVersion = 1788L, activeIdentity = meta1790)
            assertEquals(2, deleted)
            assertFalse("older 1788 archive removed", old1788File.exists())
            assertFalse("legacy mutable pending.apk removed", legacyFile.exists())
            assertTrue("newer 1790 immutable archive preserved", newer1790File.exists())
            assertEquals("new-1790", newer1790File.readText())

            // Once 1790 itself is installed, cleanup removes 1790 cleanly.
            val deletedAfterInstall = FullUpdater.pruneRetainedArchivesUpTo(tempDir, upToVersion = 1790L, activeIdentity = null)
            assertEquals(1, deletedAfterInstall)
            assertFalse("1790 archive removed after 1790 installed", newer1790File.exists())
        } finally {
            tempDir.deleteRecursively()
        }
    }

    @Test
    fun `retained APK policy gates on newer version, exact size, and 64-hex sha256`() {
        val meta = RetainedUpdateMetadata(versionCode = 1788L, sha256 = hashA, size = 12_345L)
        assertTrue(RetainedUpdatePolicy.canInstallRetained(meta, 1688L, 1788L, true, 12_345L))
        assertTrue(RetainedUpdatePolicy.canInstallRetained(meta, 1688L, 0L, true, 12_345L))
        assertFalse(RetainedUpdatePolicy.canInstallRetained(meta, 1788L, 1788L, true, 12_345L))
        assertTrue(RetainedUpdatePolicy.shouldDeleteRetained(meta, installedVersion = 1788L))
        assertFalse(RetainedUpdatePolicy.shouldDeleteRetained(meta, installedVersion = 1688L))
        assertFalse(RetainedUpdatePolicy.canInstallRetained(meta, 1688L, 1789L, true, 12_345L))
        assertFalse(RetainedUpdatePolicy.canInstallRetained(meta, 1688L, 1788L, false, 12_345L))
        assertFalse(RetainedUpdatePolicy.canInstallRetained(meta, 1688L, 1788L, true, 12_344L))
        assertFalse(RetainedUpdatePolicy.canInstallRetained(meta.copy(sha256 = "not-a-sha256"), 1688L, 1788L, true, 12_345L))
        assertFalse(RetainedUpdatePolicy.canInstallRetained(null, 1688L, 1788L, true, 12_345L))
    }

    @Test
    fun `blocked alert enforces one-alert-per-version dedupe and distinct metadata type`() {
        assertTrue(FullUpdateResultPolicy.shouldAlertBlocked(targetVersion = 1788L, lastAlertedVersion = 0L))
        assertFalse(FullUpdateResultPolicy.shouldAlertBlocked(targetVersion = 1788L, lastAlertedVersion = 1788L))
        assertTrue(FullUpdateResultPolicy.shouldAlertBlocked(targetVersion = 1789L, lastAlertedVersion = 1788L))
        assertFalse(FullUpdateResultPolicy.shouldAlertBlocked(targetVersion = 0L, lastAlertedVersion = 0L))

        val alert = FullUpdateResultPolicy.buildBlockedAlert(
            childId = "child-1",
            deviceId = "dev-1",
            targetVersion = 1788L,
        )
        assertEquals(FullUpdateResultPolicy.CATEGORY_UPDATE_DECLINED, alert.category)
        assertEquals("warning", alert.severity)
        assertEquals(FullUpdateResultPolicy.TYPE_UPDATE_BLOCKED, alert.metadata["type"])
        assertEquals("1788", alert.metadata["targetBuild"])
        assertEquals(FullUpdateResultPolicy.REASON_SYSTEM_BLOCKED, alert.metadata["reason"])
        assertEquals("dev-1|update_blocked|1788", alert.dedupeKey)
        assertTrue(alert.title.contains("OSRA"))
        assertNull(FullUpdateResultPolicy.blockedDedupeKey(null, 1788L))
        assertNull(FullUpdateResultPolicy.blockedDedupeKey("dev-1", 0L))
        assertFalse(alert.title.contains("STATUS_FAILURE"))
        assertFalse(alert.body.contains("STATUS_FAILURE"))
        assertFalse(alert.body.contains("PKMS"))
    }

    @Test
    fun `pre-prompt MIUI failure stays SYSTEM_FAILURE while post-prompt decline stays DECLINED`() {
        val prePrompt = FullUpdateResultPolicy.classify(PackageInstaller.STATUS_FAILURE_ABORTED, confirmationShown = false)
        assertEquals(FullUpdateResultPolicy.Outcome.SYSTEM_FAILURE, prePrompt.outcome)
        val postPrompt = FullUpdateResultPolicy.classify(PackageInstaller.STATUS_FAILURE_ABORTED, confirmationShown = true)
        assertEquals(FullUpdateResultPolicy.Outcome.DECLINED, postPrompt.outcome)
        assertEquals(FullUpdateResultPolicy.REASON_ABORTED, postPrompt.reason)
    }

    @Test
    fun `FullUpdater retains verified APK before session commit and wires SYSTEM_FAILURE recovery`() {
        val updater = sourceFile("app/src/full/java/com/familyshield/agent/update/FullUpdater.kt")
        val stageFn = updater.substringAfter("fun stage(", missingDelimiterValue = "")
            .substringBefore("fun hasOutstandingSession(", missingDelimiterValue = "")
        val verifyIdx = stageFn.indexOf("policy.verifyArchive(manifest, proof)")
        val retainIdx = stageFn.indexOf("retainVerifiedArchive(context, archive, manifest)")
        val writeIdx = stageFn.indexOf("writeSession(archive, manifest)")
        assertTrue(verifyIdx in 0 until retainIdx && retainIdx < writeIdx)
        assertFalse("no single mutable pending.apk pathname in FullUpdater", updater.contains("RETAINED_APK_NAME = \"pending.apk\""))

        val sysFail = updater.substringAfter("FullUpdateResultPolicy.Outcome.SYSTEM_FAILURE -> {", missingDelimiterValue = "")
            .substringBefore("\n                }", missingDelimiterValue = "")
        assertTrue(sysFail.contains("effectiveNoticeTargetVersion("))
        assertTrue(sysFail.contains("FullUpdateInstallActivity.createIntent("))
        assertTrue(sysFail.contains("R.string.full_update_blocked_title") && sysFail.contains("R.string.full_update_blocked_body"))
        assertTrue(sysFail.contains("UpdateBlockedNotifier.reportBlocked("))
    }

    @Test
    fun `successful install cleans up scoped retained APK without sending blocked alert`() {
        val updater = sourceFile("app/src/full/java/com/familyshield/agent/update/FullUpdater.kt")
        val installed = updater.substringAfter("FullUpdateResultPolicy.Outcome.INSTALLED -> {", missingDelimiterValue = "")
            .substringBefore("FullUpdateResultPolicy.Outcome.DECLINED -> {", missingDelimiterValue = "")
        assertTrue("INSTALLED checks whether a newer build is pending before cancelling notice", installed.contains("activeRetained.versionCode > targetVersion"))
        assertTrue("INSTALLED runs version-scoped cleanup", installed.contains("cleanupRetainedUpToVersion(context, targetVersion)"))
        assertFalse("INSTALLED never triggers UpdateBlockedNotifier", installed.contains("UpdateBlockedNotifier"))
    }

    @Test
    fun `FullUpdateInstallActivity re-verifies retained APK and opens ACTION_VIEW via FileProvider`() {
        val activity = sourceFile("app/src/full/java/com/familyshield/agent/update/FullUpdateInstallActivity.kt")
        val verifyIdx = activity.indexOf("FullUpdater.verifyRetainedApkForInstall(")
        val uriIdx = activity.indexOf("FileProvider.getUriForFile(")
        val viewIdx = activity.indexOf("Intent.ACTION_VIEW")
        assertTrue(verifyIdx in 0 until uriIdx && uriIdx < viewIdx)
        assertTrue(activity.contains("Intent.FLAG_GRANT_READ_URI_PERMISSION"))
        assertTrue(activity.contains("application/vnd.android.package-archive"))
    }

    @Test
    fun `atomic archive publish fails closed when rename fails and preserves existing files`() {
        val dir = Files.createTempDirectory("osra-atomic-publish-1704").toFile()
        val srcDir = Files.createTempDirectory("osra-src-1704").toFile()
        try {
            val payload = "verified-apk-bytes-1789".toByteArray()
            val sha = MessageDigest.getInstance("SHA-256").digest(payload).joinToString("") { "%02x".format(it) }
            val src = File(srcDir, "downloaded.apk").apply { writeBytes(payload) }
            val candidate = RetainedUpdateMetadata(versionCode = 1789L, sha256 = sha, size = payload.size.toLong())

            val existingOlder = File(dir, RetainedUpdatePolicy.archiveFileName(1788L, hashA)).apply {
                writeText("older-published-apk")
            }

            // Failed atomic rename must fail closed (false), remove temp file, and never overwrite destination in place.
            val failedPublish = FullUpdater.publishVerifiedArchiveAtomically(
                dir = dir,
                verifiedArchive = src,
                candidate = candidate,
                rename = { _, _ -> false },
            )
            assertFalse("rename failure must fail closed", failedPublish)
            assertFalse(
                "destination must not be created via copyTo overwrite fallback",
                File(dir, RetainedUpdatePolicy.archiveFileName(1789L, sha)).exists(),
            )
            assertTrue("older published archive must remain untouched", existingOlder.isFile)
            assertEquals("older-published-apk", existingOlder.readText())
            assertTrue("no temp files left behind", dir.listFiles().orEmpty().none { it.name.startsWith("tmp-") })

            // Real atomic rename succeeds, and a second call reuses the exact immutable file untouched.
            assertTrue(FullUpdater.publishVerifiedArchiveAtomically(dir = dir, verifiedArchive = src, candidate = candidate))
            val dest = File(dir, RetainedUpdatePolicy.archiveFileName(1789L, sha))
            assertTrue(dest.isFile)
            assertEquals(payload.size.toLong(), dest.length())
            assertTrue(
                "exact existing immutable archive reuses without rename",
                FullUpdater.publishVerifiedArchiveAtomically(
                    dir = dir,
                    verifiedArchive = src,
                    candidate = candidate,
                    rename = { _, _ -> throw AssertionError("must not rewrite existing matching immutable archive") },
                ),
            )

            // Guard against reintroducing in-place overwrite fallback in production source.
            val updater = sourceFile("app/src/full/java/com/familyshield/agent/update/FullUpdater.kt")
            assertFalse("no copyTo overwrite fallback in FullUpdater", updater.contains("copyTo(dest, overwrite = true)"))
        } finally {
            dir.deleteRecursively()
            srcDir.deleteRecursively()
        }
    }

    @Test
    fun `retained metadata serializes as one atomic tuple and FullUpdateState reads under retainedLock`() {
        val m = RetainedUpdateMetadata(versionCode = 1789L, sha256 = hashB.uppercase(), size = 4_194_304L)
        val encoded = RetainedUpdatePolicy.encodeMetadata(m)
        assertEquals("1789|$hashB|4194304", encoded)
        assertEquals(RetainedUpdateMetadata(1789L, hashB, 4_194_304L), RetainedUpdatePolicy.decodeMetadata(encoded))

        assertNull(RetainedUpdatePolicy.decodeMetadata(null))
        assertNull(RetainedUpdatePolicy.decodeMetadata(""))
        assertNull(RetainedUpdatePolicy.decodeMetadata("1789|not-a-hash|4194304"))
        assertNull(RetainedUpdatePolicy.decodeMetadata("1789|$hashB|0"))
        assertNull(RetainedUpdatePolicy.decodeMetadata("1789|$hashB"))

        val workerSrc = sourceFile("app/src/full/java/com/familyshield/agent/update/FullUpdateWorker.kt")
        val readFn = workerSrc.substringAfter("fun retainedUpdate():", missingDelimiterValue = "")
            .substringBefore("private fun readRetainedUnlocked()", missingDelimiterValue = "")
        assertTrue("retainedUpdate() must read under retainedLock", readFn.contains("synchronized(retainedLock)"))
        assertTrue("saveRetainedUpdateIfNewer writes single tuple key", workerSrc.contains("\"retained_update_tuple\""))
    }

    @Test
    fun `enrollment epoch change discards queued blocked alert with zero transport calls and allows same-build redelivery`() = runBlocking {
        val posted = mutableListOf<AlertDto>()
        var currentEnrollment = BlockedAlertEnrollment(
            enrollmentKey = "enr-epoch-1",
            childId = "child-1",
            deviceId = "dev-1",
        )

        // Enrollment 1 claims build 1788 once; duplicate in same enrollment is suppressed.
        val claim1 = FullUpdateResultPolicy.blockedClaimKey("enr-epoch-1", 1788L)
        assertTrue(FullUpdateResultPolicy.shouldClaimBlockedForEnrollment("enr-epoch-1", 1788L, previousClaimKey = null))
        assertFalse(FullUpdateResultPolicy.shouldClaimBlockedForEnrollment("enr-epoch-1", 1788L, previousClaimKey = claim1))

        // Phone re-pairs to enrollment 2 BEFORE the queued blocked alert for enrollment 1 is sent/retried.
        currentEnrollment = BlockedAlertEnrollment(
            enrollmentKey = "enr-epoch-2",
            childId = "child-2",
            deviceId = "dev-2",
        )
        val staleOutcome = UpdateBlockedNotifier.deliverForEnrollment(
            originEnrollmentKey = "enr-epoch-1",
            targetVersion = 1788L,
            readCurrentEnrollment = { currentEnrollment },
            postAlert = { posted.add(it) },
        )
        assertEquals(BlockedAlertSendOutcome.DISCARDED_STALE_ENROLLMENT, staleOutcome)
        assertEquals("stale enrollment work must never touch transport or attribute to new child", 0, posted.size)

        // Same build 1788 under enrollment 2 is allowed (not suppressed by enrollment 1's claim) and uses a distinct work name.
        assertTrue(FullUpdateResultPolicy.shouldClaimBlockedForEnrollment("enr-epoch-2", 1788L, previousClaimKey = claim1))
        val work1 = FullUpdateResultPolicy.blockedWorkName("enr-epoch-1", 1788L)
        val work2 = FullUpdateResultPolicy.blockedWorkName("enr-epoch-2", 1788L)
        assertNotEquals("WorkManager unique work name must be scoped per enrollment", work1, work2)
        assertNotEquals("blocked work name stays distinct from declined work name", work2, "update_declined_1788")

        // Enrollment 2's own blocked alert delivers cleanly to child-2 / dev-2.
        val freshOutcome = UpdateBlockedNotifier.deliverForEnrollment(
            originEnrollmentKey = "enr-epoch-2",
            targetVersion = 1788L,
            readCurrentEnrollment = { currentEnrollment },
            postAlert = { posted.add(it) },
        )
        assertEquals(BlockedAlertSendOutcome.SENT, freshOutcome)
        assertEquals(1, posted.size)
        assertEquals("child-2", posted[0].childId)
        assertEquals("dev-2", posted[0].deviceId)
        assertEquals(FullUpdateResultPolicy.TYPE_UPDATE_BLOCKED, posted[0].metadata["type"])

        // Unpairing (null enrollmentKey) also discards cleanly with zero transport calls.
        currentEnrollment = BlockedAlertEnrollment(enrollmentKey = null, childId = null, deviceId = null)
        val unpairedOutcome = UpdateBlockedNotifier.deliverForEnrollment(
            originEnrollmentKey = "enr-epoch-2",
            targetVersion = 1788L,
            readCurrentEnrollment = { currentEnrollment },
            postAlert = { posted.add(it) },
        )
        assertEquals(BlockedAlertSendOutcome.DISCARDED_STALE_ENROLLMENT, unpairedOutcome)
        assertEquals(1, posted.size)
    }

    @Test
    fun `unreferenced corrupt destination is safely replaced while active corrupt destination fails closed`() {
        val dir = Files.createTempDirectory("osra-corrupt-dest-1752").toFile()
        val srcDir = Files.createTempDirectory("osra-corrupt-src-1752").toFile()
        try {
            val payload = "verified-apk-bytes-1790".toByteArray()
            val sha = MessageDigest.getInstance("SHA-256").digest(payload).joinToString("") { "%02x".format(it) }
            val src = File(srcDir, "downloaded.apk").apply { writeBytes(payload) }
            val candidate = RetainedUpdateMetadata(versionCode = 1790L, sha256 = sha, size = payload.size.toLong())
            val dest = File(dir, RetainedUpdatePolicy.archiveFileName(1790L, sha))

            // Case 1: destination is already the active published archive -> fail closed and never mutate/delete.
            dest.writeText("corrupt-active-bytes")
            assertFalse(
                "active published destination must fail closed",
                FullUpdater.publishVerifiedArchiveAtomically(
                    dir = dir,
                    verifiedArchive = src,
                    candidate = candidate,
                    activeRetained = candidate,
                ),
            )
            assertEquals("active file must remain untouched", "corrupt-active-bytes", dest.readText())

            // Case 2: destination is an unreferenced corrupt leftover (activeRetained is null or another build) ->
            // safely unlink stale file and atomically rename freshly verified APK into place.
            val otherActive = RetainedUpdateMetadata(versionCode = 1788L, sha256 = hashA, size = 1024L)
            assertTrue(
                "unreferenced corrupt destination should be replaced atomically",
                FullUpdater.publishVerifiedArchiveAtomically(
                    dir = dir,
                    verifiedArchive = src,
                    candidate = candidate,
                    activeRetained = otherActive,
                ),
            )
            assertEquals(payload.size.toLong(), dest.length())
            assertEquals(String(payload), dest.readText())
            assertTrue("no temp files left behind", dir.listFiles().orEmpty().none { it.name.startsWith("tmp-") })
        } finally {
            dir.deleteRecursively()
            srcDir.deleteRecursively()
        }
    }

    @Test
    fun `blocked alert worker retries up to 8 transient attempts then stops cleanly`() {
        assertEquals(8, FullUpdateResultPolicy.MAX_BLOCKED_RETRY_ATTEMPTS)
        for (attempt in 0 until 8) {
            assertTrue("attempt $attempt should retry on transient failure", FullUpdateResultPolicy.shouldRetryBlockedAttempt(true, attempt))
            assertFalse("attempt $attempt must not retry when non-transient", FullUpdateResultPolicy.shouldRetryBlockedAttempt(false, attempt))
        }
        assertFalse("attempt 8 stops cleanly (server 24 h backstop covers)", FullUpdateResultPolicy.shouldRetryBlockedAttempt(true, 8))
        assertFalse("negative attempt never retries", FullUpdateResultPolicy.shouldRetryBlockedAttempt(true, -1))
    }

    @Test
    fun `deliverForEnrollment rejects blank deviceId and mid-flight enrollment flip before calling transport`() = runBlocking {
        val posted = mutableListOf<AlertDto>()

        // Blank deviceId must be rejected with zero transport calls.
        val missingDevice = UpdateBlockedNotifier.deliverForEnrollment(
            originEnrollmentKey = "enr-1",
            targetVersion = 1790L,
            readCurrentEnrollment = { BlockedAlertEnrollment("enr-1", "child-1", "   ") },
            postAlert = { posted.add(it) },
        )
        assertEquals(BlockedAlertSendOutcome.DISCARDED_STALE_ENROLLMENT, missingDevice)
        assertEquals(0, posted.size)

        // Enrollment flips between initial read and pre-send confirmation -> discarded with zero transport calls.
        var reads = 0
        val flippedMidFlight = UpdateBlockedNotifier.deliverForEnrollment(
            originEnrollmentKey = "enr-1",
            targetVersion = 1790L,
            readCurrentEnrollment = {
                reads += 1
                if (reads == 1) {
                    BlockedAlertEnrollment("enr-1", "child-1", "dev-1")
                } else {
                    BlockedAlertEnrollment("enr-2", "child-2", "dev-2")
                }
            },
            postAlert = { posted.add(it) },
        )
        assertEquals(BlockedAlertSendOutcome.DISCARDED_STALE_ENROLLMENT, flippedMidFlight)
        assertEquals("mid-flight enrollment flip must abort before invoking transport", 0, posted.size)
        assertEquals(2, reads)
    }

    @Test
    fun `pruneOrphanedTempFiles deletes stale tmp leftovers while sparing recent in-flight copies and active archives`() {
        val dir = Files.createTempDirectory("osra-tmp-prune-1755").toFile()
        try {
            val nowMs = 1_765_000_000_000L
            val staleTmp = File(dir, "tmp-1790-123456789.apk").apply {
                writeText("half-written-before-crash")
                setLastModified(nowMs - RetainedUpdatePolicy.ORPHANED_TMP_MAX_AGE_MS - 1_000L)
            }
            val negativeNanosStaleTmp = File(dir, "tmp-1790--42.apk").apply {
                writeText("negative-nanotime-stale")
                setLastModified(nowMs - RetainedUpdatePolicy.ORPHANED_TMP_MAX_AGE_MS - 2_000L)
            }
            val recentTmp = File(dir, "tmp-1790-987654321.apk").apply {
                writeText("in-flight-copy")
                setLastModified(nowMs - 30_000L)
            }
            val futureDatedTmp = File(dir, "tmp-1790-555555555.apk").apply {
                writeText("clock-moved-back")
                setLastModified(nowMs + 60_000L)
            }
            val activeArchive = File(dir, RetainedUpdatePolicy.archiveFileName(1790L, hashB)).apply {
                writeText("verified-archive")
                setLastModified(nowMs - RetainedUpdatePolicy.ORPHANED_TMP_MAX_AGE_MS * 10L)
            }

            val deleted = FullUpdater.pruneOrphanedTempFiles(dir, nowMs = nowMs)
            assertEquals(2, deleted)
            assertFalse("stale tmp leftover must be pruned", staleTmp.exists())
            assertFalse("stale negative-nanoTime tmp leftover must be pruned", negativeNanosStaleTmp.exists())
            assertTrue("recent in-flight tmp must be spared", recentTmp.isFile)
            assertTrue("future-dated tmp (clock moved back) must be safely spared", futureDatedTmp.isFile)
            assertTrue("immutable retained archive must never be pruned as tmp", activeArchive.isFile)

            // #1763 follow-up: archive pruning and orphaned-tmp pruning run in separate runCatching blocks.
            val updaterSrc = sourceFile("app/src/full/java/com/familyshield/agent/update/FullUpdater.kt")
            val cleanupFn = updaterSrc.substringAfter("internal fun cleanupRetainedUpToVersion(")
                .substringBefore("internal fun cleanupInstalledRetainedApk(")
            assertTrue(
                "archive prune runs in its own runCatching block",
                cleanupFn.contains("runCatching { pruneRetainedArchivesUpTo("),
            )
            assertTrue(
                "tmp prune runs in its own runCatching block",
                cleanupFn.contains("runCatching { pruneOrphanedTempFiles("),
            )
        } finally {
            dir.deleteRecursively()
        }
    }

    @Test
    fun `unreferenced corrupt destination followed by failed atomic rename deletes corrupt file and leaves no half-written file`() {
        val dir = Files.createTempDirectory("osra-corrupt-rename-fail-1755").toFile()
        val srcDir = Files.createTempDirectory("osra-corrupt-rename-src-1755").toFile()
        try {
            val payload = "verified-apk-bytes-1791".toByteArray()
            val sha = MessageDigest.getInstance("SHA-256").digest(payload).joinToString("") { "%02x".format(it) }
            val src = File(srcDir, "downloaded.apk").apply { writeBytes(payload) }
            val candidate = RetainedUpdateMetadata(versionCode = 1791L, sha256 = sha, size = payload.size.toLong())
            val dest = File(dir, RetainedUpdatePolicy.archiveFileName(1791L, sha)).apply {
                writeText("corrupt-unreferenced-leftover")
            }

            val published = FullUpdater.publishVerifiedArchiveAtomically(
                dir = dir,
                verifiedArchive = src,
                candidate = candidate,
                activeRetained = null,
                rename = { _, _ -> false },
            )
            assertFalse("failed atomic rename after unlinking corrupt dest must return false", published)
            assertFalse("corrupt dest must be gone with no half-written replacement", dest.exists())
            assertTrue("temp file must be deleted in finally", dir.listFiles().orEmpty().none { it.name.startsWith("tmp-") })
        } finally {
            dir.deleteRecursively()
            srcDir.deleteRecursively()
        }
    }

    private fun sourceFile(relative: String): String {
        val candidates = listOf(relative, relative.removePrefix("app/"))
        var dir: File? = File(System.getProperty("user.dir")).absoluteFile
        while (dir != null) {
            for (rel in candidates) {
                val candidate = File(dir, rel)
                if (candidate.isFile) return candidate.readText()
            }
            dir = dir.parentFile
        }
        throw AssertionError("could not find $relative from ${System.getProperty("user.dir")}")
    }
}
