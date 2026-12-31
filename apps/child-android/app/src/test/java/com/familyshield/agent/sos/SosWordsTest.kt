package com.familyshield.agent.sos

import com.familyshield.agent.R
import com.familyshield.agent.sos.SosDeliveryProgress.Status
import java.io.File
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * #2030: what the child reads after an SOS. Staying in place can be dangerous advice, and "received" may only be
 * said once the server has confirmed it.
 *
 * Mutants: show the sent words, or the green tick, while sending or queued; put the old title back in one language;
 * write the countdown with `%1$d`, which gives ٥ in Arabic while the rest of the app shows 5.
 */
class SosWordsTest {

    @Test
    fun `sending, offline and failed never say that the alert arrived`() {
        val expected = mapOf(
            Status.SENDING to (R.string.sos_sending_title to null),
            Status.QUEUED to (R.string.sos_queued_title to R.string.sos_queued_body),
            Status.FAILED to (R.string.sos_failed_title to R.string.sos_failed_body),
        )
        for ((status, words) in expected) {
            assertEquals("$status", words, sosWordsFor(status).title to sosWordsFor(status).body)
            assertFalse("$status: no green tick", sosWordsFor(status).received)
        }
    }

    @Test
    fun `only a confirmed alert says that OSRA received it`() {
        assertEquals(R.string.sos_sent_title, sosWordsFor(Status.DELIVERED).title)
        assertEquals(R.string.sos_sent_body, sosWordsFor(Status.DELIVERED).body)
        assertTrue("green with a tick", sosWordsFor(Status.DELIVERED).received)
    }

    @Test
    fun `the English words are the agreed ones`() {
        assertEquals("Alert sent", string("values", "sos_sent_title"))
        assertEquals(
            "OSRA received the alert. Keep your phone with you. If you are in danger, go to a safe place.",
            string("values", "sos_sent_body"),
        )
        assertEquals("Not sent yet", string("values", "sos_queued_title"))
        assertEquals(
            "Your phone sends the SOS as soon as it is online. If you are in danger, go to a safe place and ask an " +
                "adult for help, or call the emergency number.",
            string("values", "sos_queued_body"),
        )
        assertEquals("Alert not sent", string("values", "sos_failed_title"))
        assertEquals(
            "Your parents may not know that you need help. If you are in danger, go to a safe place and ask an adult " +
                "for help, or call the emergency number.",
            string("values", "sos_failed_body"),
        )
    }

    /** Nobody knows of the SOS yet in either state, so both say what to do now (Ahmed, #2604). */
    @Test
    fun `not sent yet and not sent end with the same advice in each language`() {
        for (folder in FOLDERS) {
            val failed = string(folder, "sos_failed_body")
            val advice = failed.substring(failed.indexOfFirst { it == '.' || it == '۔' } + 1)
            assertTrue("$folder: $failed", advice.length > 40)
            assertTrue("$folder: $advice", string(folder, "sos_queued_body").endsWith(advice))
        }
    }

    @Test
    fun `the countdown shows the same digits as the rest of the app`() {
        for (folder in FOLDERS) {
            val countdown = string(folder, "sos_sending")
            assertTrue("$folder: $countdown", countdown.contains("%1\$s"))
            assertFalse("$folder: $countdown", countdown.contains("%1\$d"))
        }
    }

    /** "أسرة" alone also means "a family", so the bare word could read as "a family received the alert". */
    @Test
    fun `Arabic says that the OSRA app received the alert, not a family`() {
        assertTrue(string("values-ar", "sos_sent_body").startsWith("استلم تطبيق أسرة التنبيه."))
    }

    @Test
    fun `no language tells the child to stay in place, and each has the three sentences`() {
        val stay = listOf(
            "stay where", "ابق", "restez où", "tetap di", "kekal di", "yerde kal", "وہیں رہیں",
        )
        for (folder in FOLDERS) {
            val title = string(folder, "sos_sent_title")
            val body = string(folder, "sos_sent_body")
            for (words in stay) assertFalse("$folder: $title $body", "$title $body".contains(words, ignoreCase = true))
            assertEquals("$folder: $body", 3, body.count { it == '.' || it == '۔' })
            assertTrue("$folder: the title is short", title.length <= 24)
        }
    }

    private fun string(folder: String, name: String): String {
        val xml = File("src/main/res/$folder/strings.xml").takeIf { it.isFile }
            ?: File("app/src/main/res/$folder/strings.xml")
        return Regex("<string name=\"$name\">([^<]*)</string>").find(xml.readText())!!.groupValues[1]
    }

    private companion object {
        val FOLDERS = listOf("values", "values-ar", "values-fr", "values-in", "values-ms", "values-tr", "values-ur")
    }
}
