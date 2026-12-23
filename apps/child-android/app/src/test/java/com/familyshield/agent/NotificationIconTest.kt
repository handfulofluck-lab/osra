package com.familyshield.agent

import java.io.File
import javax.xml.parsers.DocumentBuilderFactory
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import org.w3c.dom.Element

/**
 * #442, ADR-0021 decision 4: every notification carries OSRA's own single-colour icon.
 *
 * Mutants: put `android.R.drawable.ic_dialog_info` back on one notification, or build a new one without
 * `setSmallIcon` -> [every notification uses the OSRA icon] fails. Give the dot its own colour in
 * `ic_stat_osra.xml` -> [the icon is one opaque colour and the brand mark] fails.
 */
class NotificationIconTest {

    @Test
    fun `every notification uses the OSRA icon`() {
        val sources = listOf("src/main", "src/full", "src/play")
            .flatMap { locate(it).walkTopDown().toList() }.filter { it.extension == "kt" }
        val builders = Regex("(?:Notification|NotificationCompat)\\.Builder\\(")
        val icons = Regex("setSmallIcon\\(([^)]*)\\)")
        var built = 0
        for (file in sources) {
            val text = file.readText()
            val count = builders.findAll(text).count()
            built += count
            assertEquals(
                "${file.name}: one OSRA icon for each notification it builds",
                List(count) { "R.drawable.ic_stat_osra" },
                icons.findAll(text).map { it.groupValues[1].trim() }.toList(),
            )
        }
        assertTrue("the search found the notifications", built >= 10)
    }

    @Test
    fun `the icon is one opaque colour and the brand mark`() {
        val icon = paths("ic_stat_osra.xml")
        val colours = icon.flatMap { path ->
            listOf("android:strokeColor", "android:fillColor").map(path::getAttribute).filter { it.isNotEmpty() }
        }
        assertEquals(setOf("#FFFFFFFF"), colours.toSet())
        assertEquals(
            "same shapes as the app icon",
            paths("ic_app_foreground.xml").map { it.getAttribute("android:pathData") },
            icon.map { it.getAttribute("android:pathData") },
        )
    }

    private fun paths(name: String): List<Element> {
        val nodes = DocumentBuilderFactory.newInstance().newDocumentBuilder()
            .parse(locate("src/main/res/drawable/$name")).getElementsByTagName("path")
        return (0 until nodes.length).map { nodes.item(it) as Element }
    }

    private fun locate(path: String): File =
        listOf(File(path), File("app/$path"), File("apps/child-android/app/$path")).first { it.exists() }
}
