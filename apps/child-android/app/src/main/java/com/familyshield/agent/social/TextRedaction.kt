package com.familyshield.agent.social

/**
 * Pure PII redaction for captured social/chat text (Feature #2/#17) BEFORE anything leaves the
 * device: phone numbers -> [phone], email addresses -> [email], runs of 4+ digits -> [num].
 * NOTE: simplest regex heuristics — a date like "2024-01-15" also matches the phone pattern and
 * becomes [phone]; over-redaction is the safe failure mode here. Applying the replacements in
 * order (email, phone, digit runs) makes [redact] idempotent: the replacement tokens contain no
 * digits or email/phone characters.
 */
object TextRedaction {

    private val EMAIL = Regex("[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\\.[A-Za-z]{2,}")
    // NOTE: needs at least 8 chars (start digit + 6 separators/digits + end digit); short codes survive.
    // \p{Nd} is what \d means on Android: any script's digits. The JVM reads \d as 0-9 only, so with \d the unit
    // tests could not cover Arabic digits.
    private val PHONE = Regex("\\+?\\p{Nd}[\\p{Nd}().\\-\\s]{6,}\\p{Nd}")
    private val DIGIT_RUN = Regex("\\p{Nd}{4,}")

    /** Day or month first, or year first; four-digit year; one kind of separator. Whether it exists is checked apart. */
    private val DATE = Regex(
        "(?<![\\p{Nd}+/.\\-])(?:(\\p{Nd}{1,2})([/.\\-])(\\p{Nd}{1,2})\\2(\\p{Nd}{4})|(\\p{Nd}{4})([/.\\-])(\\p{Nd}{1,2})\\6(\\p{Nd}{1,2}))" +
            "(?!\\p{Nd}|[/.\\-]\\p{Nd})",
    )

    /** Returns [text] with emails, phone numbers and 4+ digit runs replaced by fixed tokens. */
    fun redact(text: String): String =
        text
            .replace(EMAIL, "[email]")
            .replace(PHONE, "[phone]")
            .replace(DIGIT_RUN, "[num]")

    /**
     * [redact] for message previews in the Google Play edition (ADR-0076, #1981): a clear date becomes `[date]`
     * instead of `[num]` or `[phone]`, so the check still knows that a day was named. The date itself never leaves the
     * phone. Whatever is not clearly a date is removed as before, and no digit stays that [redact] would remove.
     */
    fun redactPreview(text: String): String {
        val masked = text.replace(EMAIL, "[email]")
        val phones = PHONE.findAll(masked).map { it.range }.toList()
        return redact(
            DATE.replace(masked) { found ->
                // A number that runs on past the date may be a phone number written like one.
                val runsOn = phones.any { it.first <= found.range.last && it.last >= found.range.first && !it.within(found.range) }
                if (!runsOn && isCalendarDate(found.groupValues)) "[date]" else found.value
            },
        )
    }

    private fun IntRange.within(other: IntRange) = first >= other.first && last <= other.last

    private fun isCalendarDate(groups: List<String>): Boolean {
        fun number(group: Int) = groups[group].fold(0) { sum, c -> sum * 10 + Character.digit(c, 10) }
        fun exists(year: Int, month: Int, day: Int) = year in 1900..2099 && month in 1..12 &&
            day in 1..java.time.YearMonth.of(year, month).lengthOfMonth()
        return if (groups[5].isEmpty()) {
            exists(number(4), number(3), number(1)) || exists(number(4), number(1), number(3))
        } else {
            exists(number(5), number(7), number(8))
        }
    }
}
