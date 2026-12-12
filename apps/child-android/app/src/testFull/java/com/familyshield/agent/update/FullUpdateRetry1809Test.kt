package com.familyshield.agent.update

import android.content.pm.PackageInstaller
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class FullUpdateRetry1809Test {
    private val hash = "a".repeat(64)
    private val previous = 1_000_000L

    @Test fun `a retained update retries before the six hour notice interval`() {
        // Mutant: reuse the six-hour prompt threshold for install attempts.
        assertTrue(FullUpdateRetryPolicy.mayInstall(1945, previous + 900_000, 1945, previous, false))
        assertFalse(FullUpdateRetryPolicy.mayInstall(1945, previous + 899_999, 1945, previous, false))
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
}
