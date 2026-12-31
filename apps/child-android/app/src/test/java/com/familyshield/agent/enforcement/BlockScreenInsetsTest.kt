package com.familyshield.agent.enforcement

import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File

/**
 * #489 (Flip4, landscape): the block screen's title was clipped under the status bar and the cutout,
 * because at targetSdk 35 the screen is drawn edge to edge and neither overlay applied the window insets.
 * Each overlay's root column must add the safe-drawing insets before its own padding; the follow-up
 * (#492 review) applies the same to the SOS and reset-code screens. The SOS screen scrolls (#2030), so its insets
 * must stay outside the scroll: inside it, the title would slide under the status bar.
 */
class BlockScreenInsetsTest {

    private val rootModifier = "Modifier.fillMaxSize().windowInsetsPadding(WindowInsets.safeDrawing).padding(32.dp)"

    @Test
    fun `the block screen's root column applies the safe-drawing insets`() {
        val text = source("enforcement/BlockActivity.kt")
        assertTrue("BlockScreen's root must pad by the insets", text.contains(rootModifier))
    }

    @Test
    fun `the lock screen's root column applies the safe-drawing insets`() {
        val text = source("commands/LockActivity.kt")
        assertTrue("OverlayScreen's root must pad by the insets", text.contains(rootModifier))
    }

    @Test
    fun `the SOS screen's root column applies the safe-drawing insets`() {
        val text = source("sos/SosActivity.kt")
        assertTrue("SosScreen's root must pad by the insets, then scroll, then add 32 dp", sosRootIsSafe(text))

        val insets = ".windowInsetsPadding(WindowInsets.safeDrawing)"
        val scroll = ".verticalScroll(rememberScrollState())"
        val screen = text.filterNot(Char::isWhitespace)
        assertFalse("no insets", sosRootIsSafe(screen.replace(insets, "")))
        assertFalse("insets inside the scroll", sosRootIsSafe(screen.replace(insets + scroll, scroll + insets)))
        assertFalse("no 32 dp", sosRootIsSafe(screen.replace("$scroll.padding(32.dp)", scroll)))
    }

    /** The first Column of SosScreen, its root, carries the whole chain in this order. */
    private fun sosRootIsSafe(source: String): Boolean =
        source.filterNot(Char::isWhitespace).substringAfter("privatefunSosScreen(").substringAfter("Column(").startsWith(
            "modifier=Modifier.fillMaxSize().windowInsetsPadding(WindowInsets.safeDrawing)" +
                ".verticalScroll(rememberScrollState()).padding(32.dp),",
        )

    @Test
    fun `the reset-code screen's root column applies the insets outside its scroll`() {
        val text = source("commands/ResetCodeActivity.kt")
        assertTrue(
            "ResetCodeScreen's root must pad by the insets before it scrolls",
            text.contains(".fillMaxSize()\n            .windowInsetsPadding(WindowInsets.safeDrawing)\n            .verticalScroll("),
        )
    }

    private fun source(path: String): String {
        var dir: File? = File(System.getProperty("user.dir")).absoluteFile
        var file: File? = null
        while (dir != null && file == null) {
            file = File(dir, "app/src/main/java/com/familyshield/agent/$path").takeIf { it.isFile }
            dir = dir.parentFile
        }
        return requireNotNull(file) { "source not found: $path" }.readText()
    }
}
