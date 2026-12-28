package com.familyshield.agent

import java.io.File
import javax.xml.parsers.DocumentBuilderFactory
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import org.w3c.dom.Element

/**
 * Karim, 28 Nov 2026: English screens never show the Arabic word «أسرة»; English says OSRA.
 * Mutant this catches: putting `· أسرة` back on any English string (for example `lock_paused_body`, or the
 * setup brand line `brand_header`).
 */
class EnglishStringsHaveNoArabicTest {

    private fun strings(path: String): Map<String, String> {
        val file = generateSequence(File(System.getProperty("user.dir")).absoluteFile) { it.parentFile }
            .map { File(it, "src/main/res/$path") }
            .firstOrNull { it.isFile }
            ?: error("could not find $path from ${System.getProperty("user.dir")}")
        val nodes = DocumentBuilderFactory.newInstance().newDocumentBuilder().parse(file).getElementsByTagName("string")
        return (0 until nodes.length).map { nodes.item(it) as Element }.associate { it.getAttribute("name") to it.textContent }
    }

    @Test
    fun `English strings carry no Arabic letters except the Arabic brand name itself`() {
        // app_name_ar is the Arabic brand name as data; no English screen prints it after 28 Nov.
        val allowed = setOf("app_name_ar")
        val arabic = Regex("[؀-ۿ]")
        val offenders = strings("values/strings.xml")
            .filter { (key, value) -> key !in allowed && arabic.containsMatchIn(value) }
            .map { "${it.key}: ${it.value}" }
        assertTrue("English strings with Arabic letters: $offenders", offenders.isEmpty())
    }

    @Test
    fun `the setup brand line is OSRA in English and keeps the Arabic name in Arabic`() {
        assertEquals("OSRA", strings("values/strings.xml")["brand_header"])
        assertEquals("OSRA · أسرة", strings("values-ar/strings.xml")["brand_header"])
    }
}
