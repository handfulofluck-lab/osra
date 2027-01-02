package com.familyshield.agent

import com.familyshield.agent.social.TextRedaction
import java.io.File
import java.time.LocalDate
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/** Pure-JVM tests for social text redaction (Feature #2/#17). */
class TextRedactionTest {

    @Test
    fun `email address is replaced`() {
        assertEquals(
            "reach me at [email] please",
            TextRedaction.redact("reach me at john.doe+1@example.com please"),
        )
    }

    @Test
    fun `phone number is replaced`() {
        assertEquals("call [phone] now", TextRedaction.redact("call +1 (202) 555-0123 now"))
        assertEquals("call [phone] now", TextRedaction.redact("call 202-555-0123 now"))
        assertEquals("call [phone] now", TextRedaction.redact("call +20 100 123 4567 now"))
    }

    @Test
    fun `digit run of four or more is replaced`() {
        assertEquals("my code is [num]", TextRedaction.redact("my code is 1234"))
        assertEquals("[num] was the year", TextRedaction.redact("2024 was the year"))
    }

    @Test
    fun `short digit runs are kept`() {
        assertEquals("only 3 digits: 123 ok", TextRedaction.redact("only 3 digits: 123 ok"))
    }

    @Test
    fun `multiple secrets in one string are all replaced`() {
        assertEquals(
            "[email] / [phone] / [num]",
            TextRedaction.redact("a@b.co / 555-123-4567 / 987654"),
        )
    }

    @Test
    fun `redaction is idempotent`() {
        val once = TextRedaction.redact("mail a@b.com, phone +1 202 555 0123, pin 4455")
        val twice = TextRedaction.redact(once)
        assertEquals(once, twice)
        assertFalse(once.contains("4455"))
        assertFalse(once.contains("a@b.com"))
        assertTrue(once.contains("[email]"))
        assertTrue(once.contains("[phone]"))
        assertTrue(once.contains("[num]"))
    }

    private val today: LocalDate = LocalDate.of(2026, 12, 25)

    /** Western and Arabic digits must give the same result. */
    private fun assertPreview(expected: String, text: String) {
        assertEquals(expected, TextRedaction.redactPreview(text, today))
        val arabic = text.map { if (it in '0'..'9') '\u0660' + (it - '0') else it }.joinToString("")
        val arabicExpected = expected.map { if (it in '0'..'9') '\u0660' + (it - '0') else it }.joinToString("")
        assertEquals(arabicExpected, TextRedaction.redactPreview(arabic, today))
    }

    @Test
    fun `preview - a near date stays as written, day first and year first`() {
        for (date in listOf("15/01/2027", "2027-01-15", "1/2/2027", "15.01.2027", "15-01-2027", "2027/01/15", "01/15/2027", "29/02/2028")) {
            assertPreview("meet me on $date, alone", "meet me on $date, alone")
            assertPreview("يوم $date ورا المدرسة", "يوم $date ورا المدرسة")
        }
        assertPreview("15.01.2027.", "15.01.2027.")
        assertPreview("from 15/01/2027 to 2027-01-16, not [date]", "from 15/01/2027 to 2027-01-16, not 16/01/2024")
        assertPreview("on 15/01/2027 call [phone], code [num]", "on 15/01/2027 call 0555010043, code 7392")
    }

    @Test
    fun `preview - near means from a month back to two years ahead`() {
        assertPreview("2026-11-25, 2026-12-25, 2028-12-25", "2026-11-25, 2026-12-25, 2028-12-25")
        assertPreview("[date], [date]", "2026-11-24, 2028-12-26")
    }

    @Test
    fun `preview - a date with two readings stays only when both are near`() {
        assertPreview("on 03/04/2027", "on 03/04/2027")
        assertPreview("on [date]", "on 01/12/2026") // 1 December is near, 12 January 2026 is not
        assertPreview("on [date]", "on 12/01/2026")
    }

    @Test
    fun `preview - a birth date leaves only the word date`() {
        assertPreview("I was born on [date]", "I was born on 03/09/2013")
        assertPreview("مواليد [date]", "مواليد 2013-09-03")
    }

    @Test
    fun `preview - a phone number written like a date is still removed`() {
        for (number in listOf("050-15-01-2027", "+15-01-2027", "15-01-2027-44", "050 15-01-2027", "15.01.2027 055", "55-01-2027", "15-13-2027", "15.01-2027", "31-02-2027")) {
            assertPreview("call [phone]", "call $number")
        }
        assertPreview("15/01/2027 or [phone]", "15/01/2027 or 0555010043")
        assertPreview("15/01/[phone]", "15/01/2027 050 12")
    }

    @Test
    fun `preview - codes of 6 or 8 digits and everything else are removed as before`() {
        assertPreview("code [num]", "code 739204")
        assertPreview("code [phone]", "code 15012027")
        assertPreview("see you in [num]", "see you in 2027")
        assertPreview("99/99/[num]", "99/99/2027")
        assertPreview("15/01/[num]", "15/01/1850")
        assertEquals("[email] / [phone] / [num]", TextRedaction.redactPreview("a@b.co / +971 50 123 4567 / 98765"))
    }

    @Test
    fun `preview - apart from a near date no digit leaves that the older rule removes, and a second pass changes nothing`() {
        val nothingIsNear = LocalDate.of(2050, 1, 1)
        val random = java.util.Random(1981)
        val parts = listOf("15", "1", "2027", "1999", "050", "31", "7", "/", "/", "-", "-", ".", " ", "+", "(", ")", "at", "1234567")
        repeat(20_000) {
            val text = (0..random.nextInt(9)).joinToString("") { parts[random.nextInt(parts.size)] }
            val now = TextRedaction.redactPreview(text, nothingIsNear)
            val left = now.filter(Char::isDigit)
            val older = TextRedaction.redact(text).filter(Char::isDigit).iterator()
            assertTrue("$text -> $now", left.all { digit -> older.asSequence().any { it == digit } })
            assertEquals(now, TextRedaction.redactPreview(now, nothingIsNear))
            val near = TextRedaction.redactPreview(text, today)
            assertEquals(near, TextRedaction.redactPreview(near, today))
            assertEquals("only whole dates differ: $text", now, TextRedaction.redactPreview(near, nothingIsNear))
        }
    }

    @Test
    fun `preview - a day without a year is no clear date and stays, a birthday included`() {
        assertPreview("my birthday is 03/09", "my birthday is 03/09")
        assertPreview("born on 3 September", "born on 3 September")
    }

    /** The evaluation scores the text the phone sends, so its files must hold what this rule makes of each message. */
    @Test
    fun `preview - the messages of the evaluation leave the phone as its files say`() {
        var unchanged = 0
        for ((file, count) in listOf("fixtures.json" to 22, "dates.json" to 12)) {
            val json = repoFile("services/ai-engine/eval/preview_redaction/$file").readText()
            fun all(key: String) = Regex("\"$key\":\\s*\"([^\"\\\\]*)\"").findAll(json).map { it.groupValues[1] }.toList()
            val originals = all("original")
            val sent = all("redacted")
            assertEquals(file, listOf(count, count), listOf(originals.size, sent.size))
            assertEquals(file, sent, originals.map { TextRedaction.redactPreview(it, today) })
            unchanged += originals.zip(sent).count { (written, leaves) -> written == leaves }
        }
        assertEquals("messages that leave as written", 24, unchanged)
    }

    private fun repoFile(relative: String): File =
        generateSequence(File(System.getProperty("user.dir") ?: ".").absoluteFile) { it.parentFile }
            .map { File(it, relative) }.first { it.isFile }

    @Test
    fun `the rule for every other source has no word for a date`() {
        assertEquals("on [phone] or 15/01/[num]", TextRedaction.redact("on 2027-01-15 or 15/01/2027"))
    }

    @Test
    fun `plain chat text is untouched`() {
        val chat = "hey, are you coming to the game tonight?"
        assertEquals(chat, TextRedaction.redact(chat))
    }

    /** Mutant: the pattern without its beginning. */
    @Test(timeout = 20_000)
    fun `a very long message is hidden in a moment`() {
        for (part in listOf("a", "5x", "a.", "a@", "a@b", "@a.")) {
            val long = part.repeat(40_000 / part.length)
            TextRedaction.redact(long)
            assertEquals(part, "[email] ", TextRedaction.redact("a@b.co " + long).take(8))
        }
    }

    /** Mutant: no `\G`, so the second address stays. */
    @Test
    fun `two addresses without a space between them are both hidden`() {
        assertEquals("[email][email]", TextRedaction.redact("a@b.co1x@c.com"))
        assertEquals("[email][email]", TextRedaction.redact("a@b.co_x@c.com"))
        assertEquals("[email], [email]", TextRedaction.redact("a@b.co, x@c.com"))
    }

    /** The pattern as it was before: the same words are hidden, in made-up texts of all kinds. */
    @Test
    fun `the faster pattern hides exactly what the old one hid`() {
        val before = Regex("[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\\.[A-Za-z]{2,}")
        val random = java.util.Random(7)
        var hidden = 0
        repeat(200_000) {
            val text = buildString { repeat(4 + random.nextInt(16)) { append("abc1@@.._ -م"[random.nextInt(12)]) } }
            // Without digit runs and phone numbers in it, only the address pattern can change the text.
            val old = text.replace(before, "[email]")
            if (old != text) hidden++
            assertEquals(text, TextRedaction.redact(old), TextRedaction.redact(text))
        }
        assertTrue("$hidden", hidden > 500)
    }
}
