package com.familyshield.agent.social

import java.time.LocalDate

/**
 * Pure PII redaction for captured social/chat text (Feature #2/#17) BEFORE anything leaves the
 * device: phone numbers -> [phone], email addresses -> [email], runs of 4+ digits -> [num].
 * NOTE: simplest regex heuristics — a date like "2024-01-15" also matches the phone pattern and
 * becomes [phone]; over-redaction is the safe failure mode here. Applying the replacements in
 * order (email, phone, digit runs) makes [redact] idempotent: the replacement tokens contain no
 * digits or email/phone characters.
 */
object TextRedaction {

    // The search begins only where an address can begin: at its first letter, or right behind the address before (\G).
    // It hides exactly what it hid before.
    private val EMAIL = Regex("(?:\\G|(?<![A-Za-z0-9._%+-]))[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\\.[A-Za-z]{2,}")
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
     * [redact] for message previews in the Google Play edition (ADR-0076, #1981). A clear date near [today], from a
     * month back to two years ahead, stays as written, so a parent sees the day of a meeting. Any other clear date,
     * such as a birth date, becomes `[date]`. Whatever is not clearly a date is removed as before.
     */
    fun redactPreview(text: String, today: LocalDate = LocalDate.now()): String {
        val masked = text.replace(EMAIL, "[email]")
        val phones = PHONE.findAll(masked).map { it.range }.toList()
        val out = StringBuilder()
        var from = 0
        for (found in DATE.findAll(masked)) {
            // A number that runs on past the date may be a phone number written like one.
            if (phones.any { it.first <= found.range.last && it.last >= found.range.first && !it.within(found.range) }) continue
            val days = calendarDays(found.groupValues)
            if (days.isEmpty()) continue
            // 03/04 can be read two ways. Both must be near, or the date is hidden.
            val near = days.all { it in today.minusMonths(1)..today.plusYears(2) }
            out.append(redact(masked.substring(from, found.range.first))).append(if (near) found.value else "[date]")
            from = found.range.last + 1
        }
        return out.append(redact(masked.substring(from))).toString()
    }

    private fun IntRange.within(other: IntRange) = first >= other.first && last <= other.last

    /** The real days a match can mean, day first and month first. */
    private fun calendarDays(groups: List<String>): List<LocalDate> {
        fun number(group: Int) = groups[group].fold(0) { sum, c -> sum * 10 + Character.digit(c, 10) }
        fun day(year: Int, month: Int, day: Int): LocalDate? =
            if (year in 1900..2099) runCatching { LocalDate.of(year, month, day) }.getOrNull() else null
        return if (groups[5].isEmpty()) {
            listOfNotNull(day(number(4), number(3), number(1)), day(number(4), number(1), number(3)))
        } else {
            listOfNotNull(day(number(5), number(7), number(8)))
        }
    }
}
