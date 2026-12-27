package com.familyshield.agent

import java.io.File
import java.util.Locale
import javax.xml.parsers.DocumentBuilderFactory
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import org.w3c.dom.Element

/**
 * #442: Google Play lets neither a monitoring app nor its listing point to a version outside the store.
 * `src/main` is compiled into the Play app, so no text in it, in any language, may name one.
 * Mutant this catches: putting "The sideloaded Full build adds …" back into `onboarding_capture_screen_only`.
 */
class StoreStringsNameNoOtherVersionTest {

    private val otherVersion = listOf(
        "sideload", "full build", "full version", "kids full",
        "version complète", "installée manuellement",
        "versi penuh", "binaan penuh", "dipasang langsung", "dipasang terus",
        "tam sürüm", "doğrudan yüklenen",
        "full ورژن", "سائیڈ لوڈ",
        "النسخة الكاملة",
    )

    private fun namesOtherVersion(text: String): Boolean =
        otherVersion.any { text.lowercase(Locale.ROOT).contains(it) }

    private fun resourceFiles(): List<File> {
        val main = generateSequence(File(System.getProperty("user.dir")).absoluteFile) { it.parentFile }
            .map { File(it, "src/main/res") }
            .firstOrNull { it.isDirectory }
            ?: error("could not find src/main/res from ${System.getProperty("user.dir")}")
        return listOf(main, File(main.parentFile.parentFile, "play/res"))
            .filter { it.isDirectory }
            .flatMap { res -> res.walkTopDown().filter { it.isFile && it.extension == "xml" && it.parentFile.name.startsWith("values") } }
    }

    @Test
    fun `no text of the store app names a version outside the store`() {
        val files = resourceFiles()
        val languages = files.map { it.parentFile.name }.toSet()
        listOf("values", "values-ar", "values-fr", "values-in", "values-ms", "values-tr", "values-ur").forEach {
            assertTrue("no texts read from $it", it in languages)
        }
        val found = files.flatMap { file ->
            val nodes = DocumentBuilderFactory.newInstance().newDocumentBuilder().parse(file).getElementsByTagName("string")
            (0 until nodes.length).map { nodes.item(it) as Element }
                .filter { namesOtherVersion(it.textContent) }
                .map { "${file.parentFile.name}/${it.getAttribute("name")}" }
        }
        assertEquals("texts that point to another version", emptyList<String>(), found)
    }

    @Test
    fun `the check recognises the earlier sentence in every language`() {
        listOf(
            "The sideloaded Full build adds notification capture.",
            "La version complète installée manuellement ajoute la capture des notifications.",
            "Versi Penuh yang dipasang langsung menambahkan pengambilan notifikasi.",
            "Binaan Penuh yang dipasang terus menambah rakaman pemberitahuan.",
            "Doğrudan yüklenen Tam sürüm bildirim yakalamayı da ekler.",
            "سائیڈ لوڈ کردہ Full ورژن میں اطلاعات چیک کرنے کی سہولت بھی شامل ہے۔",
            "النسخة الكاملة من تطبيق أسرة للأطفال تضيف قراءة الإشعارات.",
        ).forEach { assertTrue(it, namesOtherVersion(it)) }
    }
}
