package com.familyshield.agent.enforcement

import java.io.File
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * #1094/#1095: the parent distinguishes an access request from an automatic blocked attempt by metadata,
 * not by inferring intent from the body. Mutants: omit `appName` from either alert, add `requestType` to
 * the automatic alert, change its request value, or drop an existing field pinned below.
 */
class BlockActivityAlertMetadataTest {

    private val activity = sourceFile("app/src/main/java/com/familyshield/agent/enforcement/BlockActivity.kt")

    @Test
    fun `automatic blocked attempt names the app without becoming an access request`() {
        val alert = activity.substringAfter("private fun reportBlockedAttempt(")
            .substringBefore("private fun requestAccess(")
        val metadata = alert.metadata()

        assertTrue(alert.contains("category = \"app_blocked\""))
        assertTrue(alert.contains("body = \"Your child tried to open a blocked app.\""))
        assertTrue(metadata.contains("\"packageId\" to pkg"))
        assertTrue(metadata.contains("\"reason\" to reason"))
        assertTrue(metadata.contains("\"appName\" to appLabelSnapshot"))
        assertFalse("ordinary blocked attempts must remain non-actionable", alert.contains("requestType"))
        assertFalse("ordinary blocked attempts must not acquire request identity", alert.contains("requestId"))
    }

    @Test
    fun `access request names the app and carries the access request marker`() {
        val alert = activity.substringAfter("private fun requestAccess(")
            .substringBefore("companion object")
        val metadata = alert.metadata()

        assertTrue(alert.contains("category = \"app_blocked\""))
        assertTrue(alert.contains("body = BlockExplainPolicy.accessRequestBody(appLabelSnapshot, pkg)"))
        assertTrue(metadata.contains("\"packageId\" to pkg"))
        assertTrue(metadata.contains("\"reason\" to reason"))
        assertTrue(metadata.contains("\"appName\" to appLabelSnapshot"))
        assertTrue(metadata.contains("\"requestType\" to \"access\""))
    }

    @Test
    fun `the request's stored text names the app and never a package id`() {
        // Mutants: put the package id back, or drop the check for a label that is only the package id.
        val id = "com.sec.android.gallery3d"
        assertEquals("Child requested access to Gallery", BlockExplainPolicy.accessRequestBody(" Gallery ", id))
        for (label in listOf("", "  ", id)) {
            assertEquals("Child requested access to an app", BlockExplainPolicy.accessRequestBody(label, id))
        }
    }

    @Test
    fun `legacy access path allocates one retry-safe UUID before IO and sends it as requestId`() {
        // Mutant: omit requestId, generate it inside Dispatchers.IO, bypass beginAccessSend, or generate a second ID.
        val request = activity.substringAfter("private fun requestAccess(")
            .substringBefore("private fun sendChildRequest(")
        val generated = request.indexOf("UUID.randomUUID().toString()")
        val launch = request.indexOf("scope.launch")

        assertTrue("request UUID must be generated before scope.launch", generated >= 0 && launch > generated)
        assertEquals(1, Regex("UUID\\.randomUUID\\(\\)\\.toString\\(\\)").findAll(request).count())
        assertTrue(request.contains("requestTracker.beginAccessSend("))
        assertTrue(request.contains("val requestId = attempt.requestId"))
        assertTrue(request.metadata().contains("\"requestId\" to requestId"))
    }

    @Test
    fun `C02 access path allocates one retry-safe UUID before IO and only access metadata receives it`() {
        // Mutant: attach the UUID to requestType=time, move generation into IO, bypass beginAccessSend, or send payload.metadata unchanged.
        val request = activity.substringAfter("private fun sendChildRequest(")
            .substringBefore("private fun openStillOpenTarget(")
        val generated = request.indexOf("UUID.randomUUID().toString()")
        val launch = request.indexOf("scope.launch")

        assertTrue("request UUID must be generated before scope.launch", generated >= 0 && launch > generated)
        assertEquals(1, Regex("UUID\\.randomUUID\\(\\)\\.toString\\(\\)").findAll(request).count())
        assertTrue(request.contains("payload.metadata[\"requestType\"] == \"access\""))
        assertTrue(request.contains("requestTracker.beginAccessSend("))
        assertTrue(request.contains("\"requestId\" to attempt.requestId"))
        assertTrue(request.contains("metadata = requestMetadata"))
    }

    @Test
    fun `each producer snapshots the app label before launching IO work`() {
        val automatic = activity.substringAfter("private fun reportBlockedAttempt(")
            .substringBefore("private fun requestAccess(")
        val request = activity.substringAfter("private fun requestAccess(")
            .substringBefore("companion object")

        listOf(automatic, request).forEach { producer ->
            val snapshot = producer.indexOf("val appLabelSnapshot = appLabel")
            val launch = producer.indexOf("scope.launch")
            assertTrue("label snapshot must precede scope.launch", snapshot >= 0 && launch > snapshot)
            assertTrue(producer.contains("\"appName\" to appLabelSnapshot"))
            assertFalse("AlertDto must not read mutable appLabel inside Dispatchers.IO",
                producer.contains("\"appName\" to appLabel)") ||
                    producer.contains("\"appName\" to appLabel,"))
        }
    }

    @Test
    fun `onCreate and onNewIntent recheck launch action before reporting a blocked attempt`() {
        // Mutant: invoking reportBlockedAttempt directly before evaluateLaunchAction() or omitting
        // FINISH_SILENTLY -> finish() causes a self-finishing relaunch to emit false app_blocked alerts.
        val onCreateBody = activity.substringAfter("override fun onCreate(")
            .substringBefore("setContent {")
        val onNewIntentBody = activity.substringAfter("override fun onNewIntent(")
            .substringBefore("private fun applyIntent(")

        listOf("onCreate" to onCreateBody, "onNewIntent" to onNewIntentBody).forEach { (name, body) ->
            val recheck = body.indexOf("when (evaluateLaunchAction())")
            val report = body.indexOf("reportBlockedAttempt(")
            assertTrue("$name must evaluateLaunchAction before reportBlockedAttempt", recheck >= 0 && report > recheck)
            assertTrue("$name must finish silently on FINISH_SILENTLY",
                body.contains("BlockRecheckPolicy.LaunchAction.FINISH_SILENTLY"))
            assertTrue("$name must gate reportBlockedAttempt on KEEP_AND_REPORT",
                body.contains("BlockRecheckPolicy.LaunchAction.KEEP_AND_REPORT"))
        }
    }

    private fun String.metadata(): String = substringAfter("metadata = mapOf(").substringBefore(")")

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
