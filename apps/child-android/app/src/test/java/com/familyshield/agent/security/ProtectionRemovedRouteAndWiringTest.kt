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
 * #1419 (child sender): pins the agreed wire contract against K31's API PR #1422 (`0d154990`)
 * and verifies that `GuardianAdminReceiver.onDisabled` queues the event ONLY in the
 * `SANCTIONED_PARENT_REMOVAL` branch (never in `TAMPER_ALERT`), and cancels pending work in
 * `onEnabled`.
 *
 * Mutants:
 * - Repointing `@POST` away from `v1/devices/{id}/protection-removed` or dropping `@Path("id")`
 *   fails the route contract test.
 * - Removing `ProtectionRemovedWorker.enqueue` from `SANCTIONED_PARENT_REMOVAL` or adding it to
 *   `TAMPER_ALERT` fails the receiver wiring tests.
 */
class ProtectionRemovedRouteAndWiringTest {

    private val receiverSource = sourceFile(
        "app/src/main/java/com/familyshield/agent/security/GuardianAdminReceiver.kt",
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
    fun `GuardianAdminReceiver queues protection-removed ONLY on SANCTIONED_PARENT_REMOVAL`() {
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
            "SANCTIONED_PARENT_REMOVAL must gate enqueue on parentPinStore().isConfigured()",
            sanctionedBranch.contains("parentPinStore()") &&
                sanctionedBranch.contains(".isConfigured()") &&
                sanctionedBranch.contains("ProtectionRemovedPolicy.shouldNotifyServer(outcome, pinConfigured)"),
        )
        assertTrue(
            "SANCTIONED_PARENT_REMOVAL must persist and enqueue ProtectionRemovedWorker",
            sanctionedBranch.contains("ProtectionRemovedWorker.enqueue("),
        )
        assertFalse(
            "TAMPER_ALERT must NEVER enqueue ProtectionRemovedWorker",
            tamperBranch.contains("ProtectionRemovedWorker"),
        )
    }

    @Test
    fun `GuardianAdminReceiver onEnabled cancels any pending offline protection-removed report`() {
        val onEnabledBody = receiverSource
            .substringAfter("override fun onEnabled(", missingDelimiterValue = "")
            .substringBefore("override fun onDisableRequested(", missingDelimiterValue = "")
        assertTrue("onEnabled must exist", onEnabledBody.isNotEmpty())
        assertTrue(
            "onEnabled must clear pending protection-removed timestamp",
            onEnabledBody.contains("TamperState.setPendingProtectionRemovedAt(context, 0L)"),
        )
        assertTrue(
            "onEnabled must cancel pending ProtectionRemovedWorker work",
            onEnabledBody.contains("ProtectionRemovedWorker.cancel(context)"),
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
