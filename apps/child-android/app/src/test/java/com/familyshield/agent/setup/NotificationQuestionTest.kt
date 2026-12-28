package com.familyshield.agent.setup

import com.familyshield.agent.setup.OnboardingPolicy.Grant
import java.io.File
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * #2100: notifications have their own question after their own sentence, and no answer to it stops the setup.
 *
 * Mutants:
 * - `withAnswer` returns the rows unchanged -> `the setup stops for the question once` fails, and nobody would be asked.
 * - `withAnswer` ignores `open` and always requires the row -> `Not now lets the setup go on` fails.
 * - Put POST_NOTIFICATIONS back into the location question -> `the location question asks for nothing else` fails.
 * - `needsSettingsPage` drops one of its conditions -> the row that names it fails.
 */
class NotificationQuestionTest {

    private val off = OnboardingPolicy.rows { it != Grant.NOTIFICATIONS }

    @Test
    fun `the setup stops for the question once`() {
        assertEquals(listOf(Grant.NOTIFICATIONS), OnboardingPolicy.missingRequired(NotificationQuestion.withAnswer(off, open = true)))
    }

    @Test
    fun `Not now lets the setup go on and leaves the row open as recommended`() {
        val rows = NotificationQuestion.withAnswer(off, open = false)
        assertTrue(OnboardingPolicy.canComplete(rows))
        val row = rows.single { it.grant == Grant.NOTIFICATIONS }
        assertFalse(row.granted)
        assertFalse(row.required)
    }

    @Test
    fun `it comes right after the location`() {
        val order = OnboardingPolicy.rows { false }.map { it.grant }
        assertEquals(order.indexOf(Grant.LOCATION) + 1, order.indexOf(Grant.NOTIFICATIONS))
    }

    @Test
    fun `the location question asks for nothing else`() {
        val request = pairing().substringAfter("private fun requestLocationPermission(").substringBefore("private fun startLocationServiceIfPermitted(")
        assertTrue(request.contains("ACCESS_COARSE_LOCATION"))
        assertFalse(request.contains("POST_NOTIFICATIONS"))
    }

    @Test
    fun `its own window is known to the guard`() {
        val source = pairing()
        assertTrue(source.substringAfter("private fun requestNotifications(").substringBefore("private fun openNotificationSettings(").contains("TamperState.beginOwnPermissionPrompt()"))
        assertTrue(source.substringAfter("private val notificationPermissionLauncher =").substringBefore("private fun requestNotifications(").contains("TamperState.endOwnPermissionPrompt()"))
    }

    @Test
    fun `Settings opens only when Android showed no question`() {
        fun page(granted: Boolean = false, answered: Boolean = true, before: Boolean = false, after: Boolean = false, ms: Long = 200) =
            NotificationQuestion.needsSettingsPage(granted, answered, before, after, ms)
        assertTrue(page())
        assertFalse("allowed", page(granted = true))
        assertFalse("the first question in this setup", page(answered = false))
        assertFalse("the second refusal", page(before = true))
        assertFalse("the first refusal", page(after = true))
        assertFalse("somebody went back without an answer", page(ms = 1_000))
    }

    /** Mutant: leave the time out of one of the two launches, and its answer always counts as slow. */
    @Test
    fun `both questions remember when they were asked`() {
        val source = pairing()
        for (launcher in listOf("notificationPermissionLauncher", "locationPermissionLauncher")) {
            assertTrue(
                launcher,
                source.contains("askedAndroidAtMs = android.os.SystemClock.elapsedRealtime()\n        runCatching { $launcher.launch("),
            )
        }
    }

    private fun pairing(): String {
        val path = "src/main/java/com/familyshield/agent/setup/PairingActivity.kt"
        val working = File(System.getProperty("user.dir") ?: ".").absoluteFile
        return listOf(File(working, path), File(working, "app/$path")).first { it.isFile }.readText()
    }
}
