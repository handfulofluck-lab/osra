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
 * Mutants: show the sent words while sending or queued; put the old title back in one language; say "no internet" to a
 * child who has it.
 */
class SosWordsTest {

    @Test
    fun `with a network the child reads sending during the quick tries, then that OSRA does not answer`() {
        for (status in listOf(Status.SENDING, Status.QUEUED)) {
            assertWords(R.string.sos_sending_title, null, status, internet = true, quickTries = true)
            assertWords(R.string.sos_queued_title, R.string.sos_no_answer_body, status, internet = true, quickTries = false)
        }
    }

    @Test
    fun `without a network the child reads that as soon as the SOS is saved`() {
        assertWords(R.string.sos_sending_title, null, Status.SENDING, internet = false, quickTries = true)
        for (quickTries in listOf(true, false)) {
            assertWords(R.string.sos_queued_title, R.string.sos_no_internet_body, Status.QUEUED, internet = false, quickTries)
        }
    }

    @Test
    fun `sent and failed do not depend on the network`() {
        for (internet in listOf(true, false)) for (quickTries in listOf(true, false)) {
            assertWords(R.string.sos_sent_title, R.string.sos_sent_body, Status.DELIVERED, internet, quickTries)
            assertWords(R.string.sos_failed_title, R.string.sos_failed_body, Status.FAILED, internet, quickTries)
            assertWords(R.string.sos_failed_title, R.string.sos_expired_body, Status.EXPIRED, internet, quickTries)
        }
    }

    private fun assertWords(title: Int, body: Int?, status: Status, internet: Boolean, quickTries: Boolean) {
        val words = sosWordsFor(status, internet, quickTries)
        assertEquals("$status internet=$internet quickTries=$quickTries", listOf(title, body), listOf(words.title, words.body))
    }

    @Test
    fun `the English words are the agreed ones`() {
        assertEquals("Alert sent", string("values", "sos_sent_title"))
        assertEquals(
            "OSRA received the alert. Keep your phone with you. If you are in danger, go to a safe place.",
            string("values", "sos_sent_body"),
        )
        val danger = " If you are in danger, go to a safe place and ask an adult for help, or call the emergency number."
        assertEquals("Not sent yet", string("values", "sos_queued_title"))
        assertEquals(
            "Your phone has no internet. The alert is sent when it is back.$danger",
            string("values", "sos_no_internet_body"),
        )
        assertEquals(
            "OSRA can\\'t be reached right now. Your phone keeps trying.$danger",
            string("values", "sos_no_answer_body"),
        )
        assertEquals("Alert not sent", string("values", "sos_failed_title"))
        assertEquals("Your parents may not know that you need help.$danger", string("values", "sos_failed_body"))
        assertEquals(
            "Your phone had no internet for too long. If you still need help, press SOS again or call the emergency number.",
            string("values", "sos_expired_body"),
        )
    }

    /** "أسرة" alone also means "a family", so the bare word could read as "a family received the alert". */
    @Test
    fun `Arabic says that the OSRA app received the alert, not a family`() {
        assertTrue(string("values-ar", "sos_sent_body").startsWith("استلم تطبيق أسرة التنبيه."))
    }

    /** The person holding the phone may be the one the child fears. */
    @Test
    fun `the notification does not mention an SOS, and its words stay off the locked screen`() {
        assertEquals("Please open the app", string("values", "sos_not_sent_open_app"))
        val notice = source("SosNotSentNotice.kt").substringAfter("private fun notify(")
        assertEquals(
            listOf("notification_channel_commands", "app_name", "sos_not_sent_open_app"),
            Regex("R\\.string\\.(\\w+)").findAll(notice).map { it.groupValues[1] }.toList(),
        )
        assertFalse(source("SosNotSentActivity.kt").contains("SHOW_WHEN_LOCKED", ignoreCase = true))
        assertTrue("no screenshot", source("SosNotSentActivity.kt").contains("addFlags(WindowManager.LayoutParams.FLAG_SECURE)"))
        val entry = file("AndroidManifest.xml").substringAfter("\".sos.SosNotSentActivity\"").substringBefore("/>")
        assertFalse(entry, entry.contains("showWhenLocked"))
        assertTrue(entry, entry.contains("android:exported=\"false\""))
        assertTrue("not in the recent apps", entry.contains("android:excludeFromRecents=\"true\""))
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
            for (name in listOf("sos_no_internet_body", "sos_no_answer_body")) {
                val text = string(folder, name)
                assertEquals("$folder: $text", 3, text.count { it == '.' || it == '۔' })
            }
        }
    }

    private fun string(folder: String, name: String): String {
        return Regex("<string name=\"$name\">([^<]*)</string>").find(file("res/$folder/strings.xml"))!!.groupValues[1]
    }

    private fun source(name: String): String = file("java/com/familyshield/agent/sos/$name")

    private fun file(path: String): String =
        (File("src/main/$path").takeIf { it.isFile } ?: File("app/src/main/$path")).readText()
}
