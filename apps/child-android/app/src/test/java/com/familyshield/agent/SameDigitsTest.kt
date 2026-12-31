package com.familyshield.agent

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.annotation.Config
import java.io.File
import java.util.Locale

/**
 * Every number the app writes has the digits 0 to 9 (Arabic Language Bureau, 31 Dec 2026). A `%d` in a text is
 * written in the phone's own digits, so an Arabic phone showed ٥ in six texts beside a 5 in all others.
 *
 * Mutant: one `%1$s` back to `%1$d`, in any language.
 */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34], application = android.app.Application::class)
class SameDigitsTest {

    @Test
    fun `no text lets the phone choose the digits`() {
        val res = generateSequence(File("").absoluteFile) { it.parentFile }
            .flatMap { sequenceOf(File(it, "src/main/res"), File(it, "app/src/main/res")) }
            .first { it.isDirectory }
        val files = res.listFiles { f -> f.name.startsWith("values") }.orEmpty().flatMap { it.listFiles().orEmpty().toList() }
        assertTrue("found the seven languages", files.count { it.name == "strings.xml" } >= 7)
        val numbers = Regex("""%(\d+\$)?[-#+ 0,(]*\d*d""")
        val found = files.flatMap { f -> f.readLines().filter(numbers::containsMatchIn).map { "${f.parentFile?.name}: ${it.trim()}" } }
        assertEquals("use %1\$s", emptyList<String>(), found)
    }

    @Test
    fun `the six texts show 5, also on a phone that writes its own digits`() {
        val before = Locale.getDefault()
        try {
            for (tag in listOf("ar-EG", "ar-AE", "ur-PK", "en-US")) {
                val locale = Locale.forLanguageTag("$tag${if (tag == "ar-EG") "-u-nu-arab" else ""}")
                RuntimeEnvironment.setQualifiers("${locale.language}-r${locale.country}")
                Locale.setDefault(locale)
                val context = RuntimeEnvironment.getApplication()
                val configuration = android.content.res.Configuration(context.resources.configuration).apply { setLocale(locale) }
                val res = context.createConfigurationContext(configuration).resources
                val lines = listOf(
                    res.getString(R.string.sos_sending, 5L),
                    res.getString(R.string.setup_error_http, 5),
                ) + listOf(
                    R.plurals.notification_wind_down_text,
                    R.plurals.reset_code_valid_for,
                    R.plurals.pin_locked_notice,
                    R.plurals.setup_finish_protection,
                ).map { res.getQuantityString(it, 5, 5) }
                for (line in lines) assertTrue("$tag: $line", line.contains('5') && line.none { it.isDigit() && it !in '0'..'9' })
            }
        } finally {
            Locale.setDefault(before)
        }
    }
}
