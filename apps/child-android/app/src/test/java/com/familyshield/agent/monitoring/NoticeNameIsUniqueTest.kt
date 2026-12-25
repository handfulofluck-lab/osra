package com.familyshield.agent.monitoring

import java.io.File
import javax.xml.parsers.DocumentBuilderFactory
import org.junit.Assert.assertEquals
import org.junit.Test
import org.w3c.dom.Element

/**
 * osra-security#219: the name of the monitoring channel is told apart by its words, so nothing else in the app may
 * use them: no other channel, page title or button, in any of the seven languages (UI/UX ruling, 23 Dec).
 *
 * Mutant: give any other string the text of `c05_checks_title` in one language, and that language is named here.
 */
class NoticeNameIsUniqueTest {

    @Test
    fun `no other text in the app contains the name of the monitoring channel, in any language`() {
        val folders = listOf("values", "values-ar", "values-tr", "values-ur", "values-in", "values-ms", "values-fr")
        for (folder in folders) {
            val texts = listOf("main", "play", "full")
                .flatMap { File("src/$it/res/$folder").listFiles { f -> f.extension == "xml" }.orEmpty().toList() }
                .flatMap(::texts)
            val name = plain(texts.single { it.first == NAME_KEY }.second)
            assertEquals(
                "$folder: the channel name is used again",
                emptyList<String>(),
                texts.filter { it.first != NAME_KEY && plain(it.second).contains(name) }.map { it.first },
            )
        }
    }

    /** Every `<string>` and every plural or array `<item>`, as key and text. */
    private fun texts(file: File): List<Pair<String, String>> {
        val doc = DocumentBuilderFactory.newInstance().newDocumentBuilder().parse(file)
        return listOf("string", "item").flatMap { tag ->
            val nodes = doc.getElementsByTagName(tag)
            (0 until nodes.length).map { nodes.item(it) as Element }.map { e ->
                e.getAttribute("name").ifEmpty { (e.parentNode as Element).getAttribute("name") } to e.textContent
            }
        }
    }

    private fun plain(text: String) = text.replace("\\'", "'").replace("’", "'").trim().trimEnd('?').lowercase()

    private companion object {
        const val NAME_KEY = "c05_checks_title"
    }
}
