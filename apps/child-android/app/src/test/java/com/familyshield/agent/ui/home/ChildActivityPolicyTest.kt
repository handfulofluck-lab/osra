package com.familyshield.agent.ui.home

import com.familyshield.agent.enforcement.EssentialPackages
import java.io.File
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * "My activity" on the child's home page, as seen on the Flip4 on 28 Dec 2026: its first line was
 * `com.osratech.child.screen_on` (#1179).
 *
 * Mutants:
 * - M1: look the OSRA Kids counter up like an app -> `the time in OSRA Kids has its own line` fails.
 * - M2: fall back to the package id -> `no line shows a technical name` fails.
 * - M3: drop the apps without a name, or those after the tenth -> `the lines add up ...` fails.
 * - M4: build the list in `PairingActivity` with a package id again -> `the home page uses these lines` fails.
 */
class ChildActivityPolicyTest {

    private val labels = mapOf("com.android.settings" to "Settings", "com.chat" to "Chat")

    @Test
    fun `the time in OSRA Kids has its own line`() {
        val lines = ChildActivityPolicy.lines(
            mapOf(
                EssentialPackages.SCREEN_ON_HOME_BUCKET to 3,
                EssentialPackages.OWN_PACKAGE to 1,
                "com.android.settings" to 2,
            ),
            labels::get,
        )
        assertEquals(listOf(ChildActivityLine.OwnApp(4), ChildActivityLine.App("Settings", 2)), lines)
    }

    @Test
    fun `no line shows a technical name`() {
        val used = mapOf("com.gone" to 9, "com.no.label" to 5, "com.blank" to 4, "com.chat" to 2)
        val lines = ChildActivityPolicy.lines(used) { pkg ->
            when (pkg) {
                "com.gone" -> null
                "com.no.label" -> pkg
                "com.blank" -> " "
                else -> labels[pkg]
            }
        }
        assertEquals(listOf(ChildActivityLine.App("Chat", 2), ChildActivityLine.OtherApps(18)), lines)
    }

    @Test
    fun `the lines add up to the time used today, also with more than ten apps`() {
        val used = (1..14).associate { "app$it" to it } + mapOf("com.gone" to 7, "idle" to 0)
        val lines = ChildActivityPolicy.lines(used) { if (it == "com.gone") null else "Name of $it" }
        assertEquals(ChildActivityPolicy.MAX_NAMED_LINES + 1, lines.size)
        assertEquals(EssentialPackages.sumDailyBudgetMinutes(used), lines.sumOf { it.minutes })
        assertEquals(ChildActivityLine.App("Name of app14", 14), lines.first())
        assertEquals(ChildActivityLine.OtherApps(1 + 2 + 3 + 4 + 7), lines.last())
    }

    @Test
    fun `nothing used means no lines`() {
        assertTrue(ChildActivityPolicy.lines(mapOf("com.chat" to 0), labels::get).isEmpty())
    }

    @Test
    fun `the home page uses these lines`() {
        val source = File("src/main/java/com/familyshield/agent/setup/PairingActivity.kt").readText()
        val block = source.substringAfter("val activityItems = ").substringBefore("val hasLimit")
        assertTrue(block.startsWith("com.familyshield.agent.ui.home.ChildActivityPolicy.lines(usageSnapshot)"))
        assertFalse(block.contains("?: pkg"))
    }
}
