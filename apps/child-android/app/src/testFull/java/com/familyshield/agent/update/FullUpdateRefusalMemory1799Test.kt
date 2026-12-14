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
 * refusal memory, strict pre-prompt evidence gating, verification-refused state preservation,
 * Child Home "Update ready" card gating, one-alert-per-build dedupe, 7-locale card title parity,
 * and clear triggers (successful background install, re-pair, fingerprint change).
 *
 * Fail-first mutants:
 * - M1: Record refusal memory on post-prompt failure, recoverable storage/generic/device failure,
 *   `DECLINED`, or `REASON_VERIFICATION_REFUSED` ->
 *   `only genuine pre-prompt ABORTED or BLOCKED sets refusal memory; post-prompt, storage, and verifier failures do not` fails.
 * - M2: Overwrite `FOREGROUND_VERIFICATION_REFUSED` on a later periodic refresh or show the Child Home
 *   card for a verifier-refused build ->
 *   `verification-refused state survives periodic refresh and keeps Child Home card hidden even with prior OEM refusal` fails.
 * - M3: Keep stale refusal active across re-pair (`pairingKey` change) or ROM update (`fingerprint` change) ->
 *   `re-pair, fingerprint change, and successful background install clear refusal memory` fails.
 * - M4: Drop `recordBackgroundInstallRefusal` or `clearBackgroundInstallRefusal` from `FullUpdater`,
 *   skip `writeSession` on refusal memory, drop `onPairingCleared` from `AgentSettings.clearPairing`,
 *   or drop the Child Home update card wiring ->
 *   `source wiring records pre-prompt refusal, preserves scheduled commit and verification refusal, and renders Child Home card` fails.
 * - M5: Clear the same-session handoff before checking whether a `FOREGROUND_VERIFICATION_REFUSED`
 *   must be preserved, or let an ordinary `SYSTEM_FAILURE` clear it ->
 *   `same-session ordinary failure never clears a verification refusal handoff` and
 *   `receiver reads the handoff before clearing and gates the clear on the preservation policy` fail.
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
    fun `only genuine pre-prompt ABORTED or BLOCKED sets refusal memory while post-prompt, storage, and verifier failures do not`() {
        // Genuine pre-prompt OEM refusals -> record memory.
        assertTrue(
            BackgroundInstallRefusalPolicy.shouldRecordRefusal(
                status = PackageInstaller.STATUS_FAILURE_ABORTED,
                confirmationShown = false,
                verificationRefused = false,
            ),
        )
        assertTrue(
            BackgroundInstallRefusalPolicy.shouldRecordRefusal(
                status = PackageInstaller.STATUS_FAILURE_BLOCKED,
                confirmationShown = false,
                verificationRefused = false,
            ),
        )

        // Post-prompt child decline -> must NOT record refusal memory.
        assertFalse(
            BackgroundInstallRefusalPolicy.shouldRecordRefusal(
                status = PackageInstaller.STATUS_FAILURE_ABORTED,
                confirmationShown = true,
                verificationRefused = false,
            ),
        )
        assertFalse(
            BackgroundInstallRefusalPolicy.shouldRecordRefusal(
                status = PackageInstaller.STATUS_FAILURE_BLOCKED,
                confirmationShown = true,
                verificationRefused = false,
            ),
        )

        // Post-prompt generic/storage system failures -> must NOT record refusal memory (Codex review 7673055373).
        assertFalse(
            BackgroundInstallRefusalPolicy.shouldRecordRefusal(
                status = PackageInstaller.STATUS_FAILURE,
                confirmationShown = true,
                verificationRefused = false,
            ),
        )
        assertFalse(
            BackgroundInstallRefusalPolicy.shouldRecordRefusal(
                status = PackageInstaller.STATUS_FAILURE_STORAGE,
                confirmationShown = true,
                verificationRefused = false,
            ),
        )

        // Pre-prompt recoverable storage / generic / conflict / invalid / incompatible failures -> must NOT record OEM refusal memory.
        for (recoverableStatus in listOf(
            PackageInstaller.STATUS_FAILURE,
            PackageInstaller.STATUS_FAILURE_STORAGE,
            PackageInstaller.STATUS_FAILURE_CONFLICT,
            PackageInstaller.STATUS_FAILURE_INCOMPATIBLE,
            PackageInstaller.STATUS_FAILURE_INVALID,
        )) {
            assertFalse(
                "status $recoverableStatus must stay on ordinary retry path",
                BackgroundInstallRefusalPolicy.shouldRecordRefusal(
                    status = recoverableStatus,
                    confirmationShown = false,
                    verificationRefused = false,
                ),
            )
        }

        // Play Protect / explicit package verifier refusal -> must NOT record OEM refusal memory.
        assertFalse(
            BackgroundInstallRefusalPolicy.shouldRecordRefusal(
                status = PackageInstaller.STATUS_FAILURE_BLOCKED,
                confirmationShown = false,
                verificationRefused = true,
            ),
        )
        assertFalse(
            BackgroundInstallRefusalPolicy.shouldRecordRefusal(
                status = PackageInstaller.STATUS_FAILURE_ABORTED,
                confirmationShown = false,
                verificationRefused = true,
            ),
        )

        // Pending user action and success never set refusal memory.
        assertFalse(
            BackgroundInstallRefusalPolicy.shouldRecordRefusal(
                status = PackageInstaller.STATUS_PENDING_USER_ACTION,
                confirmationShown = false,
                verificationRefused = false,
            ),
        )
        assertFalse(
            BackgroundInstallRefusalPolicy.shouldRecordRefusal(
                status = PackageInstaller.STATUS_SUCCESS,
                confirmationShown = false,
                verificationRefused = false,
            ),
        )
    }

    @Test
    fun `verification-refused state survives periodic refresh and keeps Child Home card hidden even with prior OEM refusal`() {
        val retained2033 = RetainedUpdateMetadata(versionCode = 2033L, sha256 = hash, size = 40_000_000L)

        // Earlier OEM refusal on record (hasActiveRefusal = true), followed by an explicit
        // FOREGROUND_VERIFICATION_REFUSED for build 2033: periodic refresh must preserve it
        // and the Child Home "Update ready" card MUST stay hidden for 2033.
        assertTrue(
            BackgroundInstallRefusalPolicy.shouldPreserveVerificationRefused(
                currentForegroundVersion = 2033L,
                currentForegroundAction = FullUpdateState.FOREGROUND_VERIFICATION_REFUSED,
                targetVersion = 2033L,
            ),
        )
        assertFalse(
            BackgroundInstallRefusalPolicy.shouldShowChildHomeUpdateCard(
                pendingVersion = 2033L,
                installedVersion = 1945L,
                retained = retained2033,
                retainedFileExists = true,
                foregroundVersion = 2033L,
                foregroundAction = FullUpdateState.FOREGROUND_VERIFICATION_REFUSED,
                hasActiveRefusal = true,
            ),
        )

        // A newer build (2042) is NOT blocked by 2033's verification refusal and can probe cleanly.
        assertFalse(
            BackgroundInstallRefusalPolicy.shouldPreserveVerificationRefused(
                currentForegroundVersion = 2033L,
                currentForegroundAction = FullUpdateState.FOREGROUND_VERIFICATION_REFUSED,
                targetVersion = 2042L,
            ),
        )
        // Normal FOREGROUND_RETRY does not trigger verification-refused preservation.
        assertFalse(
            BackgroundInstallRefusalPolicy.shouldPreserveVerificationRefused(
                currentForegroundVersion = 2033L,
                currentForegroundAction = FullUpdateState.FOREGROUND_RETRY,
                targetVersion = 2033L,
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
    fun `one parent alert per build holds across repeated ticks while next build notifies immediately`() {
        val claim2033 = FullUpdateResultPolicy.blockedClaimKey(pairingA, 2033L)
        assertNotNull(claim2033)
        // First time for build 2033 -> sends once.
        assertTrue(FullUpdateResultPolicy.shouldClaimBlockedForEnrollment(pairingA, 2033L, previousClaimKey = null))
        // Repeated worker tick for same build 2033 -> suppressed (0 duplicate parent alerts).
        assertFalse(FullUpdateResultPolicy.shouldClaimBlockedForEnrollment(pairingA, 2033L, previousClaimKey = claim2033))
        // Next build 2042 -> sends once for 2042 AND notifies immediately even 1 s after prior notice.
        assertTrue(FullUpdateResultPolicy.shouldClaimBlockedForEnrollment(pairingA, 2042L, previousClaimKey = claim2033))
        assertTrue(FullUpdateRetryPolicy.mayNotify(version = 2042L, now = 1_001_000L, lastVersion = 2033L, lastAt = 1_000_000L))
        // Re-paired enrollment for same build 2033 -> allowed once for new enrollment.
        assertTrue(FullUpdateResultPolicy.shouldClaimBlockedForEnrollment(pairingB, 2033L, previousClaimKey = claim2033))
    }

    @Test
    fun `Child Home Update ready card shows immediately for verified retained update and hides once installed`() {
        val retained = RetainedUpdateMetadata(versionCode = 2033L, sha256 = hash, size = 40_000_000L)
        assertTrue(
            BackgroundInstallRefusalPolicy.shouldShowChildHomeUpdateCard(
                pendingVersion = 2033L,
                installedVersion = 1945L,
                retained = retained,
                retainedFileExists = true,
                foregroundVersion = 2033L,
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
                foregroundVersion = 2033L,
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
                foregroundVersion = 2033L,
                foregroundAction = FullUpdateState.FOREGROUND_RETRY,
                hasActiveRefusal = true,
            ),
        )
    }

    @Test
    fun `all 7 locales name OSRA Kids in full_update_blocked_title verbatim`() {
        val expectedByValuesDir = mapOf(
            "values" to "OSRA Kids needs an update",
            "values-ar" to "يحتاج تطبيق أسرة للأطفال إلى تحديث",
            "values-fr" to "OSRA Kids doit être mis à jour",
            "values-tr" to "OSRA Kids’in güncellenmesi gerekiyor",
            "values-ur" to "OSRA Kids کو اپ ڈیٹ کی ضرورت ہے",
            "values-in" to "OSRA Kids perlu diperbarui",
            "values-ms" to "OSRA Kids perlu dikemas kini",
        )
        for ((dir, expected) in expectedByValuesDir) {
            val xml = sourceFile("app/src/full/res/$dir/full_update_strings.xml")
            assertTrue(
                "$dir full_update_blocked_title must match locked copy '$expected'",
                xml.contains("<string name=\"full_update_blocked_title\">$expected</string>"),
            )
        }
    }

    @Test
    fun `same-session ordinary failure never clears a verification refusal handoff`() {
        val refused = FullUpdateState.FOREGROUND_VERIFICATION_REFUSED
        // Play Protect refused 2033 earlier; a later ordinary failure for 2033 (same session) must keep it.
        assertFalse(
            BackgroundInstallRefusalPolicy.mayClearHandoffOnResult(
                outcome = FullUpdateResultPolicy.Outcome.SYSTEM_FAILURE,
                reason = FullUpdateResultPolicy.REASON_SYSTEM_BLOCKED,
                currentForegroundVersion = 2033L,
                currentForegroundAction = refused,
                targetVersion = 2033L,
            ),
        )
        assertFalse(
            BackgroundInstallRefusalPolicy.mayClearHandoffOnResult(
                outcome = FullUpdateResultPolicy.Outcome.SYSTEM_FAILURE,
                reason = null,
                currentForegroundVersion = 2033L,
                currentForegroundAction = refused,
                targetVersion = 2033L,
            ),
        )
        // A fresh verifier refusal still clears and re-records its own state.
        assertTrue(
            BackgroundInstallRefusalPolicy.mayClearHandoffOnResult(
                outcome = FullUpdateResultPolicy.Outcome.SYSTEM_FAILURE,
                reason = FullUpdateResultPolicy.REASON_VERIFICATION_REFUSED,
                currentForegroundVersion = 2033L,
                currentForegroundAction = refused,
                targetVersion = 2033L,
            ),
        )
        // Ordinary failure with a RETRY handoff, or a refusal for an older build, clears as before.
        assertTrue(
            BackgroundInstallRefusalPolicy.mayClearHandoffOnResult(
                outcome = FullUpdateResultPolicy.Outcome.SYSTEM_FAILURE,
                reason = FullUpdateResultPolicy.REASON_SYSTEM_BLOCKED,
                currentForegroundVersion = 2033L,
                currentForegroundAction = FullUpdateState.FOREGROUND_RETRY,
                targetVersion = 2033L,
            ),
        )
        assertTrue(
            BackgroundInstallRefusalPolicy.mayClearHandoffOnResult(
                outcome = FullUpdateResultPolicy.Outcome.SYSTEM_FAILURE,
                reason = FullUpdateResultPolicy.REASON_SYSTEM_BLOCKED,
                currentForegroundVersion = 2033L,
                currentForegroundAction = refused,
                targetVersion = 2042L,
            ),
        )
        // Install success and child decline clear; a confirmation prompt keeps its handoff.
        assertTrue(
            BackgroundInstallRefusalPolicy.mayClearHandoffOnResult(
                outcome = FullUpdateResultPolicy.Outcome.INSTALLED,
                reason = null,
                currentForegroundVersion = 2033L,
                currentForegroundAction = refused,
                targetVersion = 2033L,
            ),
        )
        assertTrue(
            BackgroundInstallRefusalPolicy.mayClearHandoffOnResult(
                outcome = FullUpdateResultPolicy.Outcome.DECLINED,
                reason = FullUpdateResultPolicy.REASON_ABORTED,
                currentForegroundVersion = null,
                currentForegroundAction = null,
                targetVersion = 2033L,
            ),
        )
        assertFalse(
            BackgroundInstallRefusalPolicy.mayClearHandoffOnResult(
                outcome = FullUpdateResultPolicy.Outcome.NEEDS_CONFIRMATION,
                reason = null,
                currentForegroundVersion = null,
                currentForegroundAction = null,
                targetVersion = 2033L,
            ),
        )
    }

    @Test
    fun `receiver reads the handoff before clearing and gates the clear on the preservation policy`() {
        val updater = sourceFile("app/src/full/java/com/familyshield/agent/update/FullUpdater.kt")
        val receiver = updater.substringAfter("class ResultReceiver")
            .substringBefore("FullUpdateResultPolicy.Outcome.NEEDS_CONFIRMATION -> {")
        val read = receiver.indexOf("val priorHandoff = state.foregroundUpdate()")
        val gate = receiver.indexOf("BackgroundInstallRefusalPolicy.mayClearHandoffOnResult(")
        val clear = receiver.indexOf("state.clearForegroundUpdate(sessionId)")
        assertTrue("handoff must be read before any clear", read in 0 until gate)
        assertTrue("clear must sit behind the preservation gate", gate in 0 until clear)
        assertEquals("exactly one handoff clear before the outcome branches", 1, Regex("clearForegroundUpdate\\(").findAll(receiver).count())
        val sysFailBranch = updater.substringAfter("FullUpdateResultPolicy.Outcome.SYSTEM_FAILURE -> {")
        assertFalse(
            "SYSTEM_FAILURE must use the handoff read before the clear",
            sysFailBranch.substringBefore("companion object").contains("state.foregroundUpdate()"),
        )
    }

    @Test
    fun `source wiring records pre-prompt refusal, preserves scheduled commit and verification refusal, and renders Child Home card`() {
        val updater = sourceFile("app/src/full/java/com/familyshield/agent/update/FullUpdater.kt")
        val worker = sourceFile("app/src/full/java/com/familyshield/agent/update/FullUpdateWorker.kt")
        val schedule = sourceFile("app/src/full/java/com/familyshield/agent/update/ChildUpdateSchedule.kt")
        val settings = sourceFile("app/src/main/java/com/familyshield/agent/data/AgentSettings.kt")
        val homeScreen = sourceFile("app/src/main/java/com/familyshield/agent/ui/home/ChildHomeScreen.kt")
        val pairingActivity = sourceFile("app/src/main/java/com/familyshield/agent/setup/PairingActivity.kt")

        // 1. FullUpdater clears on INSTALLED and records ONLY on pre-prompt ABORTED/BLOCKED after verifierRefused return.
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
        assertTrue(sysFailBranch.contains("BackgroundInstallRefusalPolicy.shouldRecordRefusal("))
        assertTrue(sysFailBranch.contains("BackgroundInstallRefusalPolicy.shouldPreserveVerificationRefused("))

        // 2. FullUpdateWorker auto-clears stale refusal memory, preserves FOREGROUND_VERIFICATION_REFUSED, and NEVER skips commit on refusal memory.
        val checkFn = worker.substringAfter("private fun checkAndUpdate(")
            .substringBefore("private fun refuse(")
        assertTrue(checkFn.contains("activeBackgroundInstallRefusal("))
        assertTrue(checkFn.contains("BackgroundInstallRefusalPolicy.shouldPreserveVerificationRefused("))
        assertTrue(checkFn.contains("updater.writeSession(retained, manifest)"))
        assertFalse(checkFn.contains("surfaceAlreadyRefusedUpdate"))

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
