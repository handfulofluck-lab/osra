package com.familyshield.agent.setup

import com.familyshield.agent.ui.pairing.setupTitleScale
import java.io.File
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/** At large text a long word in a setup page's title was split in the middle ("Digandingka|n"). */
class SetupTitleTest {

    @Test
    fun `a title whose longest word fits keeps its size`() {
        assertEquals(1f, setupTitleScale(200f) { 200f * it }, 0f)
    }

    /** Mutant: return 1 whatever the width, and the word is split again. */
    @Test
    fun `a title gets only as small as its longest word needs`() {
        assertEquals(0.9f, setupTitleScale(200f) { 220f * it }, 0f)
    }

    /** Mutant: divide the widths. From Android 14 a smaller size shrinks by less than its share. */
    @Test
    fun `the word is measured again at every size`() {
        assertEquals(0.8f, setupTitleScale(200f) { 220f - 100f * (1f - it) }, 0f)
    }

    @Test
    fun `a title never gets smaller than 60 percent`() {
        assertEquals(0.6f, setupTitleScale(200f) { 2000f * it }, 0f)
    }

    /** Mutant: draw one of the titles with a plain Text again. */
    @Test
    fun `every setup page draws its title this way`() {
        val expected = mapOf("OnboardingWelcomeAndStepsScreen.kt" to 7, "SetupStageScreens.kt" to 1)
        for ((name, count) in expected) {
            val source = locate("src/main/java/com/familyshield/agent/ui/pairing/$name").readText()
            assertEquals(name, count, Regex("""\bSetupTitle\(\s*text = (copy\.)?title,""").findAll(source).count())
            assertFalse(name, Regex("""(?<!Setup)\bText\(\s*text = (copy\.)?title,""").containsMatchIn(source))
        }
    }

    /** Mutant: put the heading on the box around the text, and a screen reader hears two separate things. */
    @Test
    fun `the heading mark stays on the words`() {
        val source = locate("src/main/java/com/familyshield/agent/ui/pairing/SetupTitle.kt").readText()
        assertTrue(source.contains("modifier = modifier.fillMaxWidth(),"))
    }

    private fun locate(relativeToModule: String): File {
        val working = File(System.getProperty("user.dir") ?: ".").absoluteFile
        return listOf(File(working, relativeToModule), File(working, "app/$relativeToModule"))
            .firstOrNull { it.isFile }
            ?: error("could not find $relativeToModule below ${working.path}")
    }
}
