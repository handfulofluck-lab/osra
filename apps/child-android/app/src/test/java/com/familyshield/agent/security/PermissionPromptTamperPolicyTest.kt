package com.familyshield.agent.security

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File

/**
 * Issue #1539: OSRA's own runtime permission prompt (comms, notifications, location, camera) must never
 * trip the tamper guard or alert the parent, even after a prior setup visit cached a PermissionController
 * management class (`ManagePermissionsActivity` / `AppPermissionsActivity` / `PermissionDetailsActivity`)
 * in `lastClassByPkg` — while a real child visit to App permissions still gates and alerts.
 *
 * Mutants:
 * - Return `cachedClassForForeground` unconditionally in `TamperScreenPolicy.resolveWindowClass` ->
 *   [management class seen first then runtime prompt classifies as none] fails.
 * - Drop the `ownPermissionPromptPending && isPermissionControllerPackage(packageName)` branch in
 *   `TamperScreenPolicy.classify` -> [osra launched permission prompt allows non-management controller dialogs] fails.
 * - Drop the `simpleName(windowClass) !in PERMISSION_MANAGEMENT_CLASSES` guard from that branch ->
 *   [osra launched permission prompt still gates permission management pages when location is active] fails.
 * - Apply `ownPermissionPromptPending` outside PermissionController packages ->
 *   [osra launched permission prompt never exempts settings or uninstall screens] fails.
 * - Keep `ownPermissionPromptPending` active after leaving OSRA and PermissionController ->
 *   [leaving osra and permission controller ends pending window so real child visit still gates] fails.
 * - Call `coverSharedProtectionScreens()` before updating `lastClassByPkg[eventPkg]` in
 *   `AccessibilityMonitorService` -> [accessibility monitor wiring updates class before cover and clears stale controller state] fails.
 * - Drop `TamperState.beginOwnPermissionPrompt()` or `endOwnPermissionPrompt()` from any `PairingActivity`
 *   runtime permission launcher -> [pairing activity wraps all runtime permission launchers with own prompt window] fails.
 */
class PermissionPromptTamperPolicyTest {

    private companion object {
        const val OWN_PKG = "com.osratech.child.full"
        const val PC_PKG = "com.google.android.permissioncontroller"
        const val MANAGE_CLS = "com.android.permissioncontroller.permission.ui.ManagePermissionsActivity"
        const val APP_PERMS_CLS = "com.android.permissioncontroller.permission.ui.AppPermissionsActivity"
        const val PERM_DETAILS_CLS = "com.android.permissioncontroller.permission.ui.PermissionDetailsActivity"
        const val GRANT_CLS = "com.android.permissioncontroller.permission.ui.GrantPermissionsActivity"
    }

    private fun classifyPc(
        windowClass: String?,
        texts: List<String> = listOf("Allow OSRA Kids to access your phone call logs?", "Allow", "Don't allow"),
        ourLocationActive: Boolean = true,
        ownPermissionPromptPending: Boolean = false,
        packageName: String = PC_PKG,
    ): TamperScreen = TamperScreenPolicy.classify(
        packageName = packageName,
        texts = texts,
        agentLabel = "OSRA Kids",
        adminLabel = "OSRA parental controls",
        agentPackage = OWN_PKG,
        ourAdminActive = true,
        windowClass = windowClass,
        ourLocationActive = ourLocationActive,
        ownPermissionPromptPending = ownPermissionPromptPending,
    )

    @Test
    fun `management class seen first then runtime prompt classifies as none`() {
        // Setup earlier visited ManagePermissionsActivity for background location, so lastClassByPkg held it.
        assertEquals(TamperScreen.PROTECTION_SETTINGS, classifyPc(windowClass = MANAGE_CLS))

        // Now GrantPermissionsActivity opens on TYPE_WINDOW_STATE_CHANGED; resolveWindowClass must take the
        // current event's class directly instead of returning the stale cached ManagePermissionsActivity.
        val resolved = TamperScreenPolicy.resolveWindowClass(
            foregroundPkg = PC_PKG,
            isWindowStateChanged = true,
            eventPkg = PC_PKG,
            eventClass = GRANT_CLS,
            cachedClassForForeground = MANAGE_CLS,
        )
        assertEquals(GRANT_CLS, resolved)
        assertEquals(TamperScreen.NONE, classifyPc(windowClass = resolved))
    }

    @Test
    fun `ime state change or content change still falls back to foreground cached class`() {
        val imeState = TamperScreenPolicy.resolveWindowClass(
            foregroundPkg = PC_PKG,
            isWindowStateChanged = true,
            eventPkg = "com.google.android.inputmethod.latin",
            eventClass = "android.inputmethodservice.SoftInputWindow",
            cachedClassForForeground = APP_PERMS_CLS,
        )
        assertEquals(APP_PERMS_CLS, imeState)

        val contentChange = TamperScreenPolicy.resolveWindowClass(
            foregroundPkg = PC_PKG,
            isWindowStateChanged = false,
            eventPkg = PC_PKG,
            eventClass = "android.widget.LinearLayout",
            cachedClassForForeground = APP_PERMS_CLS,
        )
        assertEquals(APP_PERMS_CLS, contentChange)
    }

    @Test
    fun `osra launched permission prompt allows non-management controller dialogs`() {
        val oemDialogClass = "com.android.permissioncontroller.permission.ui.CustomGrantDialogActivity"
        val dialogTextsWithFallbackVerb = listOf(
            "Allow OSRA Kids to access your phone call logs?",
            "Clear data or change permissions later in Settings.",
            "Allow",
            "Don't allow",
        )
        // Control proving the fallback verb actually classifies without the pending-prompt exemption
        // (so dropping the ownPermissionPromptPending branch kills this test instead of staying green).
        assertEquals(
            TamperScreen.APP_INFO,
            classifyPc(
                windowClass = oemDialogClass,
                texts = dialogTextsWithFallbackVerb,
                ownPermissionPromptPending = false,
            ),
        )
        for (cls in listOf(GRANT_CLS, oemDialogClass, null)) {
            assertEquals(
                "OSRA-launched non-management prompt must return NONE for $cls",
                TamperScreen.NONE,
                classifyPc(
                    windowClass = cls,
                    texts = dialogTextsWithFallbackVerb,
                    ownPermissionPromptPending = true,
                ),
            )
        }
    }

    @Test
    fun `osra launched permission prompt still gates permission management pages when location is active`() {
        for (cls in listOf(MANAGE_CLS, APP_PERMS_CLS, PERM_DETAILS_CLS)) {
            val screen = classifyPc(
                windowClass = cls,
                texts = listOf("OSRA Kids", "Location", "Allow all the time", "All OSRA Kids permissions"),
                ourLocationActive = true,
                ownPermissionPromptPending = true,
            )
            assertEquals(
                "PermissionController management class $cls must still return PROTECTION_SETTINGS while ownPermissionPromptPending is true",
                TamperScreen.PROTECTION_SETTINGS,
                screen,
            )
            assertTrue(
                "PermissionController management class $cls must still gate when PIN is configured",
                TamperScreenPolicy.shouldGuard(screen, pinConfigured = true, graceUntilMs = 0L, nowMs = 10_000L),
            )
            assertEquals(
                "Pre-grant management class $cls with ourLocationActive=false keeps existing NONE behavior",
                TamperScreen.NONE,
                classifyPc(
                    windowClass = cls,
                    texts = listOf("OSRA Kids", "Location", "Allow all the time"),
                    ourLocationActive = false,
                    ownPermissionPromptPending = true,
                ),
            )
        }
    }

    @Test
    fun `osra launched permission prompt never exempts settings or uninstall screens`() {
        assertEquals(
            TamperScreen.APP_INFO,
            TamperScreenPolicy.classify(
                packageName = "com.android.settings",
                texts = listOf("OSRA Kids", "Force stop", "Uninstall"),
                agentLabel = "OSRA Kids",
                adminLabel = "OSRA parental controls",
                agentPackage = OWN_PKG,
                ourAdminActive = true,
                windowClass = "com.android.settings.applications.InstalledAppDetails",
                ownPermissionPromptPending = true,
            ),
        )
        assertEquals(
            TamperScreen.UNINSTALL,
            TamperScreenPolicy.classify(
                packageName = "com.google.android.packageinstaller",
                texts = listOf("OSRA Kids", "Do you want to uninstall this app?"),
                agentLabel = "OSRA Kids",
                adminLabel = "OSRA parental controls",
                agentPackage = OWN_PKG,
                ourAdminActive = true,
                windowClass = "com.android.packageinstaller.UninstallerActivity",
                ownPermissionPromptPending = true,
            ),
        )
        assertEquals(
            TamperScreen.DEACTIVATE_ADMIN,
            TamperScreenPolicy.classify(
                packageName = "com.android.settings",
                texts = listOf("OSRA parental controls", "Deactivate this device admin app"),
                agentLabel = "OSRA Kids",
                adminLabel = "OSRA parental controls",
                agentPackage = OWN_PKG,
                ourAdminActive = true,
                windowClass = "com.android.settings.DeviceAdminAdd",
                ownPermissionPromptPending = true,
            ),
        )
    }

    @Test
    fun `leaving osra and permission controller ends pending window so real child visit still gates`() {
        // Returning to OSRA clears stale PermissionController classes, while keeping own prompt alive
        // during the brief handoff right before the OS dialog comes up.
        assertTrue(TamperScreenPolicy.shouldClearPermissionControllerClass(OWN_PKG))
        assertFalse(TamperScreenPolicy.shouldEndOwnPermissionPrompt(OWN_PKG, OWN_PKG))

        // Inside PermissionController itself, neither clears.
        assertFalse(TamperScreenPolicy.shouldClearPermissionControllerClass(PC_PKG))
        assertFalse(TamperScreenPolicy.shouldEndOwnPermissionPrompt(PC_PKG, OWN_PKG))

        // Leaving for Launcher or Settings ends both the cached PermissionController class and the
        // pending own-prompt window immediately.
        assertTrue(TamperScreenPolicy.shouldClearPermissionControllerClass("com.miui.home"))
        assertTrue(TamperScreenPolicy.shouldEndOwnPermissionPrompt("com.miui.home", OWN_PKG))
        assertTrue(TamperScreenPolicy.shouldEndOwnPermissionPrompt("com.android.settings", OWN_PKG))

        // A real child visit to App permissions then runs with ownPermissionPromptPending = false and gates.
        for (cls in listOf(MANAGE_CLS, APP_PERMS_CLS, PERM_DETAILS_CLS)) {
            val screen = classifyPc(
                windowClass = cls,
                texts = listOf("OSRA Kids", "Location", "Allowed all the time"),
                ourLocationActive = true,
                ownPermissionPromptPending = false,
            )
            assertEquals("real child visit to $cls must still classify as PROTECTION_SETTINGS", TamperScreen.PROTECTION_SETTINGS, screen)
            assertTrue(
                "real child visit to $cls must still gate when PIN is configured",
                TamperScreenPolicy.shouldGuard(screen, pinConfigured = true, graceUntilMs = 0L, nowMs = 10_000L),
            )
        }
    }

    @Test
    fun `own permission prompt window is bounded by timeout`() {
        assertFalse(TamperState.isOwnPermissionPromptActive(untilMs = 0L, nowMs = 1_000L))
        assertTrue(TamperState.isOwnPermissionPromptActive(untilMs = 61_000L, nowMs = 60_999L))
        assertFalse(TamperState.isOwnPermissionPromptActive(untilMs = 61_000L, nowMs = 61_000L))
        assertFalse(TamperState.isOwnPermissionPromptActive(untilMs = 61_000L, nowMs = 65_000L))
    }

    @Test
    fun `accessibility monitor wiring updates class before cover and clears stale controller state`() {
        val service = sourceFile("app/src/main/java/com/familyshield/agent/services/AccessibilityMonitorService.kt")

        val trackIdx = service.indexOf("event.className?.toString()?.let { lastClassByPkg[eventPkg] = it }")
        val coverCallIdx = service.indexOf(") coverSharedProtectionScreens()")
        assertTrue("lastClassByPkg is updated before coverSharedProtectionScreens() runs", trackIdx in 1 until coverCallIdx)

        val ownBranch = service.substringAfter("if (eventPkg == packageName) {", missingDelimiterValue = "")
            .substringBefore("val snapshot = windowSnapshot()", missingDelimiterValue = "")
        assertTrue("returning to OSRA evicts stale PermissionController classes", ownBranch.contains("clearPermissionControllerClasses()"))

        val guard = service.substringAfter("private fun guardProtectionScreens(", missingDelimiterValue = "")
            .substringBefore("private fun stepIn(", missingDelimiterValue = "")
        assertTrue("guard clears stale PermissionController classes when leaving it", guard.contains("TamperScreenPolicy.shouldClearPermissionControllerClass(latchPkg)"))
        assertTrue("guard ends pending own-prompt window when leaving OSRA/PermissionController", guard.contains("TamperScreenPolicy.shouldEndOwnPermissionPrompt(latchPkg, packageName)"))
        assertTrue("guard passes ownPermissionPromptPending to classify", guard.contains("ownPermissionPromptPending = TamperState.hasPendingOwnPermissionPrompt()"))

        val cover = service.substringAfter("private fun coverSharedProtectionScreens(", missingDelimiterValue = "")
            .substringBefore("private fun clearPermissionControllerClasses(", missingDelimiterValue = "")
        assertTrue("cover path passes ownPermissionPromptPending to classify", cover.contains("ownPermissionPromptPending = TamperState.hasPendingOwnPermissionPrompt()"))
    }

    @Test
    fun `pairing activity wraps all runtime permission launchers with own prompt window`() {
        val pairing = sourceFile("app/src/main/java/com/familyshield/agent/setup/PairingActivity.kt")
        assertFalse(
            "no raw commsPermissionLauncher.launch outside launchCommsPermissions",
            pairing.substringAfter("private fun onCommsPermissionsResult(").contains("commsPermissionLauncher.launch("),
        )
        assertFalse(
            "no raw backgroundLocationLauncher.launch outside launchBackgroundLocationPermission",
            pairing.substringAfter("private fun launchBackgroundLocationPermission(")
                .substringAfter("}")
                .contains("backgroundLocationLauncher.launch("),
        )
        assertTrue("launchCommsPermissions begins own prompt window", pairing.substringAfter("private fun launchCommsPermissions(").substringBefore("}").contains("TamperState.beginOwnPermissionPrompt()"))
        assertTrue("onCommsPermissionsResult ends own prompt window", pairing.substringAfter("private fun onCommsPermissionsResult(").substringBefore("}").contains("TamperState.endOwnPermissionPrompt()"))
        assertTrue("requestLocationPermission begins own prompt window", pairing.substringAfter("private fun requestLocationPermission(").substringBefore("private fun startLocationServiceIfPermitted(").contains("TamperState.beginOwnPermissionPrompt()"))
        assertTrue("launchBackgroundLocationPermission begins own prompt window", pairing.substringAfter("private fun launchBackgroundLocationPermission(").substringBefore("}").contains("TamperState.beginOwnPermissionPrompt()"))
        assertTrue("locationPermissionLauncher callback ends own prompt window", pairing.substringAfter("private val locationPermissionLauncher =").substringBefore("private val backgroundLocationLauncher =").contains("TamperState.endOwnPermissionPrompt()"))
        assertTrue("backgroundLocationLauncher callback ends own prompt window", pairing.substringAfter("private val backgroundLocationLauncher =").substringBefore("private fun launchBackgroundLocationPermission(").contains("TamperState.endOwnPermissionPrompt()"))
    }

    private fun sourceFile(relative: String): String {
        var dir: File? = File(System.getProperty("user.dir")).absoluteFile
        while (dir != null) {
            val candidate = File(dir, relative)
            if (candidate.isFile) return candidate.readText()
            dir = dir.parentFile
        }
        throw AssertionError("could not find $relative from ${System.getProperty("user.dir")}")
    }
}
