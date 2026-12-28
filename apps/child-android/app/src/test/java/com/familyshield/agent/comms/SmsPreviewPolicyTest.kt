package com.familyshield.agent.comms

import com.familyshield.agent.data.db.CommsEventEntity
import java.io.File
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/** The kept beginning of a text message never carries a code, a number, an address or a link. All texts are made up. */
class SmsPreviewPolicyTest {

    private fun assertPreview(expected: String, raw: String) = assertEquals(expected, SmsPreviewPolicy.preview(raw))

    @Test
    fun `an ordinary text stays as it is`() {
        val text = "See you at 5 or 10:30, bring 2 balls and the 3rd bag. 10am is fine too!"
        assertPreview(text, text)
        assertPreview("أراك الساعة ٥ عند الباب", "أراك الساعة ٥ عند الباب")
        assertPreview("", "")
    }

    @Test
    fun `long numbers phone numbers and email addresses are hidden`() {
        assertPreview("Your code is [num].", "Your code is 482913.")
        assertPreview("Call [phone] now", "Call +10 000 000 250 now")
        assertPreview("write to [email] please", "write to kid.test+1@example.com please")
        assertPreview("[num] is yours", "G-482913 is yours")
    }

    // Mutant: count only digits that stand together -> each half stays.
    @Test
    fun `a code in pieces is hidden`() {
        assertPreview("code [num] ok", "code 123 456 ok")
        assertPreview("code [num] ok", "code 12-34-56 ok")
        assertPreview("code [num] ok", "code 1 2 3 4 ok")
        assertPreview("code [num] ok", "code 123\u200B456 ok")
        assertPreview("code [num] ok", "code 123\u00A0\u2013\u00A0456 ok")
        assertPreview("code [num] ok", "code 12:34:56 ok")
    }

    // Mutant: digits as [0-9] -> Arabic and Urdu codes stay.
    @Test
    fun `Arabic and Urdu digits are hidden`() {
        assertPreview("رمز التحقق [num]", "رمز التحقق ٤٨٢٩١٣")
        assertPreview("رمز التحقق [num]", "رمز التحقق ٤٨٢ ٩١٣")
        assertPreview("آپ کا کوڈ [num] ہے", "آپ کا کوڈ ۴۸۲۹۱۳ ہے")
    }

    // Mutant: leave out hideMixedCodes -> the letters and single digits stay.
    @Test
    fun `a code with letters is hidden`() {
        assertPreview("Use [num] to sign in", "Use X7K9QP to sign in")
        assertPreview("Use [num] to sign in", "Use a1b2c3 to sign in")
        assertPreview("Use [num] to sign in", "Use X7K-9QP to sign in")
        assertPreview("Use [num] to sign in", "Use X7K 9QP to sign in")
        assertPreview("Your code is [num]", "Your code is KXQRTP")
    }

    // Mutants: keep the path; keep the user name; skip links without https.
    @Test
    fun `a link leaves as the name of its site`() {
        assertPreview("Reset: bank.example", "Reset: https://bank.example/reset?token=abcdefgh")
        assertPreview("Reset: bank.example now", "Reset: HTTPS://bank.example:8443/r/abcdefgh#x now")
        assertPreview("Go to bank.example", "Go to https://someone:secret@bank.example/in")
        assertPreview("Go to www.bank.example now", "Go to www.bank.example/reset/abcdefgh now")
        assertPreview("Open [num] now", "Open myapp://login/abcdefgh now")
    }

    // Mutant: cut first and replace afterwards -> "123" of the code is left at the end.
    @Test
    fun `secrets are replaced before the text is cut`() {
        val start = "a".repeat(116) + " "
        assertEquals(start, SmsPreviewPolicy.preview(start + "123456 is your code"))
        assertEquals("b".repeat(120), SmsPreviewPolicy.preview("b".repeat(500)))
        assertEquals("c".repeat(119), SmsPreviewPolicy.preview("c".repeat(119) + "\uD83D\uDE00"))
        val bracket = "d".repeat(117) + " [n"
        assertEquals(bracket, SmsPreviewPolicy.preview(bracket + "ice] and more words"))
    }

    @Test
    fun `a second pass changes nothing`() {
        listOf(
            "Your code is 482913.", "Reset: https://bank.example/reset?token=abcdefgh", "Use X7K 9QP, call +10 000 000 250",
            "رمز التحقق ٤٨٢ ٩١٣", "https://a1b2c3.bank.example/x", "a".repeat(117) + "123456",
        ).forEach { raw ->
            val once = SmsPreviewPolicy.preview(raw)
            assertEquals(once, SmsPreviewPolicy.preview(once))
        }
    }

    // Rows an older build stored on the phone unmasked are still waiting to be sent after the update.
    @Test
    fun `a row stored by an older build is hidden when it is sent`() {
        val old = CommsEventEntity(
            type = "sms", number = "+10000000250", direction = "incoming",
            bodyPreview = "Your code is 482913", timestamp = 1_792_564_893_890L,
        )
        val payload = CommsPayloadPolicy.payloadFor(old)
        assertEquals("Your code is [num]", payload["bodyPreview"])
        assertEquals("+10000000250", payload["number"])
    }

    @Test
    fun `the harvest stores only the preview`() {
        val logger = sourceFile("app/src/full/java/com/familyshield/agent/comms/CommsLogger.kt")
        assertTrue(logger.contains("bodyPreview = SmsPreviewPolicy.preview(rawBody)"))
        assertFalse("no other cut of the raw text", logger.contains("rawBody.take("))
    }

    private fun sourceFile(path: String): String =
        listOf(File("../$path"), File(path), File("apps/child-android/$path")).first { it.exists() }.readText()
}
