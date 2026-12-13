package com.familyshield.agent.update

import android.content.pm.PackageInstaller
import java.io.File
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * #1799 (PR 1, Android): unit tests for per-pairing, per-fingerprint MIUI background-install
 * refusal memory, every-build probe invariant, Child Home "Update ready" card gating, one-alert-
 * per-build dedupe, and clear triggers (successful background install, re-pair, fingerprint change).
 *
 * Fail-first mutants:
 * - M1: Record refusal memory on `DECLINED` or `REASON_VERIFICATION_REFUSED` ->
 *   `only pre-prompt SYSTEM_FAILURE sets refusal memory; decline and verifier refusal do not` fails.
 * - M2: Skip `commit` on a newer build (`targetVersion > activeRefusal.build`) ->
 *   `next build still probes background commit and notifies immediately while same refused build avoids commit spam` fails.
 * - M3: Keep stale refusal active across re-pair (`pairingKey` change) or ROM update (`fingerprint` change) ->
 *   `re-pair, fingerprint change, and successful background install clear refusal memory` fails.
 * - M4: Drop `recordBackgroundInstallRefusal` or `clearBackgroundInstallRefusal` from `FullUpdater`,
 *   drop `onPairingCleared` from `AgentSettings.clearPairing`, or drop the Child Home update card wiring ->
 *   `source wiring records refusal on pre-prompt abort, clears on install or repair, and renders Child Home card with existing strings` fails.
 */
class FullUpdateRefusalMemory1799Test {

    private val hash = "c".repeat(64)
    private val pairingA = "enroll-aaa-111"
    private val pairingB = "enroll-bbb-222"
    private val fp1 = "Xiaomi/earth_global/earth:14/UP1A.231005.007/V816.0.4.0:user/release-keys"
    private val fp2 = "Xiaomi/earth_global/earth:14/UP1A.231005.007/V816.0.9.0:user/release-keys"

    @Test
    fun `atomic encode and decode round-trip preserves pairing, fingerprint, build, and timestamp`() {
        val record = BackgroundInstallRefusal(
            pairingKey = pairingA,
            fingerprint = fp1,
            build = 1963L,
            recordedAtMs = 1_797_150_000_000L,
        )
        val encoded = BackgroundInstallRefusalPolicy.encode(record)
        assertNotNull(encoded)
        assertEquals(record, BackgroundInstallRefusalPolicy.decode(encoded))
        assertNull(BackgroundInstallRefusalPolicy.decode(null))
        assertNull(BackgroundInstallRefusalPolicy.decode("malformed"))
        assertNull(BackgroundInstallRefusalPolicy.encode(record.copy(pairingKey = "bad\nkey")))
        assertNull(BackgroundInstallRefusalPolicy.encode(record.copy(build = 0L)))
    }

    @Test
    fun `only pre-prompt SYSTEM_FAILURE sets refusal memory while decline and verifier refusal do not`() {
        val prePromptAborted = FullUpdateResultPolicy.classify(
            PackageInstaller.STATUS_FAILURE_ABORTED,
            confirmationShown = false,
        )
        assertTrue(BackgroundInstallRefusalPolicy.shouldRecordRefusal(prePromptAborted))

        val prePromptBlocked = FullUpdateResultPolicy.classify(
            PackageInstaller.STATUS_FAILURE_BLOCKED,
            confirmationShown = false,
        )
        assertTrue(BackgroundInstallRefusalPolicy.shouldRecordRefusal(prePromptBlocked))

        // Child declined after seeing confirmation prompt -> must NOT set refusal memory.
        val childDeclined = FullUpdateResultPolicy.classify(
            PackageInstaller.STATUS_FAILURE_ABORTED,
            confirmationShown = true,
        )
        assertEquals(FullUpdateResultPolicy.Outcome.DECLINED, childDeclined.outcome)
        assertFalse(BackgroundInstallRefusalPolicy.shouldRecordRefusal(childDeclined))

        // Play Protect / package verifier refusal -> must NOT set refusal memory.
        val verifierRefused = FullUpdateResultPolicy.classify(
            PackageInstaller.STATUS_FAILURE_BLOCKED,
            confirmationShown = false,
            verificationRefused = true,
        )
        assertEquals(FullUpdateResultPolicy.REASON_VERIFICATION_REFUSED, verifierRefused.reason)
        assertFalse(BackgroundInstallRefusalPolicy.shouldRecordRefusal(verifierRefused))

        // Pending user action and success never set refusal memory.
        assertFalse(
            BackgroundInstallRefusalPolicy.shouldRecordRefusal(
                FullUpdateResultPolicy.classify(PackageInstaller.STATUS_PENDING_USER_ACTION),
            ),
        )
        assertFalse(
            BackgroundInstallRefusalPolicy.shouldRecordRefusal(
                FullUpdateResultPolicy.classify(PackageInstaller.STATUS_SUCCESS),
            ),
        )
    }

    @Test
    fun `next build still probes background commit and notifies immediately while same refused build avoids commit spam`() {
        val refused1963 = BackgroundInstallRefusal(
            pairingKey = pairingA,
            fingerprint = fp1,
            build = 1963L,
            recordedAtMs = 1_000_000L,
        )

        // Next build (2033 > 1963): MUST still attempt background commit (every new build is a probe).
        assertTrue(
            BackgroundInstallRefusalPolicy.shouldAttemptBackgroundCommit(
                activeRefusal = refused1963,
                targetVersion = 2033L,
                hasVerifiedRetained = false,
            ),
        )
        assertTrue(
            BackgroundInstallRefusalPolicy.shouldAttemptBackgroundCommit(
                activeRefusal = refused1963,
                targetVersion = 2033L,
                hasVerifiedRetained = true,
            ),
        )
        // Next build also passes the notice gate immediately (even 1 s after prior build's notice).
        assertTrue(FullUpdateRetryPolicy.mayNotify(version = 2033L, now = 1_001_000L, lastVersion = 1963L, lastAt = 1_000_000L))

        // Same already-refused build with verified retained APK: do not spam repeated background commits.
        assertFalse(
            BackgroundInstallRefusalPolicy.shouldAttemptBackgroundCommit(
                activeRefusal = refused1963,
                targetVersion = 1963L,
                hasVerifiedRetained = true,
            ),
        )
        // Same build without a verified retained APK: must still re-download, verify, and probe.
        assertTrue(
            BackgroundInstallRefusalPolicy.shouldAttemptBackgroundCommit(
                activeRefusal = refused1963,
                targetVersion = 1963L,
                hasVerifiedRetained = false,
            ),
        )
        // No refusal recorded: always attempt commit.
        assertTrue(
            BackgroundInstallRefusalPolicy.shouldAttemptBackgroundCommit(
                activeRefusal = null,
                targetVersion = 1963L,
                hasVerifiedRetained = true,
            ),
        )
    }

    @Test
    fun `re-pair, fingerprint change, and successful background install clear refusal memory`() {
        val stored = BackgroundInstallRefusal(
            pairingKey = pairingA,
            fingerprint = fp1,
            build = 2033L,
            recordedAtMs = 2_000_000L,
        )

        // Matching pairing + fingerprint -> ACTIVE.
        val active = BackgroundInstallRefusalPolicy.evaluate(stored, pairingA, fp1)
        assertEquals(BackgroundInstallRefusalPolicy.ActiveState.ACTIVE, active.state)
        assertEquals(stored, active.active)

        // Re-pair (pairingKey changed) -> STALE_CLEAR.
        val repaired = BackgroundInstallRefusalPolicy.evaluate(stored, pairingB, fp1)
        assertEquals(BackgroundInstallRefusalPolicy.ActiveState.STALE_CLEAR, repaired.state)
        assertNull(repaired.active)

        // Unpaired (blank/null pairingKey) -> STALE_CLEAR.
        assertEquals(
            BackgroundInstallRefusalPolicy.ActiveState.STALE_CLEAR,
            BackgroundInstallRefusalPolicy.evaluate(stored, null, fp1).state,
        )

        // OS/ROM update (Build.FINGERPRINT changed) -> STALE_CLEAR.
        val updatedRom = BackgroundInstallRefusalPolicy.evaluate(stored, pairingA, fp2)
        assertEquals(BackgroundInstallRefusalPolicy.ActiveState.STALE_CLEAR, updatedRom.state)
        assertNull(updatedRom.active)

        // Successful background install clears refusal memory; other outcomes do not.
        assertTrue(
            BackgroundInstallRefusalPolicy.shouldClearOnOutcome(
                FullUpdateResultPolicy.classify(PackageInstaller.STATUS_SUCCESS),
            ),
        )
        assertFalse(
            BackgroundInstallRefusalPolicy.shouldClearOnOutcome(
                FullUpdateResultPolicy.classify(PackageInstaller.STATUS_PENDING_USER_ACTION),
            ),
        )
        assertFalse(
            BackgroundInstallRefusalPolicy.shouldClearOnOutcome(
                FullUpdateResultPolicy.classify(PackageInstaller.STATUS_FAILURE_ABORTED, confirmationShown = false),
            ),
        )
    }

    @Test
    fun `one parent alert per build holds across repeated ticks while allowing next build and re-pair`() {
        val claim2033 = FullUpdateResultPolicy.blockedClaimKey(pairingA, 2033L)
        assertNotNull(claim2033)
        // First time for build 2033 -> sends once.
        assertTrue(FullUpdateResultPolicy.shouldClaimBlockedForEnrollment(pairingA, 2033L, previousClaimKey = null))
        // Repeated worker tick for same build 2033 -> suppressed (0 duplicate parent alerts).
        assertFalse(FullUpdateResultPolicy.shouldClaimBlockedForEnrollment(pairingA, 2033L, previousClaimKey = claim2033))
        // Next build 2042 -> sends once for 2042.
        assertTrue(FullUpdateResultPolicy.shouldClaimBlockedForEnrollment(pairingA, 2042L, previousClaimKey = claim2033))
        // Re-paired enrollment for same build 2033 -> allowed once for new enrollment.
        assertTrue(FullUpdateResultPolicy.shouldClaimBlockedForEnrollment(pairingB, 2033L, previousClaimKey = claim2033))
    }

    @Test
    fun `Child Home Update ready card shows immediately for verified retained update and hides once installed or verifier-refused`() {
        val retained = RetainedUpdateMetadata(versionCode = 2033L, sha256 = hash, size = 40_000_000L)
        // Active refusal + verified retained APK -> card shows immediately.
        assertTrue(
            BackgroundInstallRefusalPolicy.shouldShowChildHomeUpdateCard(
                pendingVersion = 2033L,
                installedVersion = 1945L,
                retained = retained,
                retainedFileExists = true,
                foregroundAction = FullUpdateState.FOREGROUND_RETRY,
                hasActiveRefusal = true,
            ),
        )
        // Installed build caught up -> card hides.
        assertFalse(
            BackgroundInstallRefusalPolicy.shouldShowChildHomeUpdateCard(
                pendingVersion = 2033L,
                installedVersion = 2033L,
                retained = retained,
                retainedFileExists = true,
                foregroundAction = FullUpdateState.FOREGROUND_RETRY,
                hasActiveRefusal = true,
            ),
        )
        // Retained file missing -> card hides.
        assertFalse(
            BackgroundInstallRefusalPolicy.shouldShowChildHomeUpdateCard(
                pendingVersion = 2033L,
                installedVersion = 1945L,
                retained = retained,
                retainedFileExists = false,
                foregroundAction = FullUpdateState.FOREGROUND_RETRY,
                hasActiveRefusal = true,
            ),
        )
        // Play Protect / verifier refusal -> card hides (dialog handles verification refusal).
        assertFalse(
            BackgroundInstallRefusalPolicy.shouldShowChildHomeUpdateCard(
                pendingVersion = 2033L,
                installedVersion = 1945L,
                retained = retained,
                retainedFileExists = true,
                foregroundAction = FullUpdateState.FOREGROUND_VERIFICATION_REFUSED,
                hasActiveRefusal = false,
            ),
        )
    }

    @Test
    fun `source wiring records refusal on pre-prompt abort, clears on install or repair, and renders Child Home card with existing strings`() {
        val updater = sourceFile("app/src/full/java/com/familyshield/agent/update/FullUpdater.kt")
        val worker = sourceFile("app/src/full/java/com/familyshield/agent/update/FullUpdateWorker.kt")
        val schedule = sourceFile("app/src/full/java/com/familyshield/agent/update/ChildUpdateSchedule.kt")
        val settings = sourceFile("app/src/main/java/com/familyshield/agent/data/AgentSettings.kt")
        val homeScreen = sourceFile("app/src/main/java/com/familyshield/agent/ui/home/ChildHomeScreen.kt")
        val pairingActivity = sourceFile("app/src/main/java/com/familyshield/agent/setup/PairingActivity.kt")

        // 1. FullUpdater clears on INSTALLED and records ONLY on non-verifier SYSTEM_FAILURE.
        val installedBranch = updater.substringAfter("FullUpdateResultPolicy.Outcome.INSTALLED -> {")
            .substringBefore("FullUpdateResultPolicy.Outcome.DECLINED -> {")
        assertTrue(installedBranch.contains("clearBackgroundInstallRefusal()"))

        val declinedBranch = updater.substringAfter("FullUpdateResultPolicy.Outcome.DECLINED -> {")
            .substringBefore("FullUpdateResultPolicy.Outcome.SYSTEM_FAILURE -> {")
        assertFalse("DECLINED must never record refusal memory", declinedBranch.contains("recordBackgroundInstallRefusal"))

        val sysFailBranch = updater.substringAfter("FullUpdateResultPolicy.Outcome.SYSTEM_FAILURE -> {")
        val verifierReturn = sysFailBranch.indexOf("return")
        val recordCall = sysFailBranch.indexOf("recordBackgroundInstallRefusal(")
        assertTrue(
            "pre-prompt SYSTEM_FAILURE must record refusal memory AFTER verifierRefused early return",
            verifierReturn in 0 until recordCall,
        )

        // 2. FullUpdateWorker keeps verifying every manifest/APK and uses BackgroundInstallRefusalPolicy.
        assertTrue(worker.contains("activeBackgroundInstallRefusal("))
        assertTrue(worker.contains("BackgroundInstallRefusalPolicy.shouldAttemptBackgroundCommit("))

        // 3. AgentSettings.clearPairing clears refusal memory before credentials vanish.
        val clearPairingFn = settings.substringAfter("suspend fun clearPairing()")
            .substringBefore("secure.putString(SECURE_DEVICE_TOKEN, null)")
        assertTrue(clearPairingFn.contains("ChildUpdateSchedule.onPairingCleared(context)"))

        // 4. ChildUpdateSchedule builds the Child Home card from existing #1813 strings only.
        assertTrue(schedule.contains("fun readyUpdateCard("))
        assertTrue(schedule.contains("R.string.full_update_blocked_title"))
        assertTrue(schedule.contains("R.string.full_update_ready_body"))
        assertTrue(schedule.contains("R.string.full_update_guide_continue"))
        assertTrue(schedule.contains("fun launchReadyUpdate("))
        assertTrue(schedule.contains("fun onPairingCleared("))

        // 5. ChildHomeScreen and PairingActivity render the calm card (never palette.danger).
        assertTrue(homeScreen.contains("val updateReadyTitle: String"))
        assertTrue(homeScreen.contains("onInstallUpdate: () -> Unit"))
        assertFalse(homeScreen.contains("palette.danger"))
        assertTrue(pairingActivity.contains("ChildUpdateSchedule.readyUpdateCard("))
        assertTrue(pairingActivity.contains("ChildUpdateSchedule.launchReadyUpdate("))
    }

    private fun sourceFile(relativePath: String): String =
        listOf(File(relativePath), File("../$relativePath")).first(File::isFile).readText()
}
