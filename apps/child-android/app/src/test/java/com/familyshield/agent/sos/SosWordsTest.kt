package com.familyshield.agent.sos

import com.familyshield.agent.R
import com.familyshield.agent.sos.SosDeliveryProgress.Status
import java.io.File
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * #2030: what the child reads after an SOS. Staying in place can be dangerous advice, and "received" may only be
 * said once the server has confirmed it.
 *
 * Mutants: show the sent words while sending or queued; put the old title back in one language.
 */
class SosWordsTest {

    @Test
    fun `sending, offline and failed never say that the alert arrived`() {
        val titles = mapOf(
            Status.SENDING to R.string.sos_sending_title,
            Status.QUEUED to R.string.sos_queued_title,
            Status.FAILED to R.string.sos_failed_title,
        )
        for ((status, title) in titles) {
            assertEquals("$status", title, sosWordsFor(status).title)
            assertNull("$status", sosWordsFor(status).body)
        }
    }

    @Test
    fun `only a confirmed alert says that OSRA received it`() {
        assertEquals(R.string.sos_sent_title, sosWordsFor(Status.DELIVERED).title)
        assertEquals(R.string.sos_sent_body, sosWordsFor(Status.DELIVERED).body)
    }

    @Test
    fun `the English words are the agreed ones`() {
        assertEquals("Alert sent", string("values", "sos_sent_title"))
        assertEquals(
            "OSRA received the alert. Keep your phone with you. If you are in danger, go to a safe place.",
            string("values", "sos_sent_body"),
        )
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
        for (folder in listOf("values", "values-ar", "values-fr", "values-in", "values-ms", "values-tr", "values-ur")) {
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
}
