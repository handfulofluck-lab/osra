package com.familyshield.agent

import java.io.File
import javax.xml.parsers.DocumentBuilderFactory
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import org.w3c.dom.Element

/**
 * No text of the store edition names the other edition or an install from outside the store (#442). `src/full` is not
 * read here, because the store edition does not contain it.
 *
 * Mutant: put "The sideloaded Full build adds call and SMS capture." or one of its old translations back into any
 * language, and that text is named here.
 */
class StoreEditionNamesNoOtherEditionTest {

    private val otherEdition = Regex(
        listOf(
            """\bfull\b""", "side-?load", "سائیڈ لوڈ", "النسخة الكاملة", "version complète", "installée manuellement",
            "versi penuh", "binaan penuh", "dipasang (langsung|terus)", "tam sürüm", "doğrudan yüklenen",
        ).joinToString("|"),
        RegexOption.IGNORE_CASE,
    )

    private fun texts(): List<Pair<String, String>> {
        val app = listOf(File("."), File("app")).first { File(it, "src/main/res").isDirectory }
        return listOf("src/main/res", "src/play/res").map { File(app, it) }.filter { it.isDirectory }
            .flatMap { res -> res.listFiles().orEmpty().filter { it.name.startsWith("values") } }
            .flatMap { dir -> dir.listFiles().orEmpty().filter { it.extension == "xml" } }
            .flatMap { file ->
                val doc = DocumentBuilderFactory.newInstance().newDocumentBuilder().parse(file)
                listOf("string", "item").flatMap { tag ->
                    val nodes = doc.getElementsByTagName(tag)
                    (0 until nodes.length).map { nodes.item(it) as Element }.map { element ->
                        val name = element.getAttribute("name").ifEmpty { (element.parentNode as Element).getAttribute("name") }
                        "${file.parentFile.name}/$name" to element.textContent
                    }
                }
            }
    }

    @Test
    fun `no text in any language names the other edition`() {
        val texts = texts()
        assertTrue("texts of seven languages", texts.map { it.first.substringBefore('/') }.toSet().size >= 7)
        assertEquals(emptyList<String>(), texts.filter { otherEdition.containsMatchIn(it.second) }.map { "${it.first}: ${it.second}" })
    }

    @Test
    fun `the old lines would be found`() {
        listOf(
            "The sideloaded Full build adds call and SMS capture.",
            "النسخة الكاملة من تطبيق أسرة للأطفال تضيف قراءة الإشعارات.",
            "La version complète installée manuellement ajoute la capture des notifications.",
            "Versi Penuh yang dipasang langsung menambahkan pengambilan notifikasi.",
            "Binaan Penuh yang dipasang terus menambah rakaman pemberitahuan.",
            "Doğrudan yüklenen Tam sürüm bildirim yakalamayı da ekler.",
            "سائیڈ لوڈ کردہ Full ورژن میں اطلاعات چیک کرنے کی سہولت بھی شامل ہے۔",
        ).forEach { assertTrue(it, otherEdition.containsMatchIn(it)) }
    }
}
