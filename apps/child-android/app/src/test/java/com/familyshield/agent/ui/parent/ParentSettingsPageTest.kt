package com.familyshield.agent.ui.parent

import java.io.File
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/** What a family finds behind the parent PIN, and after "Remove protection". */
class ParentSettingsPageTest {
    private val activity = source("java/com/familyshield/agent/setup/PairingActivity.kt")
    private val settingsPage = body("private fun showParentSettings(")

    @Test
    fun `the page shows no id and no address`() {
        // Mutants: put the child id, the device id or the server address back on the page.
        val status = body("private fun showStatus() {") + settingsPage + body("private fun protectionLines(") + body("private fun webFilterLine(")
        for (value in listOf("childId", "deviceId", "baseUrl", "status_identity")) {
            assertFalse(value, status.contains(value))
        }
        for (folder in LANGUAGES) assertFalse(folder, strings(folder).contains("status_identity"))
    }

    @Test
    fun `accessibility settings are offered only while the permission is missing`() {
        val action = settingsPage.substringAfter("getString(R.string.status_open_accessibility)").take(140)
        assertTrue(action.contains(".takeUnless { grants.isGranted(OnboardingPolicy.Grant.ACCESSIBILITY) }"))
        val line = source("java/com/familyshield/agent/ui/parent/ParentSettingsScreen.kt").substringAfter("private fun StateLine(")
        assertTrue(line.substringBefore("OutlinedButton(").contains("if (line.actionLabel != null) {"))
    }

    @Test
    fun `the page never says protection is off while Android still has the device admin`() {
        // Mutants: drop the check, or draw the page before it.
        val page = body("private fun showProtectionOff(")
        val check = page.indexOf("if (deviceAdmin.isAdminActive()) {")
        val home = page.indexOf("finishGuidedSetupAndShowStatus()")
        val drawn = page.indexOf("ProtectionOffScreen(")
        assertTrue(check in 0 until home && home < page.indexOf("return") && page.indexOf("return") < drawn)
        assertEquals("only after Remove protection and when that page is drawn again", 2, Regex("(?<!fun )showProtectionOff\\(\\)").findAll(activity).count())
    }

    @Test
    fun `the wait for Android ends as soon as the device admin is gone`() {
        val wait = body("private fun askToRemoveProtection(").substringAfter("for (check in 1..ADMIN_REMOVAL_CHECKS) {")
        assertTrue(wait.indexOf("delay(ADMIN_REMOVAL_CHECK_MS)") in 0 until wait.indexOf("if (!deviceAdmin.isAdminActive()) break"))
    }

    @Test
    fun `Back opens parent settings from the visit and nowhere else`() {
        assertTrue(activity.contains("BackAction.TO_PARENT_SETTINGS -> backToParentSettings()"))
        assertTrue(activity.contains("if (legacyStatusVisible) backToParentSettings() else finishGuidedSetupAndShowStatus()"))
        assertEquals(2, Regex("(?<!fun )backToParentSettings\\(\\)").findAll(activity).count())
    }

    @Test
    fun `the new words are in every language`() {
        for (folder in LANGUAGES) for (key in listOf("title", "body", "uninstall", "turn_on")) {
            assertEquals("$folder $key", 1, Regex("name=\"protection_off_$key\">[^<]+<").findAll(strings(folder)).count())
        }
    }

    private fun body(signature: String): String {
        assertTrue("missing $signature", activity.contains(signature))
        return activity.substringAfter(signature).substringBefore("\n    }\n")
    }

    private fun strings(folder: String) = source("res/$folder/strings.xml")

    private fun source(path: String): String =
        listOf("src/main/$path", "app/src/main/$path", "apps/child-android/app/src/main/$path").map(::File).first { it.exists() }.readText()

    private companion object {
        val LANGUAGES = listOf("values") + listOf("ar", "fr", "in", "ms", "tr", "ur").map { "values-$it" }
    }
}
