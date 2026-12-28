package com.familyshield.agent.setup

import com.familyshield.agent.ui.pairing.SetupStage
import java.io.File
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/** The last stage of setup: the PIN page and the device admin pages must scroll and use OSRA's own look. */
class SetupStageScreensTest {

    private val activity by lazy { locate("src/main/java/com/familyshield/agent/setup/PairingActivity.kt").readText() }
    private val screens by lazy { locate("src/main/java/com/familyshield/agent/ui/pairing/SetupStageScreens.kt").readText() }

    @Test
    fun `the child's phone shows stages 3 and 4 of the same four as the parent app`() {
        assertEquals(4, SetupStage.TOTAL)
        assertEquals(3, SetupStage.CHILD_PHONE.number)
        assertEquals(4, SetupStage.FINISH.number)
    }

    /** Mutant: draw any of the three pages with the old `replaceWith { addView(...) }`, which cannot scroll. */
    @Test
    fun `the PIN, device admin and stale Knox pages use the scrolling frame`() {
        for (name in listOf("showSetPin", "showProtectionSetup", "showStaleKnoxAdmin")) {
            val body = activity.substringAfter("private fun $name() {", "").substringBefore("\n    }")
            assertTrue("$name must draw with Compose", body.contains("replaceWithCompose {"))
            assertFalse("$name must not use the old fixed views", body.contains("addView("))
        }
        val frame = screens.substringAfter("private fun SetupFinishPage(", "").substringBefore("\n}")
        assertTrue(frame.contains(".verticalScroll(rememberScrollState())"))
        assertTrue("the buttons must be inside the scrolling page", frame.indexOf("content = actions") > frame.indexOf(".verticalScroll("))
    }

    /** Mutant: keep the PIN in `rememberSaveable`, which writes it into the activity's saved state. */
    @Test
    fun `the typed PIN is hidden and never put into saved state`() {
        assertFalse(screens.contains("rememberSaveable {"))
        assertTrue(screens.contains("visualTransformation = PasswordVisualTransformation()"))
    }

    /** Mutant: save before checking, or drop one of the checks. */
    @Test
    fun `a refused PIN is never saved`() {
        val body = activity.substringAfter("private fun saveNewPin(", "").substringBefore("\n    }")
        assertTrue(body.contains("ParentPin.validationReason(p)"))
        assertTrue(body.contains("R.string.pair_pin_mismatch"))
        val refused = body.indexOf("if (reason != null) return reason")
        assertTrue(refused >= 0 && refused < body.indexOf("pinStore.set(p, settings.deviceIdSync())"))
        // Mutant: go on when the phone could not store the PIN.
        val notStored = body.indexOf("if (!saved) return getString(R.string.pairing_secure_store_failed)")
        assertTrue(notStored >= 0 && notStored < body.indexOf("showProtectionSetup()"))
    }

    /** Mutant: draw it for a grant with a page of OSRA's own in between, and "On the next page" is wrong. */
    @Test
    fun `the drawing of the switch is only for a grant whose Settings page comes next`() {
        val condition = activity.substringAfter("nextPageSwitch = if (").substringBefore(") {")
        val drawn = OnboardingPolicy.Grant.values().filter { "Grant.${it.name}" in condition }
        assertEquals(listOf(OnboardingPolicy.Grant.OVERLAY), drawn)
        assertTrue(drawn.all { DisclosureTopic.forGrant(it) == null })
    }

    private fun locate(relativeToModule: String): File {
        val working = File(System.getProperty("user.dir") ?: ".").absoluteFile
        return listOf(File(working, relativeToModule), File(working, "app/$relativeToModule"))
            .firstOrNull { it.isFile }
            ?: error("could not find $relativeToModule below ${working.path}")
    }
}
