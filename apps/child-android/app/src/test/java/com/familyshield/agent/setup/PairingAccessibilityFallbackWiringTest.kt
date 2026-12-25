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
    // #442: Accessibility opens from openAfterAgreement, once the disclosure was agreed to.
    private val triggerGrantBody = source
        .substringAfter("private fun openAfterAgreement")
        .substringBefore("private fun addGrantRow")

    @Test
    fun `accessibility grants use the fallback launcher and selector`() {
        assertTrue(triggerGrantBody.contains("grants.fixIntent(OnboardingPolicy.Grant.ACCESSIBILITY)?.let(::launchAccessibilitySettings)"))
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

    @Test
    fun `status screen Open accessibility settings button uses the shared fallback launcher (#1578)`() {
        val statusButtonBlock = source
            .substringAfter("R.string.status_open_accessibility")
            .substringBefore("val rows = currentOnboardingRows()")
        assertTrue(
            "status screen button must show the disclosure, whose Agree delegates to launchAccessibilitySettings",
            statusButtonBlock.contains("requestDisclosure(DisclosureTopic.ACCESSIBILITY)"),
        )
        assertTrue(
            "status screen button must not swallow failures with bare runCatching startActivity",
            !statusButtonBlock.contains("runCatching { startActivity("),
        )
        assertTrue(
            "GrantChecks must forward Build.MANUFACTURER and Build.BRAND to chooseAction",
            locate("src/main/java/com/familyshield/agent/setup/GrantChecks.kt").readText()
                .let { it.contains("manufacturer = Build.MANUFACTURER") && it.contains("brand = Build.BRAND") },
        )
    }

    private fun locate(relativeToModule: String): File {
        val working = File(System.getProperty("user.dir") ?: ".").absoluteFile
        return listOf(File(working, relativeToModule), File(working, "app/$relativeToModule"))
            .firstOrNull { it.isFile }
            ?: error("could not find $relativeToModule below ${working.path}")
    }
}
