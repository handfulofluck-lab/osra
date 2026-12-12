package com.familyshield.agent.update

import android.content.pm.PackageInstaller
import java.io.File
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * #1704 (Ahmed, Redmi / MIUI 14 Child 1688 -> 1788): when MIUI/OEM blocks background
 * `PackageInstaller.Session.commit()` before any prompt (`SYSTEM_FAILURE`), the child phone must
 * retain the already-verified APK, show a child install notification that opens the system
 * installer on tap without re-downloading, and send one immediate deduped parent alert
 * (`update_blocked`, distinct from `update_declined`). Normal successful installs emit zero
 * failure notices and delete the retained APK.
 *
 * Fail-first mutants (each fails on `main` before #1704 and breaks if removed):
 * - M1: Drop `retainVerifiedArchive(...)` from `FullUpdater.stage()` ->
 *   `FullUpdater retains verified APK before session commit and wires SYSTEM_FAILURE recovery` fails.
 * - M2: Drop `FullUpdateNotice.show` or `UpdateBlockedNotifier.reportBlocked` from `Outcome.SYSTEM_FAILURE` ->
 *   `FullUpdater retains verified APK before session commit and wires SYSTEM_FAILURE recovery` fails.
 * - M3: Drop `deleteRetainedApk` from `Outcome.INSTALLED` ->
 *   `successful install clears notice and deletes retained APK without sending blocked alert` fails.
 * - M4: Drop `targetVersion != lastAlertedVersion` in `shouldAlertBlocked` ->
 *   `blocked alert enforces one-alert-per-version dedupe and distinct metadata type` fails.
 * - M5: Allow stale/wrong-size/bad-hash retained metadata in `RetainedUpdatePolicy.canInstallRetained` ->
 *   `retained APK policy gates on newer version, exact size, and 64-hex sha256` fails.
 */
class FullUpdateBlockedRecovery1704Test {

    private val validHash = "a".repeat(64)

    @Test
    fun `retained APK policy gates on newer version, exact size, and 64-hex sha256`() {
        val meta = RetainedUpdateMetadata(versionCode = 1788L, sha256 = validHash, size = 12_345L)
        assertTrue(
            RetainedUpdatePolicy.canInstallRetained(
                metadata = meta,
                installedVersion = 1688L,
                expectedTargetVersion = 1788L,
                fileExists = true,
                fileSize = 12_345L,
            ),
        )
        // Expected target version 0L allows matching any strictly newer retained version.
        assertTrue(
            RetainedUpdatePolicy.canInstallRetained(
                metadata = meta,
                installedVersion = 1688L,
                expectedTargetVersion = 0L,
                fileExists = true,
                fileSize = 12_345L,
            ),
        )
        // Already installed or older -> refused and marked for deletion.
        assertFalse(
            RetainedUpdatePolicy.canInstallRetained(
                metadata = meta,
                installedVersion = 1788L,
                expectedTargetVersion = 1788L,
                fileExists = true,
                fileSize = 12_345L,
            ),
        )
        assertTrue(RetainedUpdatePolicy.shouldDeleteRetained(meta, installedVersion = 1788L))
        assertTrue(RetainedUpdatePolicy.shouldDeleteRetained(meta, installedVersion = 1789L))
        assertFalse(RetainedUpdatePolicy.shouldDeleteRetained(meta, installedVersion = 1688L))
        assertFalse(RetainedUpdatePolicy.shouldDeleteRetained(null, installedVersion = 1788L))

        // Target mismatch, missing file, truncated size, or malformed sha256 -> refused.
        assertFalse(RetainedUpdatePolicy.canInstallRetained(meta, 1688L, 1789L, true, 12_345L))
        assertFalse(RetainedUpdatePolicy.canInstallRetained(meta, 1688L, 1788L, false, 12_345L))
        assertFalse(RetainedUpdatePolicy.canInstallRetained(meta, 1688L, 1788L, true, 12_344L))
        assertFalse(
            RetainedUpdatePolicy.canInstallRetained(
                meta.copy(sha256 = "not-a-sha256"),
                1688L,
                1788L,
                true,
                12_345L,
            ),
        )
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
        assertNull(FullUpdateResultPolicy.blockedDedupeKey(null, 1788L))
        assertNull(FullUpdateResultPolicy.blockedDedupeKey("dev-1", 0L))
        // Never leaks raw Android PackageInstaller constants.
        assertFalse(alert.title.contains("STATUS_FAILURE"))
        assertFalse(alert.body.contains("STATUS_FAILURE"))
        assertFalse(alert.body.contains("PKMS"))
    }

    @Test
    fun `pre-prompt MIUI failure stays SYSTEM_FAILURE while post-prompt decline stays DECLINED`() {
        val prePrompt = FullUpdateResultPolicy.classify(
            PackageInstaller.STATUS_FAILURE_ABORTED,
            confirmationShown = false,
        )
        assertEquals(FullUpdateResultPolicy.Outcome.SYSTEM_FAILURE, prePrompt.outcome)
        val postPrompt = FullUpdateResultPolicy.classify(
            PackageInstaller.STATUS_FAILURE_ABORTED,
            confirmationShown = true,
        )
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
        assertTrue(
            "verified APK is retained strictly after policy.verifyArchive and before writeSession",
            verifyIdx in 0 until retainIdx && retainIdx < writeIdx,
        )

        val sysFail = updater.substringAfter("FullUpdateResultPolicy.Outcome.SYSTEM_FAILURE -> {", missingDelimiterValue = "")
            .substringBefore("\n                }", missingDelimiterValue = "")
        assertTrue("SYSTEM_FAILURE creates foreground install intent", sysFail.contains("FullUpdateInstallActivity.createIntent("))
        assertTrue("SYSTEM_FAILURE shows Bureau blocked notification", sysFail.contains("R.string.full_update_blocked_title") && sysFail.contains("R.string.full_update_blocked_body"))
        assertTrue("SYSTEM_FAILURE notifies parent via UpdateBlockedNotifier", sysFail.contains("UpdateBlockedNotifier.reportBlocked("))
    }

    @Test
    fun `successful install clears notice and deletes retained APK without sending blocked alert`() {
        val updater = sourceFile("app/src/full/java/com/familyshield/agent/update/FullUpdater.kt")
        val installed = updater.substringAfter("FullUpdateResultPolicy.Outcome.INSTALLED -> {", missingDelimiterValue = "")
            .substringBefore("FullUpdateResultPolicy.Outcome.DECLINED -> {", missingDelimiterValue = "")
        assertTrue("INSTALLED cancels notice", installed.contains("FullUpdateNotice.cancel(context)"))
        assertTrue("INSTALLED deletes retained APK", installed.contains("deleteRetainedApk(context)"))
        assertFalse("INSTALLED never triggers UpdateBlockedNotifier", installed.contains("UpdateBlockedNotifier"))
    }

    @Test
    fun `FullUpdateInstallActivity re-verifies retained APK and opens ACTION_VIEW via FileProvider`() {
        val activity = sourceFile("app/src/full/java/com/familyshield/agent/update/FullUpdateInstallActivity.kt")
        val verifyIdx = activity.indexOf("FullUpdater.verifyRetainedApkForInstall(")
        val uriIdx = activity.indexOf("FileProvider.getUriForFile(")
        val viewIdx = activity.indexOf("Intent.ACTION_VIEW")
        assertTrue("re-verifies before creating FileProvider URI and launching ACTION_VIEW", verifyIdx in 0 until uriIdx && uriIdx < viewIdx)
        assertTrue("grants read URI permission to system installer", activity.contains("Intent.FLAG_GRANT_READ_URI_PERMISSION"))
        assertTrue("uses application/vnd.android.package-archive MIME type", activity.contains("application/vnd.android.package-archive"))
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
