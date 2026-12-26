package com.familyshield.agent.setup

import android.app.Application
import java.text.Bidi
import java.util.Locale
import org.junit.Assert.assertEquals
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

/** The app names in the message preview notice follow the direction of the language. */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34], application = Application::class)
class PreviewAppNamesTest {
    private val names = arrayOf("WhatsApp", "Facebook Lite", "X")

    @Test
    fun `in Arabic and Urdu the text between two names runs from right to left`() {
        for (language in listOf("ar", "ur")) {
            val text = DisclosureActivity.appNames(names, Locale(language))
            val bidi = Bidi(text, Bidi.DIRECTION_RIGHT_TO_LEFT)
            val between = text.indexOf("WhatsApp") + "WhatsApp".length until text.indexOf("Facebook")
            for (at in between.filter { !Character.isIdentifierIgnorable(text[it]) }) {
                assertEquals("$language, character $at", 1, bidi.getLevelAt(at) % 2)
            }
        }
    }

    @Test
    fun `other languages get no hidden characters`() {
        assertEquals("WhatsApp, Facebook Lite, and X", DisclosureActivity.appNames(names, Locale.US))
    }
}
