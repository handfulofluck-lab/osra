package com.familyshield.agent.ui.disclosure

import java.io.File
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

/** #1374: only the drawing puts the e-mail address on its own line. The words of the notice stay as they are. */
class AddressLineTest {

    @Test
    fun `every language of the child notice keeps its words and gets one line for the address`() {
        val files = File("src/main/res").listFiles { dir -> dir.name == "raw" || dir.name.startsWith("raw-") }!!
            .map { File(it, "child_notice.txt") }.filter { it.exists() }
        assertEquals(7, files.size)
        for (file in files) {
            val words = file.readText()
            val line = checkNotNull(addressOnItsOwnLine(words)) { file.path }
            assertEquals(file.path, words.length, line.text.length)
            assertEquals(file.path, words.replace(Regex("\\s"), " "), line.text.replace(Regex("\\s"), " "))
            val address = line.text.substring(line.start, line.end)
            assertEquals(file.path, "support@osratech.com", address.trimEnd(',', '،'))
            assertEquals(file.path, address, line.text.lines().single { '@' in it })
        }
    }

    @Test
    fun `text without an address is left alone`() {
        assertNull(addressOnItsOwnLine("OSRA is a family safety tool. Ask your parent @ home."))
    }
}
