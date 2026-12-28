package com.familyshield.agent.commands

import java.io.File
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * Lock-screen SOS entry button + return-to-Lock tests (`#1793#7677797145 §2`, `7681237909`).
 *
 * Fail-first mutants:
 * - M1: Remove the `R.string.c02_send_sos_row` button or `onSendSos = ::openSos` wiring from
 *   `LockActivity.kt` -> `LockActivity renders calm Send SOS button next to Call a parent and opens SosActivity` fails.
 * - M2: Return `null` from `LockSosReturnPolicy.returnModeFor` when `MODE_LOCKED` or `MODE_BEDTIME`
 *   is active -> `LockSosReturnPolicy returns active lock or bedtime mode and null when unlocked` fails.
 * - M3: Bypass `closeSos()` on `SosActivity` Close or Back -> `SosActivity closes back to LockActivity on Close and Back without external routes` fails.
 * - M4: Drop `c02_send_sos_row` from any of the 7 shipped locales -> `all 7 locales define c02_send_sos_row` fails.
 */
class LockSosButtonTest {

    @Test
    fun `LockSosReturnPolicy returns active lock or bedtime mode and null when unlocked`() {
        assertEquals(
            LockActivity.MODE_LOCKED,
            LockSosReturnPolicy.returnModeFor(
                manualMode = LockActivity.MODE_LOCKED,
                bedtimeEffectiveMode = LockActivity.MODE_UNLOCK,
            ),
        )
        assertNull(
            LockSosReturnPolicy.returnModeFor(
                manualMode = LockActivity.MODE_PAUSED_INTERNET,
                bedtimeEffectiveMode = LockActivity.MODE_UNLOCK,
            ),
        )
        assertEquals(
            LockActivity.MODE_BEDTIME,
            LockSosReturnPolicy.returnModeFor(
                manualMode = LockActivity.MODE_UNLOCK,
                bedtimeEffectiveMode = LockActivity.MODE_BEDTIME,
            ),
        )
        assertNull(
            LockSosReturnPolicy.returnModeFor(
                manualMode = LockActivity.MODE_UNLOCK,
                bedtimeEffectiveMode = LockActivity.MODE_UNLOCK,
            ),
        )
        assertNull(
            LockSosReturnPolicy.returnModeFor(
                manualMode = "",
                bedtimeEffectiveMode = "",
            ),
        )
    }

    @Test
    fun `LockActivity renders calm Send SOS button next to Call a parent and opens SosActivity`() {
        val lockSrc = sourceFile("app/src/main/java/com/familyshield/agent/commands/LockActivity.kt")

        assertTrue("LockActivity must wire onSendSos = ::openSos", lockSrc.contains("onSendSos = ::openSos"))
        assertTrue(
            "LockActivity.openSos must launch SosActivity directly",
            lockSrc.contains("private fun openSos()") &&
                lockSrc.contains("SosActivity::class.java"),
        )

        // "Call a parent", "Emergency call" and SOS stand below the part that scrolls.
        val overlayBody = lockSrc.substringAfter("internal fun OverlayScreen(")
        val scrollingIdx = overlayBody.indexOf("LockPageColumn(")
        val fixedIdx = overlayBody.indexOf("LockUrgentButtons(")
        assertTrue("the fixed buttons must follow the scrolling part", scrollingIdx in 0 until fixedIdx)
        assertTrue(
            "OverlayScreen must hand all three actions to the fixed buttons",
            overlayBody.contains("LockUrgentButtons(pageHeight = pageHeight, onCallParent = onCallParent, onEmergencyCall = onEmergencyCall, onSendSos = onSendSos)"),
        )
        // U30 / Build Condition 5: no red/danger color on Lock screen.
        val fixed = sourceFile("app/src/main/java/com/familyshield/agent/commands/LockUrgentButtons.kt")
        assertTrue(fixed.contains("R.string.lock_emergency_call") && fixed.contains("R.string.c02_send_sos_row"))
        assertFalse("The fixed buttons must not use palette.danger", fixed.contains("palette.danger"))
        assertFalse("Lock screen must not use palette.danger", overlayBody.contains("palette.danger"))
    }

    @Test
    fun `SosActivity closes back to LockActivity on Close and Back without external routes`() {
        val sosSrc = sourceFile("app/src/main/java/com/familyshield/agent/sos/SosActivity.kt")

        assertTrue("SosActivity must intercept Back via OnBackPressedCallback", sosSrc.contains("onBackPressedDispatcher.addCallback("))
        assertTrue("SosActivity must route onClose to ::closeSos", sosSrc.contains("onClose = ::closeSos"))
        assertTrue("SosActivity.closeSos must consult LockSosReturnPolicy.returnModeFor", sosSrc.contains("LockSosReturnPolicy.returnModeFor("))
        assertTrue("SosActivity.closeSos must return straight to LockActivity when locked", sosSrc.contains("Intent(this, LockActivity::class.java)"))
        assertFalse("SosActivity must not launch ACTION_VIEW or browser intents", sosSrc.contains("Intent.ACTION_VIEW"))
    }

    @Test
    fun `all 7 locales define c02_send_sos_row`() {
        for (dir in listOf("values", "values-ar", "values-fr", "values-tr", "values-ur", "values-in", "values-ms")) {
            val xml = sourceFile("app/src/main/res/$dir/strings.xml")
            assertTrue(
                "$dir/strings.xml must contain c02_send_sos_row",
                xml.contains("name=\"c02_send_sos_row\""),
            )
        }
    }

    private fun sourceFile(relativePath: String): String =
        listOf(File(relativePath), File("../$relativePath")).first(File::isFile).readText()
}
