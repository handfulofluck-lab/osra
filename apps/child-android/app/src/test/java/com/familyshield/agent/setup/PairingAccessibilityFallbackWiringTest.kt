package com.familyshield.agent.setup

import java.io.File
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * #1421 wiring guard. Mutants: restore the generic swallowed `runCatching`; always supply a general fallback so
 * a failed general launch runs twice; remove the success guard around the Toast; or drop either failure log.
 */
class PairingAccessibilityFallbackWiringTest {
    private val source = locate("src/main/java/com/familyshield/agent/setup/PairingActivity.kt").readText()
    private val triggerGrantBody = source
        .substringAfter("private fun triggerGrant")
        .substringBefore("private fun addGrantRow")

    @Test
    fun `accessibility grants use the fallback launcher and selector`() {
        assertTrue(triggerGrantBody.contains("if (g == OnboardingPolicy.Grant.ACCESSIBILITY)"))
        assertTrue(triggerGrantBody.contains("AccessibilitySettingsIntent.launchWithFallback("))
        assertTrue(triggerGrantBody.contains("fallback = AccessibilitySettingsIntent.fallbackAction("))
    }

    @Test
    fun `toast and both failure logs are guarded inside triggerGrant`() {
        assertTrue(triggerGrantBody.contains("if (!outcome.launched)"))
        assertTrue(triggerGrantBody.contains("outcome.primaryFailure?.let"))
        assertTrue(triggerGrantBody.contains("outcome.fallbackFailure?.let"))
        assertTrue(triggerGrantBody.contains("primary accessibility settings launch failed"))
        assertTrue(triggerGrantBody.contains("general accessibility settings launch failed"))
    }

    @Test
    fun `a total settings failure has visible English and Arabic guidance`() {
        assertTrue(triggerGrantBody.contains("R.string.setup_accessibility_settings_unavailable"))
        listOf("values/strings.xml", "values-ar/strings.xml").forEach { file ->
            assertTrue(file, locate("src/main/res/$file").readText().contains("name=\"setup_accessibility_settings_unavailable\""))
        }
    }

    private fun locate(relativeToModule: String): File {
        val working = File(System.getProperty("user.dir") ?: ".").absoluteFile
        return listOf(File(working, relativeToModule), File(working, "app/$relativeToModule"))
            .firstOrNull { it.isFile }
            ?: error("could not find $relativeToModule below ${working.path}")
    }
}
