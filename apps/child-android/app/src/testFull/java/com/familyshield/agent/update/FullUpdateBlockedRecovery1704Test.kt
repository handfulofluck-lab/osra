package com.familyshield.agent.update

import android.content.pm.PackageInstaller
import java.io.File
import java.nio.file.Files
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * #1704 + osra-security#145: unit tests for immutable target-and-digest Child Full APK retention,
 * scoped cleanup, stale-tap / stale-callback negative cases, one-alert-per-version dedupe, and
 * source wiring invariants.
 *
 * Fail-first mutants:
 * - M1: Drop `retainVerifiedArchive(...)` from `FullUpdater.stage()` ->
 *   `FullUpdater retains verified APK before session commit and wires SYSTEM_FAILURE recovery` fails.
 * - M2: Drop `FullUpdateNotice.show` or `UpdateBlockedNotifier.reportBlocked` from `Outcome.SYSTEM_FAILURE` ->
 *   `FullUpdater retains verified APK before session commit and wires SYSTEM_FAILURE recovery` fails.
 * - M3: Drop `cleanupRetainedUpToVersion` from `Outcome.INSTALLED` ->
 *   `successful install cleans up scoped retained APK without sending blocked alert` fails.
 * - M4: Drop `targetVersion != lastAlertedVersion` in `shouldAlertBlocked` ->
 *   `blocked alert enforces one-alert-per-version dedupe and distinct metadata type` fails.
 * - M5: Delete newer build's archive on a stale notification tap or stale cleanup ->
 *   `stale notification tap preserves newer retained archive and refreshes notice` and
 *   `cleanup arriving during a newer retain deletes only older files and preserves newer archive` fail.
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
            .substringBefore("private fun writeSession(", missingDelimiterValue = "")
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
