package com.familyshield.agent.setup

import com.familyshield.agent.security.UninstallAlertNotifier
import java.io.File
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * #1647 Part 2 (Items B & C — Re-pair confirm dialog + unpaired_by_parent_pin alert before clearPairing).
 */
class RepairHandoff1647Test {

    @Test
    fun `unpaired alert carries critical tamper severity, localized keys, fingerprint, and dedupe key`() {
        val alert = UninstallAlertNotifier.buildUnpairedAlert(
            childId = "child-1",
            deviceId = "dev-1",
            eventAtMs = 1_765_450_000_000L,
            deviceFingerprint = "f".repeat(64),
        )
        assertEquals("critical", alert.severity)
        assertEquals("tamper", alert.category)
        assertEquals("unpaired_by_parent_pin", alert.metadata["type"])
        assertEquals("alertTitleUnpairedByParentPin", alert.metadata["titleKey"])
        assertEquals("alertBodyUnpairedByParentPin", alert.metadata["bodyKey"])
        assertEquals("f".repeat(64), alert.metadata["deviceFingerprint"])
        assertEquals("dev-1|unpaired_by_parent_pin|1765450000000", alert.dedupeKey)
        assertNull(UninstallAlertNotifier.unpairedDedupeKey(null, 1_000L))
        assertNull(UninstallAlertNotifier.unpairedDedupeKey("dev-1", 0L))
    }

    @Test
    fun `PairingActivity confirms Re-pair and posts unpaired alert before clearPairing`() {
        val activity = readSource("src/main/java/com/familyshield/agent/setup/PairingActivity.kt")
        val repairBlock = activity.substringAfter("requirePin(TamperGuardActivity.REASON_REPAIR) {", "")
            .substringBefore("status_remove_protection", "")
        assertTrue("Re-pair must show confirm dialog", repairBlock.contains("R.string.repair_confirm_title"))
        assertTrue("Re-pair must explain protection stops", repairBlock.contains("R.string.repair_confirm_body"))
        val notifyIdx = repairBlock.indexOf("postUnpairedByParentPinBeforeClear(applicationContext)")
        val clearIdx = repairBlock.indexOf("settings.clearPairing()")
        assertTrue("unpaired_by_parent_pin must be awaited before clearPairing", notifyIdx in 0 until clearIdx)
    }

    @Test
    fun `re-pair confirm strings exist in all 7 locales`() {
        val keys = listOf(
            "repair_confirm_title",
            "repair_confirm_body",
            "repair_confirm_proceed",
            "repair_confirm_cancel",
        )
        val dirs = listOf("values", "values-ar", "values-fr", "values-in", "values-ms", "values-tr", "values-ur")
        for (dir in dirs) {
            val xml = readSource("src/main/res/$dir/strings.xml")
            for (key in keys) {
                assertTrue("$dir/strings.xml missing $key", xml.contains("name=\"$key\""))
            }
        }
    }

    private fun readSource(path: String): String {
        val candidates = listOf(File(path), File("app/$path"), File("apps/child-android/app/$path"))
        return candidates.first { it.exists() }.readText()
    }
}
