package com.familyshield.agent.security

import android.content.Intent
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Typeface
import android.os.Looper
import android.view.View
import android.view.ViewGroup
import android.view.WindowManager
import android.widget.Button
import android.widget.EditText
import android.widget.ImageView
import android.widget.TextView
import androidx.compose.ui.graphics.toArgb
import androidx.core.graphics.Insets
import androidx.core.view.ViewCompat
import androidx.core.view.WindowInsetsCompat
import com.familyshield.agent.FamilyShieldApp
import com.familyshield.agent.R
import com.familyshield.agent.ui.theme.OsraTheme
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode
import java.util.Locale

/**
 * The parent PIN page in the design file's look (UI/UX Bureau, 31 Dec 2026), on the real page, drawn.
 *
 * Mutants: a fixed dark or light page; capitals back; "Go back" filled; muted words on a switched-off Continue made
 * faint; the hint without its own direction; the mark kept while the keyboard is up; FLAG_SECURE dropped.
 */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34], application = FamilyShieldApp::class)
@GraphicsMode(GraphicsMode.Mode.NATIVE)
class GuardPageLookTest {

    private fun open(language: String = "en", dark: Boolean = false, status: ParentPinStatus = ParentPinStatus.SET, check: (TamperGuardActivity) -> Unit) {
        val before = Locale.getDefault()
        try {
            RuntimeEnvironment.setQualifiers("$language-w360dp-h780dp-${if (dark) "night" else "notnight"}-xhdpi")
            Locale.setDefault(Locale(language))
            val intent = Intent().putExtra(TamperGuardActivity.EXTRA_REASON, TamperGuardActivity.REASON_PARENT_SETTINGS)
            val controller = Robolectric.buildActivity(TamperGuardActivity::class.java, intent)
            val page = controller.get()
            page.setTheme(android.R.style.Theme_Material_NoActionBar)
            controller.create().start().resume().visible()
            // There is no key store here, so the page can't read a PIN; the state it shows is set by hand.
            @Suppress("UNCHECKED_CAST")
            val show = TamperGuardActivity::class.java.getDeclaredField("syncGateModeRef")
                .apply { isAccessible = true }.get(page) as (ParentPinStatus) -> Unit
            show(status)
            shadowOf(Looper.getMainLooper()).idle()
            check(page)
            controller.pause().stop().destroy()
        } finally {
            Locale.setDefault(before)
        }
    }

    private fun views(view: View): List<View> =
        listOf(view) + if (view is ViewGroup) (0 until view.childCount).flatMap { views(view.getChildAt(it)) } else emptyList()

    private inline fun <reified T : View> TamperGuardActivity.shown(): List<T> =
        views(window.decorView).filterIsInstance<T>().filter { it.isShown }

    private fun TamperGuardActivity.button(label: Int): Button = shown<Button>().single { it.text.toString() == getString(label) }

    private fun draw(page: TamperGuardActivity): Bitmap = page.window.decorView.let { root ->
        Bitmap.createBitmap(root.width, root.height, Bitmap.Config.ARGB_8888).also { root.draw(Canvas(it)) }
    }

    /** The colour a button is filled with, read beside its words. */
    private fun ground(page: TamperGuardActivity, button: Button): Int {
        val at = IntArray(2).also(button::getLocationInWindow)
        return draw(page).getPixel(at[0] + 24, at[1] + button.height / 2)
    }

    @Test
    fun `the page is light or dark with the phone`() {
        for (dark in listOf(false, true)) open(dark = dark) { page ->
            val colour = OsraTheme.paletteFor(dark).page.toArgb()
            assertEquals("dark=$dark", colour, draw(page).getPixel(4, 4))
            assertEquals("the cover over the page underneath", colour, GuardPageLook.pageColor(page.resources.configuration))
        }
    }

    @Test
    fun `the main action is filled, the others are outlined, and no button shouts`() {
        val outlined = mapOf(
            ParentPinStatus.SET to listOf(R.string.pin_gate_back),
            ParentPinStatus.UNVERIFIABLE to listOf(R.string.c01_call_parent, R.string.lock_emergency_call, R.string.pin_gate_back),
        )
        for (dark in listOf(false, true)) for ((status, others) in outlined) open(dark = dark, status = status) { page ->
            val palette = OsraTheme.paletteFor(dark)
            val main = page.button(if (status == ParentPinStatus.SET) R.string.pin_gate_continue else R.string.sos_retry)
            if (status == ParentPinStatus.SET) {
                assertFalse("nothing typed", main.isEnabled)
                val off = ground(page, main)
                assertNotEquals("Go back must not look like a switched-off Continue", off, ground(page, page.button(R.string.pin_gate_back)))
                assertTrue("a switched-off Continue can be read", GuardPalette.contrastRatio(main.currentTextColor, off) >= GuardPalette.MIN_BODY_CONTRAST)
                page.shown<EditText>().single().setText("0".repeat(ParentPin.MIN_LENGTH))
                assertTrue(main.isEnabled)
            }
            assertEquals("filled", palette.primary.toArgb(), ground(page, main))
            for (label in others) assertEquals("outlined", palette.raised.toArgb(), ground(page, page.button(label)))
            assertEquals("no other button", others.size + 1, page.shown<Button>().size)
            for (button in page.shown<Button>()) {
                assertFalse("${button.text} in capitals", button.isAllCaps)
                val ratio = GuardPalette.contrastRatio(button.currentTextColor, ground(page, button))
                assertTrue("${button.text}: $ratio", ratio >= GuardPalette.MIN_BODY_CONTRAST)
            }
        }
    }

    @Test
    fun `every line can be read on the page`() {
        for (dark in listOf(false, true)) for (status in listOf(ParentPinStatus.SET, ParentPinStatus.UNVERIFIABLE)) open(dark = dark, status = status) { page ->
            val ground = OsraTheme.paletteFor(dark).page.toArgb()
            for (line in page.shown<TextView>().filter { it !is Button && it !is EditText }) {
                val ratio = GuardPalette.contrastRatio(line.currentTextColor, ground)
                assertTrue("${line.text}: $ratio", ratio >= GuardPalette.MIN_BODY_CONTRAST)
            }
            for (field in page.shown<EditText>()) {
                val ratio = GuardPalette.contrastRatio(field.currentHintTextColor, OsraTheme.paletteFor(dark).card.toArgb())
                assertTrue("hint: $ratio", ratio >= GuardPalette.MIN_BODY_CONTRAST)
            }
        }
    }

    @Test
    fun `the hint keeps its own direction and font, and the digits stay hidden`() {
        for (language in listOf("en", "fr", "in", "ms", "tr", "ar", "ur")) open(language) { page ->
            val field = page.shown<EditText>().single()
            val words = page.getString(R.string.pin_gate_hint)
            val rightToLeft = language in listOf("ar", "ur")
            assertEquals(language, if (rightToLeft) "\u200E\u202B$words\u202C\u200E" else words, field.hint.toString())
            assertEquals("not the typewriter font", Typeface.DEFAULT, field.typeface)
            field.setText("0000")
            assertEquals("\u2022\u2022\u2022\u2022", field.transformationMethod.getTransformation(field.text, field).toString())
        }
    }

    @Test
    fun `the mark stands above the title and makes room for the keyboard`() = open { page ->
        val mark = page.shown<ImageView>().single()
        assertEquals("decoration only", View.IMPORTANT_FOR_ACCESSIBILITY_NO, mark.importantForAccessibility)
        val column = mark.parent as ViewGroup
        assertEquals(0, column.indexOfChild(mark))
        fun keyboard(up: Boolean) {
            val insets = WindowInsetsCompat.Builder()
                .setInsets(WindowInsetsCompat.Type.ime(), Insets.of(0, 0, 0, if (up) 600 else 0))
                .setVisible(WindowInsetsCompat.Type.ime(), up)
                .build()
            ViewCompat.dispatchApplyWindowInsets(column, insets)
        }
        keyboard(up = true)
        assertEquals(View.GONE, mark.visibility)
        keyboard(up = false)
        assertEquals(View.VISIBLE, mark.visibility)
    }

    @Test
    fun `with the keyboard up the whole Continue button is in view, also with large text`() {
        // Mutants: no scrolling; scrolling past the PIN box.
        for (language in listOf("en", "ar", "fr")) {
            RuntimeEnvironment.setFontScale(2f)
            try {
                open(language) { page ->
                    val button = page.button(R.string.pin_gate_continue)
                    val field = page.shown<EditText>().single()
                    val column = button.parent as ViewGroup
                    val scroll = column.parent as View
                    val keyboard = scroll.height * 2 / 5
                    val insets = WindowInsetsCompat.Builder()
                        .setInsets(WindowInsetsCompat.Type.ime(), Insets.of(0, 0, 0, keyboard))
                        .setVisible(WindowInsetsCompat.Type.ime(), true)
                        .build()
                    ViewCompat.dispatchApplyWindowInsets(column, insets)
                    shadowOf(Looper.getMainLooper()).idle()
                    println("KB $language h=${scroll.height} kb=$keyboard y=${scroll.scrollY} field=${field.top} btn=${button.bottom}")
                    assertTrue("$language: the PIN box is in view", field.top >= scroll.scrollY)
                    assertTrue("$language: Continue is whole", button.bottom - scroll.scrollY <= scroll.height - keyboard)
                }
            } finally {
                RuntimeEnvironment.setFontScale(1f)
            }
        }
        assertEquals("nothing to do", 0, GuardPageLook.scrollAboveKeyboard(0, fieldTop = 300, buttonBottom = 500, visibleHeight = 600))
        assertEquals("the PIN box stays", 300, GuardPageLook.scrollAboveKeyboard(0, fieldTop = 300, buttonBottom = 900, visibleHeight = 400))
        assertEquals("never back up", 250, GuardPageLook.scrollAboveKeyboard(250, fieldTop = 300, buttonBottom = 500, visibleHeight = 400))
    }

    @Test
    fun `screenshots of the page stay forbidden`() = open { page ->
        assertNotEquals(0, page.window.attributes.flags and WindowManager.LayoutParams.FLAG_SECURE)
    }
}
