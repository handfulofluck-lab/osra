package com.familyshield.agent.monitoring

import java.io.File
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * "What OSRA checks" says that nothing is hidden, so it names every kind of data the setup steps ask about (#442).
 * The setup card and the page behind the ongoing notice share this list.
 *
 * Mutants: remove the apps or the websites entry from `transparencyCardCopy`, or take the background sentence out of
 * the English websites line, and a row fails.
 */
class WhatOsraChecksListTest {

    private fun source(relative: String): String =
        listOf(File(relative), File("app/$relative")).first { it.isFile }.readText()

    @Test
    fun `the list names every kind of data, in this order`() {
        val screen = source("src/main/java/com/familyshield/agent/ui/pairing/OnboardingWelcomeAndStepsScreen.kt")
        val card = screen.substringAfter("internal fun transparencyCardCopy(").substringBefore("internal fun OsraChecksPage(")
        val entries = Regex("""R\.string\.c05_checks_(\w+)_(title|subtitle)\b""").findAll(card)
            .map { "${it.groupValues[1]} ${it.groupValues[2]}" }.toList()
        val expected = listOf("screen_time", "apps", "location", "messages", "searches", "websites")
            .flatMap { listOf("$it title", "$it subtitle") }
        assertEquals(expected, entries)
    }

    @Test
    fun `the websites line does not claim that somebody opened a page`() {
        val line = Regex("<string name=\"c05_checks_websites_subtitle\">([^<]+)</string>")
            .find(source("src/main/res/values/strings.xml"))?.groupValues?.get(1).orEmpty()
        assertTrue(line, "tries to connect to" in line)
        assertTrue(line, "This can happen in the background, even if nobody opened the page." in line)
    }
}
