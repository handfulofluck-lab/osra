package com.familyshield.agent.commands

import com.familyshield.agent.enforcement.BedtimeLockPolicy
import com.familyshield.agent.network.dto.RuleSetDto
import com.familyshield.agent.network.dto.ScreenTimeRuleDto
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File
import java.time.ZoneId
import java.time.ZonedDateTime

/**
 * Lock, bedtime and time-used-up screens redrawn for children (Karim, 24 Dec 2026).
 *
 * Mutants:
 * - M1: return the end outside the window, or always today -> `bedtime says when the device opens again` fails.
 * - M2: swap or drop one of the three help buttons, or take away its 48 dp -> `the help buttons ...` fails.
 * - M3: let the larger picture push the help buttons down -> `the bigger picture takes its room ...` fails.
 * - M4: drop the letter or the "bedtime is active" line -> `a missing icon or time never leaves a hole` fails.
 * - M5: say only "Tomorrow at", or put the old tiles back at large text -> `large text and the return line ...` fails.
 */
class KidsLockEasierTest {

    private val lock = source("src/main/java/com/familyshield/agent/commands/LockActivity.kt")
    private val overlay = lock.substringAfter("private fun OverlayScreen(")
    private val block = source("src/main/java/com/familyshield/agent/ui/block/BlockedAppScreen.kt")
    private val chrome = source("src/main/java/com/familyshield/agent/ui/brand/OsraBrandChrome.kt")

    private fun rules(start: String, end: String) =
        RuleSetDto(screenTime = ScreenTimeRuleDto(bedtimeStart = start, bedtimeEnd = end))

    private fun at(hour: Int, minute: Int) =
        ZonedDateTime.of(2026, 12, 24, hour, minute, 0, 0, ZoneId.of("Asia/Dubai"))

    @Test
    fun `bedtime says when the device opens again`() {
        val night = rules("21:00", "07:00")
        assertEquals(BedtimeLockPolicy.WindowEnd("07:00", isTomorrow = true), BedtimeLockPolicy.activeWindowEnd(night, at(21, 10)))
        assertEquals(BedtimeLockPolicy.WindowEnd("07:00", isTomorrow = false), BedtimeLockPolicy.activeWindowEnd(night, at(2, 0)))
        assertEquals(
            BedtimeLockPolicy.WindowEnd("15:30", isTomorrow = false),
            BedtimeLockPolicy.activeWindowEnd(rules("13:00", "15:30"), at(14, 0)),
        )
        assertNull("not bedtime", BedtimeLockPolicy.activeWindowEnd(night, at(12, 0)))
        assertNull("no rules yet", BedtimeLockPolicy.activeWindowEnd(null, at(21, 10)))
        assertNull("bedtime off", BedtimeLockPolicy.activeWindowEnd(rules("21:00", "21:00"), at(21, 10)))
    }

    @Test
    fun `the help buttons keep their order and size and each has its own picture`() {
        val order = listOf(
            "onClick = onEmergencyCall", "R.drawable.ic_kids_emergency_call_24", "R.string.lock_emergency_call",
            "onClick = onCallParent", "R.drawable.ic_kids_phone_24", "R.string.c02_call_parent",
            "onClick = onSendSos", "R.drawable.ic_kids_sos_help_24", "R.string.c02_send_sos_row",
        ).map { overlay.indexOf(it) }
        assertTrue("every part is there", order.all { it >= 0 })
        assertEquals("in this order", order.sorted(), order)
        val size = "modifier = Modifier.fillMaxWidth().heightIn(min = 48.dp).padding(vertical = 4.dp)"
        assertEquals(3, overlay.split(size).size - 1)

        val blockSos = block.substringAfter("onClick = onSendSos").substringBefore("copy.sendSosLabel")
        assertTrue(blockSos.contains(".fillMaxWidth()") && blockSos.contains(".heightIn(min = 48.dp)"))
    }

    @Test
    fun `the bigger picture takes its room from the space around it`() {
        // Before: 24 dp above + 56 dp picture + 16 dp below = 96 dp. Now 12 + 72 + 12.
        assertTrue(overlay.contains(".padding(top = spaces.md, bottom = spaces.xl)"))
        val afterPicture = overlay.substringAfter("OsraStateBadge(iconRes = stateIcon)")
        assertTrue(afterPicture.substringBefore("Text(").contains("Spacer(modifier = Modifier.height(spaces.md))"))
        assertTrue(chrome.substringAfter("fun OsraStateBadge(").substringBefore("\n}\n").contains(".size(72.dp)"))
        assertTrue(chrome.substringAfter("fun OsraBedtimePicture(").contains("height = 72.dp"))
    }

    @Test
    fun `a missing icon or time never leaves a hole`() {
        assertTrue("bedtime without a time", overlay.contains("text = backAt ?: stringResource(subtitle)"))
        assertTrue("an app without an icon shows its letter", block.contains("text = monogram"))
        assertTrue("the return time is optional", block.contains("comesBack = !copy.backAtValue.isNullOrBlank()"))
    }

    @Test
    fun `large text and the return line stay readable for a child`() {
        // The app's line, then the device's: under "Bedtime" some languages must name the device or say "unlocks".
        val back = mapOf(
            "" to ("Back" to "Back"), "-ar" to ("يعود" to "الجهاز"), "-fr" to ("Retour" to "Déverrouillage"),
            "-tr" to ("Yeniden" to "Yeniden"), "-ur" to ("دوبارہ" to "ڈیوائس"), "-in" to ("Kembali" to "Terbuka lagi"),
            "-ms" to ("Kembali" to "Dibuka semula"),
        )
        for ((language, words) in back) {
            val strings = source("src/main/res/values$language/strings.xml")
            for ((key, word) in listOf(
                "c02_back_at_today" to words.first,
                "c02_back_at_tomorrow" to words.first,
                "lock_bedtime_back_at_today" to words.second,
                "lock_bedtime_back_at_tomorrow" to words.second,
            )) {
                val text = strings.substringAfter("name=\"$key\">").substringBefore("<")
                assertTrue("$language $key says it comes back: $text", text.contains(word) && text.contains("%1\$s"))
            }
        }
        assertTrue(lock.contains("R.string.lock_bedtime_back_at_tomorrow else R.string.lock_bedtime_back_at_today"))
        assertTrue(overlay.contains("appsAsList = LocalDensity.current.fontScale >= 1.3f"))
        assertTrue(overlay.contains("asRow = appsAsList"))
        assertTrue(block.contains("if (compactLayout) Arrangement.Top else Arrangement.SpaceBetween"))
    }

    @Test
    fun `the new pictures take their colour from the screen`() {
        for (name in listOf("bedtime", "chat", "clock", "emergency_call", "phone", "routine", "sos_help")) {
            val xml = source("src/main/res/drawable/ic_kids_${name}_24.xml")
            assertEquals(name, setOf("#000000"), Regex("#[0-9A-Fa-f]{6,8}").findAll(xml).map { it.value }.toSet())
        }
        assertFalse(overlay.contains("palette.danger") || block.contains("palette.danger"))
    }

    private fun source(path: String): String =
        listOf(File(path), File("app/$path")).first(File::isFile).readText()
}
