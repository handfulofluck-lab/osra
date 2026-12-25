package com.familyshield.agent.security

import com.familyshield.agent.network.ApiService
import java.io.File
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Test
import retrofit2.http.Body
import retrofit2.http.POST
import retrofit2.http.Path

/**
 * #1419 (child sender): pins the agreed wire contract against K31's API PR #1422 and verifies the
 * security wiring invariants:
 * - `GuardianAdminReceiver.onDisabled` queues ONLY in `SANCTIONED_PARENT_REMOVAL` when PIN is
 *   configured AND verified, bound to the current enrolment (`deviceId` + `enrollmentKey`).
 * - `GuardianAdminReceiver.onEnabled`, `AgentSettings.clearPairing()`, and `AgentSettings.savePairing()`
 *   clear persisted pending state and cancel queued WorkManager work.
 * - `ProtectionRemovedWorker` has no input-data fallback that could revive a cleared queue.
 *
 * Mutants:
 * - Repointing `@POST` away from `v1/devices/{id}/protection-removed` fails the route contract test.
 * - Removing `ProtectionRemovedWorker.enqueue` from `SANCTIONED_PARENT_REMOVAL`, dropping the
 *   `pinVerified` / `pinConfigured` gates, or adding enqueue to `TAMPER_ALERT` fails the receiver test.
 * - Removing `clearProtectionRemovedForRepair` / `ProtectionRemovedWorker.cancel` from
 *   `AgentSettings.clearPairing()` or re-introducing an `inputData` fallback in `ProtectionRemovedWorker`
 *   fails the lifecycle/non-revival tests.
 */
class ProtectionRemovedRouteAndWiringTest {

    private val receiverSource = sourceFile(
        "app/src/main/java/com/familyshield/agent/security/GuardianAdminReceiver.kt",
    )
    private val workerSource = sourceFile(
        "app/src/main/java/com/familyshield/agent/security/ProtectionRemovedWorker.kt",
    )
    private val settingsSource = sourceFile(
        "app/src/main/java/com/familyshield/agent/data/AgentSettings.kt",
    )

    @Test
    fun `ApiService exposes POST v1-devices-id-protection-removed matching #1422`() {
        val method = ApiService::class.java.declaredMethods
            .firstOrNull { it.name == "postProtectionRemoved" }
        assertNotNull("ApiService.postProtectionRemoved must exist for #1419", method)

        val post = method!!.getAnnotation(POST::class.java)
        assertNotNull("postProtectionRemoved must be annotated with @POST", post)
        assertEquals("v1/devices/{id}/protection-removed", post!!.value)

        val pathParam = method.parameters.firstOrNull { it.isAnnotationPresent(Path::class.java) }
        assertNotNull("postProtectionRemoved must carry @Path(\"id\")", pathParam)
        assertEquals("id", pathParam!!.getAnnotation(Path::class.java)!!.value)

        val bodyParam = method.parameters.firstOrNull { it.isAnnotationPresent(Body::class.java) }
        assertNotNull("postProtectionRemoved must carry @Body payload", bodyParam)
    }

    @Test
    fun `GuardianAdminReceiver queues protection-removed ONLY on PIN-verified SANCTIONED_PARENT_REMOVAL with enrolment key`() {
        val onDisabledBody = receiverSource
            .substringAfter("override fun onDisabled(", missingDelimiterValue = "")
            .substringBefore("companion object", missingDelimiterValue = "")
        assertTrue("onDisabled must exist", onDisabledBody.isNotEmpty())

        val sanctionedBranch = onDisabledBody
            .substringAfter("AdminDisabledOutcome.SANCTIONED_PARENT_REMOVAL ->", missingDelimiterValue = "")
            .substringBefore("AdminDisabledOutcome.TAMPER_ALERT ->", missingDelimiterValue = "")
        val tamperBranch = onDisabledBody
            .substringAfter("AdminDisabledOutcome.TAMPER_ALERT ->", missingDelimiterValue = "")

        assertTrue(
            "SANCTIONED_PARENT_REMOVAL must gate enqueue via single-snapshot 3-way PIN status and pinVerified",
            sanctionedBranch.contains("parentPinStore().resolveStatus(") &&
                sanctionedBranch.contains("isSanctionedRemovalPinVerified(context)") &&
                sanctionedBranch.contains("GuardianAdminOnDisabledCoordinator.handleSanctionedRemoval("),
        )
        assertTrue(
            "SANCTIONED_PARENT_REMOVAL must bind PendingProtectionRemoved to deviceId and enrollmentKey",
            sanctionedBranch.contains("enrollmentKeySync()") &&
                sanctionedBranch.contains("ProtectionRemovedWorker.enqueue("),
        )
        assertFalse(
            "TAMPER_ALERT must NEVER enqueue ProtectionRemovedWorker",
            tamperBranch.contains("ProtectionRemovedWorker"),
        )
    }

    @Test
    fun `GuardianAdminReceiver onEnabled clears pending state and cancels work`() {
        val onEnabledBody = receiverSource
            .substringAfter("override fun onEnabled(", missingDelimiterValue = "")
            .substringBefore("override fun onDisableRequested(", missingDelimiterValue = "")
        assertTrue("onEnabled must exist", onEnabledBody.isNotEmpty())
        assertTrue(
            "onEnabled must clear pending protection-removed state",
            onEnabledBody.contains("TamperState.clearPendingProtectionRemoved(context)"),
        )
        assertTrue(
            "onEnabled must cancel pending ProtectionRemovedWorker work",
            onEnabledBody.contains("ProtectionRemovedWorker.cancel(context)"),
        )
    }

    @Test
    fun `AgentSettings clearPairing and savePairing clear pending state and cancel work, and worker has no inputData fallback`() {
        val clearPairingBody = settingsSource
            .substringAfter("suspend fun clearPairing()", missingDelimiterValue = "")
            .substringBefore("fun baseUrlSync()", missingDelimiterValue = "")
        assertTrue("clearPairing must exist", clearPairingBody.isNotEmpty())
        assertTrue(
            "clearPairing must clear persisted protection-removed state",
            clearPairingBody.contains("TamperState.clearProtectionRemovedForRepair(context)"),
        )
        assertTrue(
            "clearPairing must cancel ProtectionRemovedWorker",
            clearPairingBody.contains("ProtectionRemovedWorker.cancel(context)"),
        )
        assertTrue(
            "clearPairing must remove KEY_ENROLLMENT_KEY",
            clearPairingBody.contains("it.remove(KEY_ENROLLMENT_KEY)"),
        )

        val savePairingBody = settingsSource
            .substringAfter("suspend fun savePairing(", missingDelimiterValue = "")
            .substringBefore("suspend fun clearPairing()", missingDelimiterValue = "")
        assertTrue(
            "savePairing must mint a fresh durable KEY_ENROLLMENT_KEY and clear stale pending work",
            savePairingBody.contains("it[KEY_ENROLLMENT_KEY] = enrollmentKey") &&
                savePairingBody.contains("TamperState.clearProtectionRemovedForRepair(context)") &&
                savePairingBody.contains("ProtectionRemovedWorker.cancel(context)"),
        )

        assertFalse(
            "ProtectionRemovedWorker must NOT read inputData to revive a cleared pending event",
            workerSource.contains("inputData") || workerSource.contains("workDataOf"),
        )
        assertTrue(
            "ProtectionRemovedWorker must wire serialized compare-and-update clear/record/observe methods",
            workerSource.contains("clearPendingProtectionRemovedIfMatches") &&
                workerSource.contains("recordProtectionRemovedSentIfMatches") &&
                workerSource.contains("recordProtectionRemovedRejectedIfMatches") &&
                workerSource.contains("markPendingProtectionRemovedObservedInactiveIfMatches") &&
                workerSource.contains("isProtectionRemovedEventDelivered") &&
                workerSource.contains("isProtectionRemovedEventRejected") &&
                workerSource.contains("fromOnDisabled = fromOnDisabled") &&
                workerSource.contains("settings.confirmProtectionRemovedPreSend("),
        )
        assertTrue(
            "savePairing must record the active enrolment key under PROTECTION_REMOVED_LOCK",
            savePairingBody.contains("TamperState.setActiveProtectionRemovedEnrollmentKey(context, enrollmentKey)"),
        )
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
