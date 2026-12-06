package com.familyshield.agent.setup

import java.io.File
import javax.xml.parsers.DocumentBuilderFactory
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import org.w3c.dom.Element

/**
 * #1540: Once part 1 of OVERLAY (`Settings.canDrawOverlays`) is granted on Xiaomi/MIUI/HyperOS
 * (or any future OEM requiring a second overlay page), the step switches to "Part 2 of 2"
 * (background pop-ups) with its own one-line hint, button, and dedicated MIUI animated guide.
 */
class MiuiOverlayPart2_1540Test {

    @Test
    fun `overlayPhase distinguishes part 1, part 2 on second-page OEMs, and complete`() {
        // Mutant: returning PRIMARY_OVERLAY when canDrawOverlays is true keeps the identical part-1
        // title and button on screen after the first grant, making the parent think grant 1 failed.
        for (oem in listOf("Xiaomi", "Redmi", "POCO", "xiaomi")) {
            assertTrue("$oem must require a second overlay page", MiuiBackgroundPopupPolicy.requiresSecondOverlayPage(oem))
            assertEquals(
                OverlayStepPhase.PRIMARY_OVERLAY,
                MiuiBackgroundPopupPolicy.overlayPhase(oem, canDrawOverlays = false, secondPageGranted = false),
            )
            assertEquals(
                OverlayStepPhase.OEM_BACKGROUND_POPUP_PART2,
                MiuiBackgroundPopupPolicy.overlayPhase(oem, canDrawOverlays = true, secondPageGranted = false),
            )
            assertEquals(
                OverlayStepPhase.COMPLETE,
                MiuiBackgroundPopupPolicy.overlayPhase(oem, canDrawOverlays = true, secondPageGranted = true),
            )
        }

        // Non-second-page OEMs never enter OEM_BACKGROUND_POPUP_PART2.
        for (oem in listOf("Samsung", "Google", "Motorola", null)) {
            assertFalse("$oem should not require a second overlay page", MiuiBackgroundPopupPolicy.requiresSecondOverlayPage(oem))
            assertEquals(
                OverlayStepPhase.PRIMARY_OVERLAY,
                MiuiBackgroundPopupPolicy.overlayPhase(oem, canDrawOverlays = false, secondPageGranted = false),
            )
            assertEquals(
                OverlayStepPhase.COMPLETE,
                MiuiBackgroundPopupPolicy.overlayPhase(oem, canDrawOverlays = true, secondPageGranted = false),
            )
        }
    }

    @Test
    fun `PermissionGuideGate tracks part 2 guide separately from part 1 so part 2 plays once`() {
        // Mutant: using the same prefKey for part 1 and part 2 suppresses the MIUI Other permissions
        // guide because part 1 already marked "shown_OVERLAY" = true.
        assertNull(PermissionGuideGate.guideSubstep("OVERLAY", OverlayStepPhase.PRIMARY_OVERLAY))
        assertEquals(
            PermissionGuideGate.SUBSTEP_OVERLAY_PART2,
            PermissionGuideGate.guideSubstep("OVERLAY", OverlayStepPhase.OEM_BACKGROUND_POPUP_PART2),
        )
        assertNull(PermissionGuideGate.guideSubstep("OVERLAY", OverlayStepPhase.COMPLETE))
        assertNull(PermissionGuideGate.guideSubstep("BATTERY", OverlayStepPhase.OEM_BACKGROUND_POPUP_PART2))
        assertNull(PermissionGuideGate.guideSubstep("ACCESSIBILITY", OverlayStepPhase.OEM_BACKGROUND_POPUP_PART2))

        val part1Key = PermissionGuideGate.prefKey("OVERLAY", null)
        val part2Key = PermissionGuideGate.prefKey("OVERLAY", PermissionGuideGate.SUBSTEP_OVERLAY_PART2)
        assertEquals("OVERLAY", part1Key)
        assertEquals("OVERLAY_overlay_part2", part2Key)
        assertNotEquals(part1Key, part2Key)
    }

    @Test
    fun `PairingActivity, PermissionGuideActivity, guide html, and EN+AR strings wire part 2 cleanly`() {
        val pairing = locate("src/main/java/com/familyshield/agent/setup/PairingActivity.kt").readText()
        val guideActivity = locate("src/full/java/com/familyshield/agent/setup/PermissionGuideActivity.kt").readText()
        val guideHtml = locate("src/full/assets/permission_guide/guide.html").readText()

        assertTrue(pairing.contains("MiuiBackgroundPopupPolicy.isPart2BackgroundPopup(this)"))
        assertTrue(pairing.contains("R.string.overlay_part2_badge"))
        assertTrue(pairing.contains("R.string.overlay_part2_title"))
        assertTrue(pairing.contains("R.string.overlay_part2_why"))
        assertTrue(pairing.contains("R.string.overlay_part2_button"))
        assertTrue(pairing.contains("PermissionGuideGate.guideSubstep("))
        assertTrue(pairing.contains("PermissionGuideGate.EXTRA_SUBSTEP"))

        assertTrue(guideActivity.contains("PermissionGuideGate.EXTRA_SUBSTEP"))
        assertTrue(guideActivity.contains("appendQueryParameter(\"substep\", substep)"))

        assertTrue("guide.html must label part 1 consistently", guideHtml.contains("title: 'Part 1 of 2: display over other apps'"))
        assertTrue("guide.html must label part 2 consistently", guideHtml.contains("title: 'Part 2 of 2: background pop-ups and lock screen'"))
        assertTrue("guide.html must define overlay_part2 step", guideHtml.contains("id: 'overlay_part2'"))
        val part2Block = guideHtml.substringAfter("id: 'overlay_part2'").substringBefore("id: 'admin'")
        assertTrue(part2Block.contains("Other permissions"))
        assertTrue(part2Block.contains("Display pop-up windows while running in the background"))
        assertTrue(part2Block.contains("Show on Lock screen"))
        // #1550 UI/UX Bureau: Part 2 names both MIUI dialogs, each with its own caption.
        assertTrue(part2Block.contains("For background pop-ups, choose Always allow."))
        assertTrue(part2Block.contains("For the lock screen, choose Always allow."))
        assertTrue(guideHtml.contains("q.get('substep')"))
        assertTrue(guideHtml.contains("no-guide-for-substep"))

        val en = loadStrings("src/main/res/values/strings.xml")
        val ar = loadStrings("src/main/res/values-ar/strings.xml")
        val keys = listOf(
            "overlay_part2_badge",
            "overlay_part2_title",
            "overlay_part2_why",
            "overlay_part2_button",
        )
        for (key in keys) {
            val enVal = en[key].orEmpty()
            val arVal = ar[key].orEmpty()
            assertTrue("EN missing $key", enVal.isNotBlank())
            assertTrue("AR missing $key", arVal.isNotBlank())
            // The app's on-device label "OSRA" stays Latin in Arabic (Arabic Bureau 7451315703); nothing else may.
            assertFalse("AR $key must not leak Latin letters: $arVal", Regex("[A-Za-z]").containsMatchIn(arVal.replace("OSRA", "")))
        }
        assertTrue(en.getValue("overlay_part2_badge").contains("2 of 2"))
        assertTrue("AR badge must use Western digit 2", ar.getValue("overlay_part2_badge").contains("2"))
        assertFalse("AR badge must not use Eastern Arabic digits", Regex("[٠-٩]").containsMatchIn(ar.getValue("overlay_part2_badge")))
    }

    private fun loadStrings(relative: String): Map<String, String> {
        val doc = DocumentBuilderFactory.newInstance().newDocumentBuilder().parse(locate(relative))
        val nodes = doc.getElementsByTagName("string")
        return (0 until nodes.length)
            .map { nodes.item(it) as Element }
            .associate { it.getAttribute("name") to it.textContent }
    }

    private fun locate(relative: String): File {
        var dir: File? = File(System.getProperty("user.dir")).absoluteFile
        while (dir != null) {
            for (candidate in listOf(File(dir, relative), File(dir, "app/$relative"))) {
                if (candidate.isFile) return candidate
            }
            dir = dir.parentFile
        }
        throw AssertionError("Could not locate $relative from ${System.getProperty("user.dir")}")
    }
}
