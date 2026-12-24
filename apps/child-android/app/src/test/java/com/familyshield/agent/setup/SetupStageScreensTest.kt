package com.familyshield.agent.setup

import com.familyshield.agent.R
import com.familyshield.agent.ui.pairing.SetupStage
import java.io.File
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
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

    /** Mutant: show the line on every make, or on none. */
    @Test
    fun `only Xiaomi phones get the second space line`() {
        for (make in listOf("Xiaomi", "Redmi", " POCO ")) {
            assertEquals(make, R.string.setup_second_space_xiaomi, OnboardingPolicy.secondSpaceNoticeRes(make))
        }
        for (make in listOf("samsung", "Google", "HUAWEI", "", null)) {
            assertNull("$make", OnboardingPolicy.secondSpaceNoticeRes(make))
        }
    }

    /** Mutant: take the line off the device admin page, or let it replace what that page says about the next screen. */
    @Test
    fun `the device admin page shows the second space line after its own text`() {
        val body = activity.substringAfter("private fun showProtectionSetup() {", "").substringBefore("\n    }")
        val own = body.indexOf("getString(R.string.setup_protect_body)")
        val space = body.indexOf("OnboardingPolicy.secondSpaceNoticeRes(Build.MANUFACTURER)")
        assertTrue("the page's own text must stay", own >= 0)
        assertTrue("the second space line must follow it", space > own)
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
        assertTrue(body.contains("ParentPin.validationReason(pin)"))
        assertTrue(body.contains("R.string.pair_pin_mismatch"))
        val refused = body.indexOf("if (reason != null) return reason")
        assertTrue(refused >= 0 && refused < body.indexOf("pinStore.set(pin)"))
    }

    private fun locate(relativeToModule: String): File {
        val working = File(System.getProperty("user.dir") ?: ".").absoluteFile
        return listOf(File(working, relativeToModule), File(working, "app/$relativeToModule"))
            .firstOrNull { it.isFile }
            ?: error("could not find $relativeToModule below ${working.path}")
    }
}
