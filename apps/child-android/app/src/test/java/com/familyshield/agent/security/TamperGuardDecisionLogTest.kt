package com.familyshield.agent.security

import java.io.File
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * #1206 (7607083461, Redmi Child Full 1688 false "uninstall" alert on closing `UsbDetailsActivity`):
 *
 * 1. Every tamper-guard classification carries structured zero-PII provenance ([TamperMatchRule],
 *    `ruleKind = class|words|none`, symbolic `wordList`, and simple `windowClass`) so logcat explains
 *    why `TamperGuardTaskActivity` launched without ever logging raw screen text.
 * 2. During a closing-Settings window transition (`UsbDetailsActivity` destroyed while the underlying
 *    app becomes `rootInActiveWindow`), `guardProtectionScreens` refuses to classify a foreign package's
 *    view tree under `com.android.settings` ([TamperScreenPolicy.shouldClassifyWindowRoot]).
 *
 * Mutants covered:
 * - M-T1: return `true` unconditionally in `shouldClassifyWindowRoot` -> closing-Settings transition
 *         replay fails (`foreign root package during closing UsbDetailsActivity is rejected`).
 * - M-T2: include raw `texts` in `formatGuardDecisionLog` -> canary zero-PII log assertion fails.
 * - M-T3: revert `guardProtectionScreens` to bare `rootInActiveWindow` or drop `formatGuardDecisionLog` ->
 *         service wiring test fails.
 * - M-T4: remove `UsbDetailsActivity` / `UsbModeChooserActivity` / `UsbDefaultActivity` from `NEVER_CLASSES` ->
 *         USB chooser immunity test fails.
 */
class TamperGuardDecisionLogTest {

    private val agentLabel = "OSRA"
    private val adminLabel = "OSRA parental controls"
    private val agentPackage = "com.osratech.child.full"
    private val serviceDescription = "Monitors app usage and protects child safety settings."

    @Test
    fun `classifies class-matched and word-matched tamper screens with exact ruleKind and symbolic wordList`() {
        // Class match: UninstallerActivity
        val uninstallByClass = TamperScreenPolicy.classifyWithReason(
            packageName = "com.google.android.packageinstaller",
            texts = listOf("OSRA", "Do you want to uninstall this app?"),
            agentLabel = agentLabel,
            adminLabel = adminLabel,
            agentPackage = agentPackage,
            ourAdminActive = true,
            windowClass = "com.android.packageinstaller.UninstallerActivity",
        )
        assertEquals(TamperScreen.UNINSTALL, uninstallByClass.screen)
        assertEquals("class", uninstallByClass.ruleKind)
        assertEquals(TamperMatchRule.CLASS_UNINSTALL, uninstallByClass.rule)
        assertNull(uninstallByClass.wordList)

        // Word match: Settings window naming OSRA + uninstall verb without force-stop verb
        val uninstallByWords = TamperScreenPolicy.classifyWithReason(
            packageName = "com.android.settings",
            texts = listOf("App details", "OSRA", "Uninstall"),
            agentLabel = agentLabel,
            adminLabel = adminLabel,
            agentPackage = agentPackage,
            ourAdminActive = true,
            windowClass = "com.android.settings.SubSettings",
        )
        assertEquals(TamperScreen.UNINSTALL, uninstallByWords.screen)
        assertEquals("words", uninstallByWords.ruleKind)
        assertEquals(TamperMatchRule.WORDS_UNINSTALL, uninstallByWords.rule)
        assertEquals("UNINSTALL_VERBS", uninstallByWords.wordList)

        // Class match: DeviceAdminAdd
        val adminByClass = TamperScreenPolicy.classifyWithReason(
            packageName = "com.android.settings",
            texts = listOf(adminLabel, "Deactivate"),
            agentLabel = agentLabel,
            adminLabel = adminLabel,
            agentPackage = agentPackage,
            ourAdminActive = true,
            windowClass = "com.android.settings.applications.specialaccess.deviceadmin.DeviceAdminAdd",
        )
        assertEquals(TamperScreen.DEACTIVATE_ADMIN, adminByClass.screen)
        assertEquals("class", adminByClass.ruleKind)
        assertEquals(TamperMatchRule.CLASS_ADMIN, adminByClass.rule)
        assertNull(adminByClass.wordList)

        // Word match: admin words + deactivate verbs
        val adminByWords = TamperScreenPolicy.classifyWithReason(
            packageName = "com.android.settings",
            texts = listOf(agentLabel, "Device admin app", "Deactivate"),
            agentLabel = agentLabel,
            adminLabel = adminLabel,
            agentPackage = agentPackage,
            ourAdminActive = true,
            windowClass = "com.android.settings.SubSettings",
        )
        assertEquals(TamperScreen.DEACTIVATE_ADMIN, adminByWords.screen)
        assertEquals("words", adminByWords.ruleKind)
        assertEquals(TamperMatchRule.WORDS_ADMIN_DEACTIVATE, adminByWords.rule)
        assertEquals("ADMIN_WORDS+DEACTIVATE_VERBS", adminByWords.wordList)

        // Word match: special access overlay
        val overlayByWords = TamperScreenPolicy.classifyWithReason(
            packageName = "com.android.settings",
            texts = listOf(agentLabel, "Display over other apps"),
            agentLabel = agentLabel,
            adminLabel = adminLabel,
            agentPackage = agentPackage,
            ourAdminActive = true,
            windowClass = "com.android.settings.SubSettings",
            ourSpecialAccess = setOf(TamperScreenPolicy.SpecialAccess.OVERLAY),
        )
        assertEquals(TamperScreen.SPECIAL_ACCESS, overlayByWords.screen)
        assertEquals("words", overlayByWords.ruleKind)
        assertEquals(TamperMatchRule.WORDS_SPECIAL_ACCESS, overlayByWords.rule)
        assertEquals("SPECIAL_ACCESS_WORDS.OVERLAY", overlayByWords.wordList)

        // Our own notice page, known by our own texts (mutant: a page text as the word list -> fails)
        val ownNotice = TamperScreenPolicy.classifyWithReason(
            packageName = "com.android.settings",
            texts = listOf(agentLabel, "What OSRA checks"),
            agentLabel = agentLabel,
            adminLabel = adminLabel,
            agentPackage = agentPackage,
            ourAdminActive = true,
            windowClass = "com.android.settings.SubSettings",
            ourSpecialAccess = setOf(TamperScreenPolicy.SpecialAccess.OWN_NOTICES),
            ownNoticeName = "What OSRA checks",
        )
        assertEquals(TamperScreen.SPECIAL_ACCESS, ownNotice.screen)
        assertEquals("words", ownNotice.ruleKind)
        assertEquals(TamperMatchRule.WORDS_SPECIAL_ACCESS, ownNotice.rule)
        assertEquals("OWN_NOTICE_TEXTS", ownNotice.wordList)

        // Word match: service description
        val serviceDesc = TamperScreenPolicy.classifyWithReason(
            packageName = "com.android.settings",
            texts = listOf(agentLabel, serviceDescription),
            agentLabel = agentLabel,
            adminLabel = adminLabel,
            agentPackage = agentPackage,
            ourAdminActive = true,
            windowClass = "com.android.settings.SubSettings",
            agentServiceDescription = serviceDescription,
        )
        assertEquals(TamperScreen.PROTECTION_SETTINGS, serviceDesc.screen)
        assertEquals("words", serviceDesc.ruleKind)
        assertEquals(TamperMatchRule.SERVICE_DESCRIPTION_TEXT, serviceDesc.rule)
        assertEquals("SERVICE_DESCRIPTION", serviceDesc.wordList)

        // Plain USB page without uninstall/admin/app-info words -> NONE
        val plainUsb = TamperScreenPolicy.classifyWithReason(
            packageName = "com.android.settings",
            texts = listOf("USB Preferences", "Use USB for", "File Transfer", "No data transfer"),
            agentLabel = agentLabel,
            adminLabel = adminLabel,
            agentPackage = agentPackage,
            ourAdminActive = true,
            windowClass = "com.android.settings.Settings\$UsbDetailsActivity",
        )
        assertEquals(TamperScreen.NONE, plainUsb.screen)
        assertEquals("none", plainUsb.ruleKind)
        assertEquals(TamperMatchRule.NONE, plainUsb.rule)
        assertNull(plainUsb.wordList)
    }

    @Test
    fun `formatGuardDecisionLog includes screen, class, rule, and wordList with zero raw screen text PII`() {
        val sampleText = "private child screen text sample"
        val classification = TamperScreenPolicy.classifyWithReason(
            packageName = "com.android.settings",
            texts = listOf(sampleText, agentLabel, "Uninstall"),
            agentLabel = agentLabel,
            adminLabel = adminLabel,
            agentPackage = agentPackage,
            ourAdminActive = true,
            windowClass = "com.android.settings.SubSettings",
        )
        val line = TamperScreenPolicy.formatGuardDecisionLog(
            classification = classification,
            packageName = "com.android.settings",
            rootPackageName = "com.android.settings",
            windowClass = "com.android.settings.SubSettings",
            source = "active",
        )

        assertTrue(line.contains("source=active"))
        assertTrue(line.contains("screen=UNINSTALL"))
        assertTrue(line.contains("pkg=com.android.settings"))
        assertTrue(line.contains("rootPkg=com.android.settings"))
        assertTrue(line.contains("windowClass=SubSettings"))
        assertTrue(line.contains("ruleKind=words"))
        assertTrue(line.contains("rule=WORDS_UNINSTALL"))
        assertTrue(line.contains("wordList=UNINSTALL_VERBS"))
        assertFalse("raw screen text must never enter the guard decision log", line.contains(sampleText))
        assertFalse("raw screen text must never enter the guard decision log", line.contains(agentLabel))
    }

    @Test
    fun `USB chooser activities launched on USB_STATE are never classified as uninstall or tamper screens`() {
        // Redmi 13:38 (#1206 7617798274): plugging/unplugging a charger launches Settings USB chooser pages.
        // Even if OSRA and an uninstall verb appear in the hierarchy, USB chooser classes are never guarded.
        val usbClasses = listOf(
            "com.android.settings.Settings\$UsbDetailsActivity",
            "com.android.settings.connecteddevice.usb.UsbDetailsActivity",
            "com.android.settings.deviceinfo.UsbModeChooserActivity",
            "com.android.settings.Settings\$UsbDefaultActivity",
        )
        for (cls in usbClasses) {
            val res = TamperScreenPolicy.classifyWithReason(
                packageName = "com.android.settings",
                texts = listOf("USB Preferences", agentLabel, "Uninstall"),
                agentLabel = agentLabel,
                adminLabel = adminLabel,
                agentPackage = agentPackage,
                ourAdminActive = true,
                windowClass = cls,
            )
            assertEquals("USB chooser $cls must never classify as tamper", TamperScreen.NONE, res.screen)
            assertEquals("none", res.ruleKind)
            assertEquals(TamperMatchRule.NONE, res.rule)
        }

        // Control: generic Settings SubSettings with OSRA + Uninstall still guards normally.
        val control = TamperScreenPolicy.classifyWithReason(
            packageName = "com.android.settings",
            texts = listOf(agentLabel, "Uninstall"),
            agentLabel = agentLabel,
            adminLabel = adminLabel,
            agentPackage = agentPackage,
            ourAdminActive = true,
            windowClass = "com.android.settings.SubSettings",
        )
        assertEquals(TamperScreen.UNINSTALL, control.screen)
        assertEquals(TamperMatchRule.WORDS_UNINSTALL, control.rule)
    }

    @Test
    fun `closing UsbDetailsActivity transition rejects foreign active root package without weakening matching roots`() {
        // Replay of 04:44:58.881 -> 04:44:58.986 Redmi transition: closing Settings UsbDetailsActivity
        // hands focus to the underlying app (Play Store / MIUI launcher) before rootInActiveWindow is read.
        assertFalse(
            "must refuse foreign Play Store root under closing com.android.settings",
            TamperScreenPolicy.shouldClassifyWindowRoot("com.android.settings", "com.android.vending"),
        )
        assertFalse(
            "must refuse foreign MIUI launcher root under closing com.android.settings",
            TamperScreenPolicy.shouldClassifyWindowRoot("com.android.settings", "com.miui.home"),
        )
        assertFalse(
            "must refuse foreign IME root directly (caller scans windows for expectedPkg instead)",
            TamperScreenPolicy.shouldClassifyWindowRoot("com.android.settings", "com.google.android.inputmethod.latin"),
        )
        assertFalse(
            "blank expected package is never classified",
            TamperScreenPolicy.shouldClassifyWindowRoot("", "com.android.settings"),
        )

        // Genuine Settings root (or framework-omitted null root package) still classifies normally.
        assertTrue(
            "matching Settings root must still be classified",
            TamperScreenPolicy.shouldClassifyWindowRoot("com.android.settings", "com.android.settings"),
        )
        assertTrue(
            "null root package fallback preserves classification when framework omits node package",
            TamperScreenPolicy.shouldClassifyWindowRoot("com.android.settings", null),
        )

        val skipLine = TamperScreenPolicy.formatGuardTransitionSkipLog(
            expectedPackage = "com.android.settings",
            activeRootPackage = "com.android.vending",
            windowClass = "com.android.settings.Settings\$UsbDetailsActivity",
        )
        assertEquals(
            "guard_skip reason=root_pkg_mismatch pkg=com.android.settings activeRootPkg=com.android.vending windowClass=UsbDetailsActivity",
            skipLine,
        )
    }

    @Test
    fun `AccessibilityMonitorService wires rootForProtectionPackage and zero-PII decision logging on both guard paths`() {
        val service = sourceFile("app/src/main/java/com/familyshield/agent/services/AccessibilityMonitorService.kt")
        val guard = service.substringAfter("private fun guardProtectionScreens(", missingDelimiterValue = "")
            .substringBefore("private fun rootForProtectionPackage(", missingDelimiterValue = "")
        val rootHelper = service.substringAfter("private fun rootForProtectionPackage(", missingDelimiterValue = "")
            .substringBefore("private fun agentLabels(", missingDelimiterValue = "")
        val cover = service.substringAfter("private fun coverSharedProtectionScreens(", missingDelimiterValue = "")
            .substringBefore("private fun clearPermissionControllerClasses(", missingDelimiterValue = "")

        assertTrue("guardProtectionScreens must use rootForProtectionPackage(pkg)", guard.contains("rootForProtectionPackage(pkg)"))
        assertFalse(
            "guardProtectionScreens must not classify bare rootInActiveWindow without package validation",
            guard.contains("val root = rootInActiveWindow"),
        )
        assertTrue(
            "guardProtectionScreens must log zero-PII transition skips on root mismatch",
            guard.contains("TamperScreenPolicy.formatGuardTransitionSkipLog("),
        )
        assertTrue(
            "guardProtectionScreens must call classifyWithReason",
            guard.contains("TamperScreenPolicy.classifyWithReason("),
        )
        assertTrue(
            "guardProtectionScreens must log zero-PII decision provenance",
            guard.contains("TamperScreenPolicy.formatGuardDecisionLog("),
        )
        assertTrue(
            "rootForProtectionPackage must validate via shouldClassifyWindowRoot and scan windows fallback",
            rootHelper.contains("TamperScreenPolicy.shouldClassifyWindowRoot(") &&
                rootHelper.contains("window.type == AccessibilityWindowInfo.TYPE_APPLICATION"),
        )
        assertTrue(
            "coverSharedProtectionScreens must also call classifyWithReason and log decision provenance",
            cover.contains("TamperScreenPolicy.classifyWithReason(") &&
                cover.contains("TamperScreenPolicy.formatGuardDecisionLog("),
        )
    }

    private fun sourceFile(relative: String): String {
        var dir: File? = File(System.getProperty("user.dir") ?: ".").absoluteFile
        while (dir != null) {
            val candidate = File(dir, relative)
            if (candidate.isFile) return candidate.readText()
            dir = dir.parentFile
        }
        throw AssertionError("could not find $relative from ${System.getProperty("user.dir")}")
    }
}
