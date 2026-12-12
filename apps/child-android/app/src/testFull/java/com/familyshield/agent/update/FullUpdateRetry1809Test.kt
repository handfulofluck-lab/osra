package com.familyshield.agent.update

import android.content.pm.PackageInstaller
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.File
import java.security.MessageDigest

class FullUpdateRetry1809Test {
    private val hash = "a".repeat(64)
    private val previous = 1_000_000L

    @get:Rule val temporary = TemporaryFolder()

    @Test fun `a retained update retries before the six hour notice interval`() {
        // Mutant: reuse the six-hour prompt threshold for install attempts.
        assertTrue(FullUpdateRetryPolicy.mayInstall(1945, previous + 900_000, 1945, previous, false))
        assertFalse(FullUpdateRetryPolicy.mayInstall(1945, previous + 899_999, 1945, previous, false))
        assertFalse(FullUpdateRetryPolicy.mayNotify(1945, previous + 900_000, 1945, previous))
        assertTrue(FullUpdateRetryPolicy.mayNotify(1945, previous + 21_600_000, 1945, previous))
    }

    @Test fun `another check cannot replace an outstanding installer session`() {
        // Mutant: ignore outstandingSession and commit a second session on unlock.
        assertFalse(FullUpdateRetryPolicy.mayInstall(1946, previous + 3_600_000, 1945, previous, true))
        assertTrue(FullUpdateRetryPolicy.mayInstall(1946, previous + 1, 1945, previous, false))
    }

    @Test fun `automatic retry requires the retained tuple to match the verified manifest exactly`() {
        // Mutant: matching only the version admits an old digest at the same version.
        val retained = RetainedUpdateMetadata(1945, hash, 1024)
        assertTrue(FullUpdateRetryPolicy.matchesRetained(retained, 1945, hash.uppercase(), 1024))
        assertFalse(FullUpdateRetryPolicy.matchesRetained(retained, 1945, "b".repeat(64), 1024))
        assertFalse(FullUpdateRetryPolicy.matchesRetained(retained, 1945, hash, 1025))
        assertFalse(FullUpdateRetryPolicy.matchesRetained(retained, 1946, hash, 1024))
        assertFalse(FullUpdateRetryPolicy.matchesRetained(null, 1945, hash, 1024))
    }

    @Test fun `app-wide and channel blocks independently suppress notices`() {
        // Mutant: test only the app-grant state and claim a blocked channel posted.
        assertTrue(FullUpdateRetryPolicy.canPostNotice(true, false))
        assertFalse(FullUpdateRetryPolicy.canPostNotice(false, false))
        assertFalse(FullUpdateRetryPolicy.canPostNotice(true, true))
    }

    @Test fun `only a definite verifier result overrides a prompted install classification`() {
        // Mutant: treat every STATUS_FAILURE_BLOCKED as a verifier failure, or blame the user
        // for a definite verifier rejection that arrived after a confirmation callback.
        assertTrue(FullUpdateResultPolicy.verifierRefused("INSTALL_FAILED_VERIFICATION_FAILURE: Install not allowed"))
        assertFalse(FullUpdateResultPolicy.verifierRefused("INSTALL_FAILED_ABORTED: Permission denied"))
        assertFalse(FullUpdateResultPolicy.verifierRefused(null))
        val blocked = FullUpdateResultPolicy.classify(
            PackageInstaller.STATUS_FAILURE_INVALID, confirmationShown = true, verificationRefused = true,
        )
        assertEquals(FullUpdateResultPolicy.Outcome.SYSTEM_FAILURE, blocked.outcome)
        assertEquals(FullUpdateResultPolicy.REASON_VERIFICATION_REFUSED, blocked.reason)
        val generic = FullUpdateResultPolicy.classify(PackageInstaller.STATUS_FAILURE_BLOCKED)
        assertEquals(FullUpdateResultPolicy.Outcome.SYSTEM_FAILURE, generic.outcome)
        assertEquals(null, generic.reason)
    }

    @Test fun `an old inactive uncommitted session can be replaced but active and committed sessions survive`() {
        // Mutant: expire the session using age alone, including an installer confirmation already in progress.
        val stale = previous + 300_000
        assertTrue(FullUpdateRetryPolicy.isAbandonedSession(false, false, previous, stale))
        assertFalse(FullUpdateRetryPolicy.isAbandonedSession(false, true, previous, stale))
        assertFalse(FullUpdateRetryPolicy.isAbandonedSession(true, false, previous, stale))
        assertFalse(FullUpdateRetryPolicy.isAbandonedSession(false, false, previous, stale - 1))
    }

    @Test fun `stale callback cannot replace the current foreground handoff`() {
        // Mutant: allow a superseded failure or pending-confirmation callback to set the next handoff.
        assertFalse(FullUpdateRetryPolicy.isCurrentResult(false, 20, 21))
        assertTrue(FullUpdateRetryPolicy.isCurrentResult(false, 21, 21))
        assertTrue(FullUpdateRetryPolicy.isCurrentResult(true, 20, 21))
        val receiver = updateSource("FullUpdater").substringAfter("class ResultReceiver")
        val currentResult = receiver.indexOf("FullUpdateRetryPolicy.isCurrentResult(")
        val firstHandoff = receiver.indexOf("state.recordForegroundUpdate(")
        assertTrue(currentResult in 0 until firstHandoff)
    }

    @Test fun `retry uses verified retained bytes after the install delay even while its notice is throttled`() {
        // Mutant: couple the worker retry to the notice clock or bypass the archive verification.
        val worker = updateSource("FullUpdateWorker").substringAfter("private fun checkAndUpdate(")
        val currentManifest = worker.indexOf("policy.verifyManifest(")
        val retryGate = worker.indexOf("store.mayInstall(")
        val retainedVerification = worker.indexOf("updater.findVerifiedRetained(")
        val commitRetained = worker.indexOf("updater.writeSession(retained, manifest)")
        assertTrue(currentManifest in 0 until retryGate && retryGate < retainedVerification && retainedVerification < commitRetained)
        assertFalse(worker.substring(retryGate, commitRetained).contains("mayShowInstallNotice"))
        val retryAt = previous + 900_000
        assertTrue(FullUpdateRetryPolicy.mayInstall(1945, retryAt, 1945, previous, false))
        assertFalse(FullUpdateRetryPolicy.mayNotify(1945, retryAt, 1945, previous))
    }

    @Test fun `a same-size tampered retained file fails the bytes check before installer staging`() {
        // Mutant: assume that a matching size means retained bytes are unchanged.
        val archive = temporary.newFile("retained.apk")
        archive.writeText("one-test-archive")
        val digest = MessageDigest.getInstance("SHA-256").digest(archive.readBytes())
        val expected = RetainedUpdateMetadata(1945, digest.joinToString("") { "%02x".format(it) }, archive.length())
        assertTrue(FullUpdateRetryPolicy.matchesRetainedBytes(archive, expected))
        archive.writeText("two-test-archive")
        assertEquals(expected.size, archive.length())
        assertFalse(FullUpdateRetryPolicy.matchesRetainedBytes(archive, expected))
        val updater = updateSource("FullUpdater")
        val retained = updater.substringAfter("fun findVerifiedRetained(").substringBefore("fun writeSession(")
        val verifier = updater.substringAfter("private fun verifyRetainedArchive(")
        assertTrue(retained.contains("verifyRetainedArchive(context, retained,"))
        val bytesCheck = verifier.indexOf("FullUpdateRetryPolicy.matchesRetainedBytes(")
        val signerCheck = verifier.indexOf("trustsSignerForPackage(")
        assertTrue(bytesCheck in 0 until signerCheck)
    }

    private fun updateSource(name: String): String {
        val relative = "app/src/full/java/com/familyshield/agent/update/$name.kt"
        return listOf(File(relative), File("../$relative")).first(File::isFile).readText()
    }
}
