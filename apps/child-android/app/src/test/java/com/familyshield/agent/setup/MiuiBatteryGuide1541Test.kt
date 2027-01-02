package com.familyshield.agent.setup

import java.io.File
import javax.xml.parsers.DocumentBuilderFactory
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import org.w3c.dom.Element

/**
 * #1541: MIUI battery step UX & animated guide.
 * - `permission_guide/guide.html` scrolls down the Autostart list to find OSRA before toggling it.
 * - Keeps the #1423 Autostart-first order (`OPEN_MIUI_AUTOSTART` -> `OPEN_BATTERY_SAVER` -> confirm).
 * - Words the one-tap confirm button as `"Done, both are on"` after returning from Battery saver,
 *   and switches the card wording per stage so parents do not see a repeat ask.
 */
class MiuiBatteryGuide1541Test {

    @Test
    fun `uiPhase progresses Autostart to Battery saver to one-tap Done on Xiaomi while keeping #1423 order`() {
        // Stage 1: Autostart denied -> stays on Autostart first (PRIMARY).
        val autostartDenied = MiuiAutostartPolicy.evaluateBatteryStep(
            manufacturer = "Redmi",
            ignoringBatteryOptimizations = false,
            op10008Mode = 1,
            autostartConfirmed = false,
            batterySaverOpened = false,
            batterySaverConfirmed = false,
        )
        assertEquals(NextBatteryStep.OPEN_MIUI_AUTOSTART, autostartDenied.nextStep)
        assertEquals(BatteryStepUiPhase.PRIMARY, MiuiAutostartPolicy.uiPhase("Redmi", autostartDenied))

        // Stage 1 (unreadable Autostart): still Autostart first, not promoted.
        val autostartUnreadable = MiuiAutostartPolicy.evaluateBatteryStep(
            manufacturer = "Xiaomi",
            ignoringBatteryOptimizations = false,
            op10008Mode = null,
            autostartConfirmed = false,
            batterySaverOpened = false,
            batterySaverConfirmed = false,
        )
        assertEquals(NextBatteryStep.OPEN_MIUI_AUTOSTART, autostartUnreadable.nextStep)
        assertEquals(BatteryStepUiPhase.PRIMARY, MiuiAutostartPolicy.uiPhase("Xiaomi", autostartUnreadable))

        // Stage 2: Autostart allowed, Battery saver not yet opened -> MIUI_BATTERY_SAVER_NEXT ("Part 2 of 2").
        val batteryNext = MiuiAutostartPolicy.evaluateBatteryStep(
            manufacturer = "POCO",
            ignoringBatteryOptimizations = false,
            op10008Mode = MiuiAutostartPolicy.MODE_ALLOWED,
            batterySaverOpened = false,
            batterySaverConfirmed = false,
        )
        assertEquals(NextBatteryStep.OPEN_BATTERY_SAVER, batteryNext.nextStep)
        assertFalse(batteryNext.shouldOfferConfirmation)
        assertEquals(BatteryStepUiPhase.MIUI_BATTERY_SAVER_NEXT, MiuiAutostartPolicy.uiPhase("POCO", batteryNext))

        // Stage 3: Returned from Battery saver -> MIUI_CONFIRM_DONE (one-tap "Done, both are on").
        val afterReturn = MiuiAutostartPolicy.evaluateBatteryStep(
            manufacturer = "Redmi",
            ignoringBatteryOptimizations = false,
            op10008Mode = MiuiAutostartPolicy.MODE_ALLOWED,
            batterySaverOpened = true,
            batterySaverConfirmed = false,
        )
        assertEquals(NextBatteryStep.OPEN_BATTERY_SAVER, afterReturn.nextStep)
        assertTrue(MiuiAutostartPolicy.shouldPromoteConfirmButton(afterReturn))
        assertEquals(BatteryStepUiPhase.MIUI_CONFIRM_DONE, MiuiAutostartPolicy.uiPhase("Redmi", afterReturn))

        // Complete: once confirmed or OS-observed, never stuck in a MIUI sub-phase.
        val confirmed = MiuiAutostartPolicy.evaluateBatteryStep(
            manufacturer = "Redmi",
            ignoringBatteryOptimizations = false,
            op10008Mode = MiuiAutostartPolicy.MODE_ALLOWED,
            batterySaverOpened = true,
            batterySaverConfirmed = true,
        )
        assertTrue(confirmed.isGranted)
        assertEquals(NextBatteryStep.COMPLETE, confirmed.nextStep)
        assertEquals(BatteryStepUiPhase.PRIMARY, MiuiAutostartPolicy.uiPhase("Redmi", confirmed))

        // Non-Xiaomi devices never enter MIUI battery UI phases.
        val samsung = MiuiAutostartPolicy.evaluateBatteryStep(
            manufacturer = "Samsung",
            ignoringBatteryOptimizations = false,
            op10008Mode = null,
        )
        assertEquals(NextBatteryStep.OPEN_BATTERY_SAVER, samsung.nextStep)
        assertEquals(BatteryStepUiPhase.PRIMARY, MiuiAutostartPolicy.uiPhase("Samsung", samsung))
    }

    @Test
    fun `PairingActivity wires BatteryStepUiPhase stages without breaking #1423 promotion`() {
        val pairingSrc = sourceFile("app/src/main/java/com/familyshield/agent/setup/PairingActivity.kt")
        assertTrue(pairingSrc.contains("MiuiAutostartPolicy.uiPhase(Build.MANUFACTURER, it)"))
        assertTrue(pairingSrc.contains("BatteryStepUiPhase.MIUI_BATTERY_SAVER_NEXT"))
        assertTrue(pairingSrc.contains("BatteryStepUiPhase.MIUI_CONFIRM_DONE"))
        assertTrue(pairingSrc.contains("R.string.miui_battery_part2_badge"))
        assertTrue(pairingSrc.contains("R.string.miui_battery_saver_title"))
        assertTrue(pairingSrc.contains("R.string.miui_battery_saver_why"))
        assertTrue(pairingSrc.contains("R.string.miui_battery_saver_button"))
        assertTrue(pairingSrc.contains("R.string.miui_battery_confirm_why"))
        assertTrue(pairingSrc.contains("R.string.miui_battery_reopen_button"))
        assertTrue(pairingSrc.contains("confirmAsPrimary = promoteMiuiBatteryConfirm"))
    }

    @Test
    fun `MIUI battery guide in guide_html scrolls down Autostart list to OSRA and names Done confirm`() {
        val html = sourceFile("app/src/full/assets/permission_guide/guide.html")

        // List must not flex-shrink inside .scr so scrollTop actually scrolls below-the-fold rows.
        assertTrue(
            "guide.html must set flex:none on .list so Autostart rows overflow and scroll",
            Regex("\\.list\\s*\\{[^}]*flex\\s*:\\s*none").containsMatchIn(html),
        )
        // Player must support the animated scroll verb.
        assertTrue("Player.exec must handle 'scroll' verb", html.contains("case 'scroll':"))
        assertTrue("scroll verb must animate sc.scrollTop", html.contains("sc.scrollTop = "))

        // Extract the redmi battery block up to the next step ('notifications').
        val redmiIdx = html.indexOf("redmi: {")
        assertTrue("redmi pack block must exist", redmiIdx >= 0)
        val batteryIdx = html.indexOf("{ id: 'battery',", redmiIdx)
        assertTrue("redmi battery step must exist", batteryIdx >= 0)
        val nextKeyIdx = html.indexOf("{ id: 'notifications',", batteryIdx)
        assertTrue("notifications step follows battery in redmi pack", nextKeyIdx > batteryIdx)
        val batteryBlock = html.substring(batteryIdx, nextKeyIdx)

        // OSRA must be placed below enough skeleton rows to require scrolling.
        val osraRowIdx = batteryBlock.indexOf("id: 'osra'")
        assertTrue("Autostart screen must include osra row", osraRowIdx > 0)
        val rowsBeforeOsra = Regex("\\bSK\\b").findAll(batteryBlock.substring(0, osraRowIdx)).count()
        assertTrue(
            "Expected >= 10 skeleton rows above OSRA in MIUI Autostart list, found $rowsBeforeOsra",
            rowsBeforeOsra >= 10,
        )

        // Scroll step must precede the OSRA toggle tap, and return caption must name the Done button.
        val scrollStepIdx = batteryBlock.indexOf("['scroll', 'osra'")
        val tapOsraIdx = batteryBlock.indexOf("['tap', 'osra'")
        assertTrue("Battery guide must scroll to osra", scrollStepIdx >= 0)
        assertTrue("Battery guide must tap osra", tapOsraIdx >= 0)
        assertTrue("Scroll to osra must occur before tapping osra", scrollStepIdx < tapOsraIdx)
        assertTrue(
            "Final battery guide step must guide parent to tap the Done button",
            batteryBlock.contains("btn: 'Done, \"No restrictions\" is chosen' }, 'Back in OSRA, tap the Done button.'],"),
        )

        // #1556 UI/UX Bureau: each caption plays with its own screen, and No restrictions is shown selected.
        assertTrue(
            "Player must show a screen's own caption when the screen appears",
            html.contains("else if (typeof b === 'string') this.hooks.caption(b);"),
        )
        assertTrue(
            "Battery saver screen must carry its own 'Choose No restrictions.' caption",
            batteryBlock.contains("radio: 0 }] }, 'Choose No restrictions.'],"),
        )
        assertTrue(
            "Open battery settings screen must carry its own caption",
            batteryBlock.contains("btn: 'Open battery settings' }, 'Back in OSRA, tap Open battery settings.'],"),
        )
        val selectIdx = batteryBlock.indexOf("['set', 'none', { radio: 1 }]")
        val holdIdx = batteryBlock.indexOf("['say', 'No restrictions is now selected.'")
        assertTrue("Animation must select No restrictions", selectIdx >= 0)
        assertTrue("The selected state must stay on screen before OSRA returns", holdIdx > selectIdx)
    }

    @Test
    fun `EN and AR strings cover all #1541 keys with exact Done wording and zero script leakage`() {
        val en = loadStrings("app/src/main/res/values/strings.xml")
        val ar = loadStrings("app/src/main/res/values-ar/strings.xml")

        assertEquals("Done, both are on", en["miui_autostart_confirm_button"])
        assertEquals("تم، كلاهما مفعّل", ar["miui_autostart_confirm_button"])

        val requiredKeys = listOf(
            "miui_autostart_confirm_button",
            "miui_autostart_confirm_hint",
            "miui_battery_part2_badge",
            "miui_battery_saver_title",
            "miui_battery_saver_why",
            "miui_battery_saver_button",
            "miui_battery_confirm_why",
            "miui_confirm_battery_button",
            "miui_confirm_battery_hint",
            "miui_confirm_battery_why",
            "miui_confirm_autostart_button",
            "miui_confirm_autostart_hint",
            "miui_battery_reopen_button",
        )
        val arabicChar = Regex("[\\u0600-\\u06FF]")
        val latinChar = Regex("[A-Za-z]")
        for (key in requiredKeys) {
            val enVal = en[key].orEmpty()
            val arVal = ar[key].orEmpty()
            assertTrue("EN missing or blank: $key", enVal.isNotBlank())
            assertTrue("AR missing or blank: $key", arVal.isNotBlank())
            assertFalse("EN leaked Arabic in $key: $enVal", arabicChar.containsMatchIn(enVal))
            assertFalse("AR leaked Latin in $key: $arVal", latinChar.containsMatchIn(arVal))
        }
    }

    // Mutants: always "both"; "both" although the phone says that Autostart is on; Autostart alone while the battery is open.
    @Test
    fun `the button asks only about what the phone doesn't tell by itself`() {
        fun asks(autostart: Int?, exempt: Boolean, opened: Boolean, confirmed: Boolean = false) =
            MiuiAutostartPolicy.evaluateBatteryStep("Redmi", exempt, autostart, autostartConfirmed = confirmed, batterySaverOpened = opened)
                .also { assertTrue("the parent's tap is needed", it.shouldOfferConfirmation && !it.isGranted) }.asksFor
        val on = MiuiAutostartPolicy.MODE_ALLOWED
        assertEquals("Autostart can be read", XiaomiAsk.NO_RESTRICTIONS, asks(on, exempt = false, opened = true))
        assertEquals("Android's list is no sign of the choice", XiaomiAsk.NO_RESTRICTIONS, asks(on, exempt = true, opened = true))
        assertEquals("only Autostart is missing", XiaomiAsk.AUTOSTART, asks(null, exempt = true, opened = false))
        assertEquals("neither can be read", XiaomiAsk.BOTH, asks(null, exempt = false, opened = false))
        assertEquals("neither can be read", XiaomiAsk.BOTH, asks(null, exempt = false, opened = true, confirmed = true))
        val off = MiuiAutostartPolicy.evaluateBatteryStep("Redmi", true, 1, batterySaverOpened = true, batterySaverConfirmed = true)
        assertFalse("read as off: no button at all", off.shouldOfferConfirmation || off.isGranted)
    }

    private fun sourceFile(relFromProject: String): String {
        val candidates = listOf(
            File(relFromProject),
            File("..", relFromProject),
            File("apps/child-android", relFromProject),
        )
        val file = candidates.firstOrNull { it.isFile }
            ?: error("Could not locate $relFromProject from ${File(".").absolutePath}")
        return file.readText()
    }

    private fun loadStrings(relFromProject: String): Map<String, String> {
        val candidates = listOf(
            File(relFromProject),
            File("..", relFromProject),
            File("apps/child-android", relFromProject),
        )
        val file = candidates.firstOrNull { it.isFile }
            ?: error("Could not locate $relFromProject from ${File(".").absolutePath}")
        val doc = DocumentBuilderFactory.newInstance().newDocumentBuilder().parse(file)
        val nodes = doc.getElementsByTagName("string")
        val map = LinkedHashMap<String, String>(nodes.length)
        for (i in 0 until nodes.length) {
            val el = nodes.item(i) as Element
            map[el.getAttribute("name")] = el.textContent
        }
        return map
    }
}
