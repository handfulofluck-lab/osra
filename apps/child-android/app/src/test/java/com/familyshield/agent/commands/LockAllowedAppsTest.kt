package com.familyshield.agent.commands

import android.app.Application
import android.content.ComponentName
import android.graphics.Bitmap
import android.graphics.Canvas
import android.os.Looper
import android.view.View
import android.view.ViewGroup
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.material3.Surface
import androidx.compose.ui.Modifier
import androidx.compose.ui.node.RootForTest
import androidx.compose.ui.semantics.SemanticsActions
import androidx.compose.ui.semantics.SemanticsNode
import androidx.compose.ui.semantics.SemanticsProperties
import androidx.compose.ui.semantics.getOrNull
import androidx.compose.ui.text.TextLayoutResult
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
 * The names of the allowed apps on Lock's page stay whole, also with the largest text. Drawn for real.
 * `-Dosra.lockPagePictures=<folder>` also saves pictures.
 */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34], application = Application::class)
@GraphicsMode(GraphicsMode.Mode.NATIVE)
class LockAllowedAppsTest {
    private val names = mapOf(
        "en" to listOf("Calculator", "Camera", "Messages", "Google Maps", "Khan Academy"),
        "ar" to listOf("الآلة الحاسبة", "الكاميرا", "الرسائل", "خرائط Google", "الملاحظات"),
        "fr" to listOf("Calculatrice", "Appareil photo", "Enregistreur vocal", "Traduction", "Paramètres"),
        "ms" to listOf("Kalkulator", "Pengesahan", "Perakam Suara", "Terjemahan", "Kesihatan Digital"),
    )
    private val screens = listOf("w320dp-h568dp-xhdpi", "w360dp-h780dp-xhdpi", "w411dp-h891dp-xxhdpi", "w640dp-h360dp-land-xhdpi")

    @Test fun `every name stands whole in its tile`() {
        for ((language, apps) in names) for (screen in screens) for (fontScale in listOf(1f, 1.3f, 1.5f, 2f)) check(language, screen, fontScale, apps)
    }

    @Test fun `three in a row at normal size, fewer with large text on a small screen`() {
        assertEquals(3, check("en", "w360dp-h780dp-xhdpi", 1f, names.getValue("en")))
        assertEquals(2, check("en", "w320dp-h568dp-xhdpi", 1.5f, names.getValue("en")))
        assertEquals("Calculator needs a whole row", 1, check("en", "w320dp-h568dp-xhdpi", 2f, names.getValue("en")))
    }

    @Test fun `one in a row when two still break a name`() {
        assertEquals(1, check("fr", "w320dp-h568dp-xhdpi", 2f, listOf("Enregistrements", "Notes")))
    }

    @Test fun `the grid takes the most columns whose tiles hold every name`() {
        fun grid(needs: Int, width: Int = 296) = LockAllowedAppsGrid.of(width, gap = 12, widest = 184) { it >= needs }
        assertEquals(LockAllowedAppsGrid(3, 90), grid(80))
        assertEquals(LockAllowedAppsGrid(2, 142), grid(91))
        assertEquals(LockAllowedAppsGrid(1, 184), grid(143))
        assertEquals("nothing is wide enough: the whole row", LockAllowedAppsGrid(1, 296), grid(500))
        assertEquals("a wide screen", LockAllowedAppsGrid(3, 184), grid(150, width = 576))
    }

    /** Returns how many tiles share the first row. */
    private fun check(language: String, screen: String, fontScale: Float, apps: List<String>): Int {
        RuntimeEnvironment.setQualifiers("$language-$screen")
        RuntimeEnvironment.setFontScale(fontScale)
        val app = RuntimeEnvironment.getApplication()
        shadowOf(app.packageManager).addActivityIfNotPresent(ComponentName(app, ComponentActivity::class.java))
        val controller = Robolectric.buildActivity(ComponentActivity::class.java)
        val activity = controller.get()
        activity.setTheme(android.R.style.Theme_Material_Light_NoActionBar)
        controller.create()
        val opened = ArrayList<String>()
        activity.setContent {
            OsraTheme.OsraTheme(darkTheme = false) {
                Surface(modifier = Modifier.fillMaxSize(), color = OsraTheme.LocalOsraPalette.current.page) {
                    OverlayScreen(LockActivity.MODE_LOCKED, apps.map { AlwaysAllowedShortcut("test.$it", it) }, { opened += it })
                }
            }
        }
        controller.start().resume().visible()
        shadowOf(Looper.getMainLooper()).let { looper -> repeat(30) { looper.idleFor(16, TimeUnit.MILLISECONDS) } }
        val where = "$language $screen $fontScale"
        val decor = activity.window.decorView
        val nodes = nodesOf((composeRoot(decor) as RootForTest).semanticsOwner.unmergedRootSemanticsNode)
        val tiles = apps.map { name ->
            val text = nodes.single { it.words() == name }
            val drawn = ArrayList<TextLayoutResult>().also { text.config.getOrNull(SemanticsActions.GetTextLayoutResult)?.action?.invoke(it) }.single()
            assertFalse("$where: \"$name\" is cut off", drawn.didOverflowHeight || (0 until drawn.lineCount).any(drawn::isLineEllipsized))
            for (line in 0 until drawn.lineCount - 1) {
                assertTrue("$where: \"$name\" is broken inside a word", name[drawn.getLineEnd(line) - 1].isWhitespace())
            }
            generateSequence(text) { it.parent }.first { it.config.getOrNull(SemanticsActions.OnClick) != null }
        }
        assertEquals("$where: all tiles are equally wide", 1, tiles.map { it.size.width }.toSet().size)
        for (tile in tiles) {
            assertTrue("$where: inside the page", tile.positionInRoot.x >= 0 && tile.positionInRoot.x + tile.size.width <= decor.width)
            tile.config.getOrNull(SemanticsActions.OnClick)?.action?.invoke()
        }
        assertEquals("$where: each opens its own app", apps.map { "test.$it" }, opened)
        System.getProperty("osra.lockPagePictures")?.takeIf { it.isNotBlank() }?.let { folder ->
            nodes.firstNotNullOf { it.config.getOrNull(SemanticsActions.ScrollBy) }.action?.invoke(0f, tiles[0].positionInRoot.y - decor.height / 4)
            repeat(200) { shadowOf(Looper.getMainLooper()).idleFor(16, TimeUnit.MILLISECONDS) }
            val picture = Bitmap.createBitmap(decor.width, decor.height, Bitmap.Config.ARGB_8888)
            decor.draw(Canvas(picture))
            File(folder).mkdirs()
            File(folder, "$language-${screen.substringBefore('-')}-$fontScale.png").outputStream().use { picture.compress(Bitmap.CompressFormat.PNG, 100, it) }
        }
        val inFirstRow = tiles.count { it.positionInRoot.y == tiles[0].positionInRoot.y }
        controller.pause().stop().destroy()
        return inFirstRow
    }

    private fun SemanticsNode.words() = config.getOrNull(SemanticsProperties.Text)?.joinToString("") { it.text }

    private fun nodesOf(node: SemanticsNode): List<SemanticsNode> = listOf(node) + node.children.flatMap(::nodesOf)

    private fun composeRoot(view: View): View? = when {
        view is RootForTest -> view
        view is ViewGroup -> (0 until view.childCount).firstNotNullOfOrNull { composeRoot(view.getChildAt(it)) }
        else -> null
    }
}
