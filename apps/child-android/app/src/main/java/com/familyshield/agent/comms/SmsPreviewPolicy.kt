package com.familyshield.agent.comms

/**
 * The beginning of a text message as OSRA Kids Full keeps it for the parent's list: secrets are replaced first and the
 * text is cut afterwards, so a cut never leaves half a secret behind.
 *
 * Replaced: phone numbers, email addresses, numbers of four or more digits (also in pieces such as "123 456" or
 * "12-34-56", and in Arabic, Urdu or any other digits) and codes that mix letters and digits. A web link leaves as the
 * name of its site only. Hiding too much is the safe side: an amount or a date may be hidden too. A time such as 10:30
 * stays.
 *
 * Not caught: a code in words ("one two three"), and a code of letters only, unless it is in capitals right after a
 * word such as "code".
 *
 * A stranger chooses how long a text is, so only its first [MAX_LOOKED_AT] characters are looked at, and if hiding fails
 * the kept beginning is empty. The raw text is never the way out.
 *
 * The tokens are the ones the Parent app shows as words in the parent's language. [preview] is idempotent.
 */
object SmsPreviewPolicy {

    /** Length of the kept beginning, in characters. */
    const val MAX_CHARS: Int = 120

    /** How much of the raw text is looked at. The patterns get slow, or give up, on a very long one. */
    const val MAX_LOOKED_AT: Int = 2_000

    private const val NUMBER = "[num]"
    private const val PHONE = "[phone]"
    private const val EMAIL = "[email]"
    private val TOKENS = listOf(NUMBER, PHONE, EMAIL)

    // \p{Nd} and not \d: \d means other digits on a phone than in a JVM test.
    private val WEB_LINK = Regex("(?i)https?://([^\\s/?#]*)\\S*")
    private val OTHER_LINK = Regex("(?i)(?<![\\p{L}\\p{Nd}])[a-z][a-z0-9+.\\-]{1,30}://\\S*")
    private val BARE_LINK = Regex(
        "(?<![\\p{L}\\p{M}\\p{Nd}@._%+\\-])((?:[\\p{L}\\p{M}\\p{Nd}\\-]+\\.)+\\p{L}{2,24})(?::\\p{Nd}+)?[/?#]\\S*",
    )
    private val EMAIL_ADDRESS = Regex("[\\p{L}\\p{M}\\p{Nd}._%+\\-]+@[\\p{L}\\p{M}\\p{Nd}.\\-]+\\.\\p{L}{2,}")

    private val WORD = Regex("[\\p{L}\\p{M}\\p{Nd}]+(?:[\\-_\\p{Pd}\\p{Cf}][\\p{L}\\p{M}\\p{Nd}]+)*")
    private val LETTER = Regex("\\p{L}")
    private val DIGIT = Regex("\\p{Nd}")
    private val EVERYDAY = Regex("(?i)\\p{Nd}{1,3}(?:am|pm|st|nd|rd|th|kg|km|cm|min|h|hrs)")
    private val WORD_GAP = Regex("[\\s\\p{Z}\\p{Cf}]{1,3}")
    private val CODE_IN_CAPITALS = Regex(
        "((?i:code|otp|pin|passcode|password|كود|رمز|کوڈ)(?i:\\s+is)?[\\s:=\\-]{1,3})([A-Z]{4,12})(?![\\p{L}\\p{Nd}])",
    )

    // Up to three characters between two digits: spaces, dashes, dots, brackets, marks and invisible characters.
    private val DIGITS = Regex("\\+?\\p{Nd}(?:[\\s\\p{Z}\\p{Pd}\\p{Cf}\\p{M}.,:/()_*·•٫٬،]{0,3}\\p{Nd})+")
    private val TIME = Regex("\\p{Nd}{1,2}:\\p{Nd}{2}")

    fun preview(rawBody: String): String = preview(rawBody, ::hide)

    /** [hide] is a parameter for the tests only. Never throws: the harvest goes on with the next text. */
    internal fun preview(rawBody: String, hide: (String) -> String): String =
        try {
            cut(hide(beginning(rawBody)))
        } catch (_: Exception) {
            ""
        } catch (_: StackOverflowError) {
            ""
        }

    /**
     * The first [MAX_LOOKED_AT] characters, without what may be half a secret at the end: the last word, and before it
     * every word with a digit or without a letter. Nothing is left of a text that is one long word.
     */
    internal fun beginning(raw: String): String {
        if (raw.length <= MAX_LOOKED_AT) return raw
        var end = wordStart(raw, MAX_LOOKED_AT)
        while (end > 0) {
            var wordEnd = end
            while (wordEnd > 0 && raw[wordEnd - 1].isWhitespace()) wordEnd--
            val start = wordStart(raw, wordEnd)
            val word = raw.substring(start, wordEnd)
            if (word.any { it.isLetter() } && word.none { it.isDigit() }) break
            end = start
        }
        return raw.substring(0, end)
    }

    private fun wordStart(raw: String, end: Int): Int {
        var start = end
        while (start > 0 && !raw[start - 1].isWhitespace()) start--
        return start
    }

    private fun hide(raw: String): String {
        var text = WEB_LINK.replace(raw) { siteName(it.groupValues[1]) }
        text = OTHER_LINK.replace(text, NUMBER)
        text = BARE_LINK.replace(text) { it.groupValues[1] }
        text = EMAIL_ADDRESS.replace(text, EMAIL)
        text = CODE_IN_CAPITALS.replace(text) { it.groupValues[1] + NUMBER }
        text = hideMixedCodes(text)
        return DIGITS.replace(text) { match ->
            val digits = DIGIT.findAll(match.value).count()
            when {
                TIME.matches(match.value) || digits < 4 -> match.value
                digits < 7 -> NUMBER
                else -> PHONE
            }
        }
    }

    /** The host alone: no user name, password or port. */
    private fun siteName(authority: String): String =
        authority.substringAfterLast('@').substringBefore(':').ifEmpty { NUMBER }

    /** Codes of letters and digits: "AB12CD", "X7K-9QP", and "X7K 9QP" in two halves. */
    private fun hideMixedCodes(text: String): String {
        val mixed = WORD.findAll(text).map { it.range }.filter { isMixed(text.substring(it)) }.toList()
        val runs = mutableListOf<IntRange>()
        for (range in mixed) {
            val last = runs.lastOrNull()
            if (last != null && WORD_GAP.matches(text.substring(last.last + 1, range.first))) {
                runs[runs.lastIndex] = last.first..range.last
            } else {
                runs += range
            }
        }
        val out = StringBuilder()
        var from = 0
        for (run in runs) {
            if (text.substring(run).count { it.isLetterOrDigit() } < 4) continue
            out.append(text, from, run.first).append(NUMBER)
            from = run.last + 1
        }
        return out.append(text, from, text.length).toString()
    }

    private fun isMixed(word: String): Boolean =
        LETTER.containsMatchIn(word) && DIGIT.containsMatchIn(word) && !EVERYDAY.matches(word)

    /** At most [MAX_CHARS], without half a token and without half an emoji at the end. */
    private fun cut(text: String): String {
        if (text.length <= MAX_CHARS) return text
        val head = text.take(MAX_CHARS)
        val open = head.lastIndexOf('[')
        val tail = if (open >= 0) head.substring(open) else ""
        return when {
            open >= 0 && TOKENS.any { it != tail && it.startsWith(tail) && text.startsWith(it, open) } -> head.substring(0, open)
            head.last().isHighSurrogate() -> head.dropLast(1)
            else -> head
        }
    }
}
