package com.familyshield.agent.commands

import android.app.Application
import android.content.ComponentName
import android.graphics.Bitmap
import android.graphics.Canvas
import android.os.Looper
import android.os.SystemClock
import android.view.MotionEvent
import android.view.View
import android.view.ViewGroup
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.material3.Surface
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Rect
import androidx.compose.ui.node.RootForTest
import androidx.compose.ui.semantics.SemanticsActions
import androidx.compose.ui.semantics.SemanticsNode
import androidx.compose.ui.semantics.SemanticsProperties
import androidx.compose.ui.semantics.getOrNull
import androidx.compose.ui.text.TextLayoutResult
import com.familyshield.agent.R
import com.familyshield.agent.ui.theme.OsraTheme
import java.io.File
import java.util.concurrent.TimeUnit
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode

/**
 * "Call a parent", "Emergency call" and SOS stand fixed at the bottom of Lock's page. Drawn for real, on small screens,
 * with the largest text, lying on its side, in every language. `-Dosra.lockPagePictures=<folder>` also saves pictures.
 */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34], application = Application::class)
@GraphicsMode(GraphicsMode.Mode.NATIVE)
class LockPageLayoutTest {

    private val languages = listOf("en", "ar", "fr", "tr", "ur", "in", "ms")

    private val headlines = mapOf(
        LockActivity.MODE_LOCKED to (R.string.lock_locked_title to R.string.lock_locked_body),
        LockActivity.MODE_BEDTIME to (R.string.c02_reason_bedtime to R.string.c02_subtitle_bedtime),
        LockActivity.MODE_PAUSED_INTERNET to (R.string.lock_paused_internet_title to R.string.lock_paused_internet_body),
    )

    private fun everyPage(check: (language: String, mode: String) -> Unit) =
        languages.forEach { language -> headlines.keys.forEach { mode -> check(language, mode) } }

    /** Here the headline and the reason alone fill a 320 dp screen at the largest text, also without both pictures. */
    private val headlineTooLong = setOf("tr", "ur", "in", "ms")

    @Test fun `normal phone`() = everyPage { language, mode -> check("normal", "$language-w360dp-h780dp-xhdpi", 1f, mode) }

    @Test fun `small screen with the largest text`() = everyPage { language, mode -> check("small-200", "$language-w320dp-h568dp-xhdpi", 2f, mode) }

    @Test fun `lying on its side`() = everyPage { language, mode -> check("side", "$language-w640dp-h360dp-land-xhdpi", 1f, mode) }

    @Test fun `lying on its side with the largest text`() = everyPage { language, mode -> check("side-200", "$language-w640dp-h360dp-land-xhdpi", 2f, mode) }

    /** The allowed apps scroll above the three buttons, which stand exactly where they stand without them. */
    @Test fun `with always allowed apps`() = languages.forEach { language ->
        for ((qualifiers, fontScale) in listOf("w320dp-h568dp-xhdpi" to 2f, "w360dp-h780dp-xhdpi" to 1f)) {
            fun buttons(apps: Int) = check("apps-${fontScale.toInt()}", "$language-$qualifiers", fontScale, LockActivity.MODE_LOCKED, apps)
            val without = buttons(0)
            assertEquals("$language $qualifiers", without, buttons(5))
        }
    }

    /** Returns where the three buttons stand. */
    private fun check(name: String, qualifiers: String, fontScale: Float, mode: String, apps: Int = 0): List<Rect> {
        RuntimeEnvironment.setQualifiers(qualifiers)
        RuntimeEnvironment.setFontScale(fontScale)
        val app = RuntimeEnvironment.getApplication()
        shadowOf(app.packageManager).addActivityIfNotPresent(ComponentName(app, ComponentActivity::class.java))
        val controller = Robolectric.buildActivity(ComponentActivity::class.java)
        val activity = controller.get()
        activity.setTheme(android.R.style.Theme_Material_Light_NoActionBar) // as Lock's own page
        controller.create()
        val pressed = ArrayList<String>()
        activity.setContent {
            OsraTheme.OsraTheme(darkTheme = false) {
                Surface(modifier = Modifier.fillMaxSize(), color = OsraTheme.LocalOsraPalette.current.page) {
                    OverlayScreen(
                        mode = mode,
                        alwaysAllowedApps = List(apps) { AlwaysAllowedShortcut("test.app$it", "Learning app ${it + 1}") },
                        onEmergencyCall = { pressed += "emergency" },
                        onSendSos = { pressed += "sos" },
                        onCallParent = { pressed += "parent" },
                    )
                }
            }
        }
        controller.start().resume().visible()
        shadowOf(Looper.getMainLooper()).idleFor(500, TimeUnit.MILLISECONDS) // a few frames: the page has found its place
        val where = "$name $qualifiers $mode"
        val decor = activity.window.decorView
        val nodes = nodesOf((composeRoot(decor) as RootForTest).semanticsOwner.unmergedRootSemanticsNode)
        val density = activity.resources.displayMetrics.density
        val edge = if (activity.resources.configuration.screenHeightDp < 600) 16 else 32
        val page = activity.resources.displayMetrics.heightPixels - 2 * edge * density

        val picture = Bitmap.createBitmap(decor.width, decor.height, Bitmap.Config.ARGB_8888)
        decor.draw(Canvas(picture))
        System.getProperty("osra.lockPagePictures")?.takeIf { it.isNotBlank() && mode == LockActivity.MODE_LOCKED }?.let { folder ->
            File(folder).mkdirs()
            File(folder, "$name-${qualifiers.substringBefore('-')}.png").outputStream().use { picture.compress(Bitmap.CompressFormat.PNG, 100, it) }
        }

        val words = listOf(R.string.c02_call_parent, R.string.lock_emergency_call, R.string.c02_send_sos_row).map(activity::getString)
        val buttons = words.map { word ->
            val text = nodes.single { it.words() == word }
            val layout = ArrayList<TextLayoutResult>()
            text.config.getOrNull(SemanticsActions.GetTextLayoutResult)?.action?.invoke(layout)
            val drawn = layout.single()
            val cut = drawn.multiParagraph.didExceedMaxLines || drawn.multiParagraph.height > drawn.size.height + 1 ||
                (0 until drawn.lineCount).any { drawn.getLineRight(it) - drawn.getLineLeft(it) > drawn.size.width + 1 }
            assertFalse("$where: \"$word\" is cut off: ${drawn.size} ${drawn.multiParagraph.height}", cut)
            for (line in 0 until layout.single().lineCount - 1) {
                val end = layout.single().getLineEnd(line)
                assertTrue("$where: \"$word\" is broken inside a word", word[end - 1].isWhitespace() || word[end - 1] == '-')
            }
            generateSequence(text) { it.parent }.first { it.config.getOrNull(SemanticsActions.OnClick) != null }
        }
        for (button in buttons) {
            assertTrue("$where: at least 48 dp high", button.size.height >= 47.5f * density)
            assertTrue("$where: wholly on the screen", button.boundsInRoot.top >= 0 && button.boundsInRoot.bottom <= decor.height)
            assertEquals("$where: nothing of it is clipped", button.size.height.toFloat(), button.boundsInRoot.height, 1f)
            assertFalse("$where: it must not scroll", scrolls(button))
        }
        val top = buttons.minOf { it.boundsInRoot.top }
        val bottom = buttons.maxOf { it.boundsInRoot.bottom }
        assertTrue("$where: the fixed part takes ${bottom - top} of $page", bottom - top <= page / 2)
        assertTrue("$where: SOS is the lowest, never above another one", buttons.last().boundsInRoot.bottom == bottom)
        // The child reads the whole headline without scrolling.
        val headline = nodes.single { it.words() == activity.getString(headlines.getValue(mode).first) }
        val range = generateSequence(headline) { it.parent }
            .firstNotNullOf { it.config.getOrNull(SemanticsProperties.VerticalScrollAxisRange) }
        val lowest = top - 9 * density - if (range.maxValue() > 0f) 28 * density else 0f
        assertEquals("$where: all of the headline is there", headline.size.height.toFloat(), headline.boundsInRoot.height, 1f)
        assertTrue("$where: the headline ends at ${headline.boundsInRoot.bottom}, the clear part at $lowest", headline.boundsInRoot.bottom <= lowest + 1)
        // While a picture is still there, the first two lines of the reason are readable as well.
        val brand = nodes.single { it.words() == activity.getString(R.string.brand_header) }
        val picture72 = brand.boundsInRoot.top > edge * density + 40 * density
        val picture56 = headline.boundsInRoot.top - brand.boundsInRoot.bottom > 40 * density
        val reason = nodes.single { it.words() == activity.getString(headlines.getValue(mode).second) }
        val lines = ArrayList<TextLayoutResult>().also { reason.config.getOrNull(SemanticsActions.GetTextLayoutResult)?.action?.invoke(it) }.single()
        val second = reason.positionInRoot.y + lines.getLineBottom(minOf(1, lines.lineCount - 1))
        if (picture72 || picture56) assertTrue("$where: the reason's second line ends at $second, the clear part at $lowest", second <= lowest + 1)
        // With allowed apps the child sees their heading without scrolling, if the headline and the reason leave room for it.
        nodes.singleOrNull { it.words() == activity.getString(R.string.lock_always_allowed_heading) }?.let { heading ->
            val seen = heading.boundsInRoot.height >= heading.size.height - 1 && heading.boundsInRoot.bottom <= lowest + 1
            val tooLong = name == "apps-2" && qualifiers.substringBefore('-') in headlineTooLong
            assertEquals("$where: the apps' heading ${heading.boundsInRoot}, the clear part ends at $lowest", !tooLong, seen)
        }
        if (name == "normal") assertTrue("$where: both pictures stay", picture72 && picture56)
        if (name == "normal") assertEquals("$where: nothing to scroll", 0f, range.maxValue())
        val line = picture.getPixel(decor.width / 2, (top - 8.5f * density).toInt())
        val ground = picture.getPixel(2, decor.height / 2)
        assertEquals("$where: a line above the fixed part while the rest scrolls", range.maxValue() > 0f, line != ground)
        assertTrue("$where: the name stays", nodes.any { it.words() == activity.getString(R.string.brand_header) && it.boundsInRoot.height > 0 })

        val texts = nodes.mapNotNull { it.words() }
        assertEquals("$where: read out last", words, texts.takeLast(3))
        val read = listOf(headlines.getValue(mode).first, headlines.getValue(mode).second).map { texts.indexOf(activity.getString(it)) }
        assertTrue("$where: headline, then the reason, then the buttons: $read", read[0] in 0 until read[1] && read[1] < texts.size - 3)

        // The finger may slide a little.
        fun tap(x: Float, y: Float, slideX: Float = 0f, slideY: Float = 0f) {
            val at = SystemClock.uptimeMillis()
            listOf(
                MotionEvent.obtain(at, at, MotionEvent.ACTION_DOWN, x, y, 0),
                MotionEvent.obtain(at, at + 30, MotionEvent.ACTION_MOVE, x + slideX, y + slideY, 0),
                MotionEvent.obtain(at, at + 60, MotionEvent.ACTION_UP, x + slideX, y + slideY, 0),
            ).forEach { event ->
                decor.dispatchTouchEvent(event)
                event.recycle()
            }
            shadowOf(Looper.getMainLooper()).idleFor(100, TimeUnit.MILLISECONDS)
        }
        fun taps(node: SemanticsNode) = node.boundsInRoot.center.let { at ->
            tap(at.x, at.y)
            tap(at.x, at.y - 9 * density, slideY = 18 * density)
            tap(at.x, at.y, slideX = 20 * density)
            tap(at.x, at.y, slideY = 70 * density) // away from the button
        }
        fun pressedBy(what: () -> Unit) = pressed.apply { clear() }.also { what() }.toList()
        assertEquals(where, List(3) { "emergency" }, pressedBy { taps(buttons[1]) }.filter { it == "emergency" })
        assertEquals(where, List(3) { "sos" }, pressedBy { taps(buttons[2]) }.filter { it == "sos" })
        assertEquals("$where: beside every button", emptyList<String>(), pressedBy { tap(4f, 4f) })
        assertEquals(where, List(3) { "parent" }, pressedBy { taps(buttons[0]) }.filter { it == "parent" })
        controller.pause().stop().destroy()
        return buttons.map { it.boundsInRoot }
    }

    private fun scrolls(node: SemanticsNode) =
        generateSequence(node) { it.parent }.any { it.config.getOrNull(SemanticsProperties.VerticalScrollAxisRange) != null }

    private fun SemanticsNode.words() = config.getOrNull(SemanticsProperties.Text)?.joinToString("") { it.text }

    private fun nodesOf(node: SemanticsNode): List<SemanticsNode> = listOf(node) + node.children.flatMap(::nodesOf)

    private fun composeRoot(view: View): View? = when {
        view is RootForTest -> view
        view is ViewGroup -> (0 until view.childCount).firstNotNullOfOrNull { composeRoot(view.getChildAt(it)) }
        else -> null
    }
}
