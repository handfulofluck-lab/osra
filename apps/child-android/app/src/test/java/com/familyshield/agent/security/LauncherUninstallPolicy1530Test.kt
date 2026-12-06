package com.familyshield.agent.security

import java.io.File
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * #1530 (Ahmed, Redmi, child 1517): the MIUI / HyperOS launcher uninstalls silently, so no package-installer window
 * opens and the guard never stepped in. Rows below name the mutant each one catches.
 */
class LauncherUninstallPolicy1530Test {

    private val labels = listOf("OSRA")
    private val miui = "com.miui.home"

    // ---- signal 1: the launcher's confirmation dialog ------------------------------------------------------------

    /** Mutant: drop the one-text rule, or drop com.miui.home from LAUNCHER_PACKAGES. */
    @Test
    fun `MIUI confirmation naming us is a launcher uninstall in English and Arabic`() {
        assertEquals(
            TamperScreen.LAUNCHER_UNINSTALL,
            LauncherUninstallPolicy.classifyWindow(miui, listOf("Uninstall “OSRA”?", "Cancel", "Uninstall"), labels),
        )
        assertEquals(
            TamperScreen.LAUNCHER_UNINSTALL,
            LauncherUninstallPolicy.classifyWindow(miui, listOf("هل تريد إلغاء تثبيت \"OSRA\"؟", "إلغاء", "إلغاء التثبيت"), labels),
        )
    }

    /** Mutant: accept label and verb in separate texts without the dialog-class condition. */
    @Test
    fun `the home screen with our icon and an Uninstall drop target is not a tamper screen`() {
        val home = listOf("Phone", "OSRA", "YouTube", "Uninstall", "App info")
        assertEquals(TamperScreen.NONE, LauncherUninstallPolicy.classifyWindow(miui, home, labels, "com.miui.home.launcher.Launcher"))
        // The same texts in a dialog class do count: title "OSRA", button "Uninstall".
        assertEquals(
            TamperScreen.LAUNCHER_UNINSTALL,
            LauncherUninstallPolicy.classifyWindow(miui, listOf("OSRA", "Cancel", "Uninstall"), labels, "android.app.AlertDialog"),
        )
    }

    /** Mutant: forget the "names us" check, so every app's uninstall dialog is gated. */
    @Test
    fun `another app's uninstall dialog is not ours`() {
        assertEquals(
            TamperScreen.NONE,
            LauncherUninstallPolicy.classifyWindow(miui, listOf("Uninstall “YouTube”?", "Cancel", "Uninstall"), labels, "android.app.AlertDialog"),
        )
    }

    /** Mutant: treat any package as a launcher. */
    @Test
    fun `a non-launcher package is never classified here`() {
        assertEquals(
            TamperScreen.NONE,
            LauncherUninstallPolicy.classifyWindow("com.whatsapp", listOf("Uninstall “OSRA”?"), labels),
        )
    }

    @Test
    fun `launchers of the major makers are listed`() {
        for (pkg in listOf(
            "com.miui.home", "com.mi.android.globallauncher", "com.oppo.launcher", "com.bbk.launcher2",
            "com.huawei.android.launcher", "com.hihonor.android.launcher", "com.transsion.XOSLauncher",
            "com.sec.android.app.launcher", "com.google.android.apps.nexuslauncher",
        )) assertTrue(pkg, LauncherUninstallPolicy.isLauncher(pkg))
    }

    // ---- signal 2: long-press on our icon, then "Uninstall" ------------------------------------------------------

    /** Mutant: arm on any long-press, or fire on any tap. */
    @Test
    fun `long-press on our icon then Uninstall steps in`() {
        val t = LauncherUninstallTracker()
        t.onLongClick(miui, listOf("OSRA"), labels, 1_000)
        assertEquals(TamperScreen.NONE, t.onClick(miui, listOf("App info"), 2_000))
        assertEquals(TamperScreen.LAUNCHER_UNINSTALL, t.onClick(miui, listOf("Uninstall"), 3_000))
        // Disarmed after firing.
        assertEquals(TamperScreen.NONE, t.onClick(miui, listOf("Uninstall"), 3_500))
    }

    @Test
    fun `long-press on another icon never arms, and a later one disarms`() {
        val t = LauncherUninstallTracker()
        t.onLongClick(miui, listOf("YouTube"), labels, 1_000)
        assertEquals(TamperScreen.NONE, t.onClick(miui, listOf("Uninstall"), 2_000))
        t.onLongClick(miui, listOf("OSRA"), labels, 3_000)
        t.onLongClick(miui, listOf("YouTube"), labels, 4_000)
        assertEquals(TamperScreen.NONE, t.onClick(miui, listOf("Uninstall"), 5_000))
    }

    /** Mutant: drop the time window. */
    @Test
    fun `an Uninstall tap after the window is not attributed to us`() {
        val t = LauncherUninstallTracker(windowMs = 15_000)
        t.onLongClick(miui, listOf("OSRA"), labels, 1_000)
        assertEquals(TamperScreen.NONE, t.onClick(miui, listOf("Uninstall"), 1_000 + 15_001))
    }

    @Test
    fun `a tap in another package does not fire but does not disarm`() {
        val t = LauncherUninstallTracker()
        t.onLongClick(miui, listOf("OSRA"), labels, 1_000)
        assertEquals(TamperScreen.NONE, t.onClick("com.whatsapp", listOf("Uninstall"), 2_000))
        assertEquals(TamperScreen.LAUNCHER_UNINSTALL, t.onClick(miui, listOf("إلغاء التثبيت"), 3_000))
    }

    @Test
    fun `menu item and icon matching are strict`() {
        assertTrue(LauncherUninstallPolicy.isUninstallItem("Uninstall"))
        assertTrue(LauncherUninstallPolicy.isUninstallItem("Delete"))
        assertFalse(LauncherUninstallPolicy.isUninstallItem("Remove ads from this app and support the developer"))
        // Kimi-Mac F1 (7455879885): a bare "Remove" is shortcut removal on One UI / Pixel, never an uninstall.
        assertFalse(LauncherUninstallPolicy.isUninstallItem("Remove"))
        assertFalse(LauncherUninstallPolicy.isUninstallItem("Remove OSRA"))
        assertFalse(LauncherUninstallPolicy.isUninstallItem("إزالة"))
        assertTrue(LauncherUninstallPolicy.isUninstallItem("Remove app"))
        assertTrue(LauncherUninstallPolicy.isUninstallItem("حذف"))
        assertFalse(LauncherUninstallPolicy.isUninstallItem("App info"))
        assertTrue(LauncherUninstallPolicy.isOurIcon("OSRA", labels))
        assertTrue(LauncherUninstallPolicy.isOurIcon("OSRA, 2 notifications", labels))
        assertFalse(LauncherUninstallPolicy.isOurIcon("OSRAMAX", labels))
        assertFalse(LauncherUninstallPolicy.isOurIcon("YouTube", labels))
    }

    // ---- wiring --------------------------------------------------------------------------------------------------

    private fun sourceFile(relative: String): String {
        var dir: File? = File(System.getProperty("user.dir") ?: ".").absoluteFile
        while (dir != null) {
            val candidate = File(dir, relative)
            if (candidate.isFile) return candidate.readText()
            dir = dir.parentFile
        }
        error("not found: $relative")
    }

    /** Mutant: drop the event types from the config, or route taps past the launcher handler. */
    @Test
    fun `the service subscribes to taps and hands them to the launcher guard`() {
        val config = sourceFile("app/src/main/res/xml/accessibility_config.xml")
        assertTrue(config.contains("typeViewClicked"))
        assertTrue(config.contains("typeViewLongClicked"))
        val service = sourceFile("app/src/main/java/com/familyshield/agent/services/AccessibilityMonitorService.kt")
        assertTrue(service.contains("onLauncherViewEvent(event)"))
        assertTrue(service.contains("LauncherUninstallPolicy.classifyWindow("))
        assertTrue(service.contains("stepIn(screen, pkg, now)"))
    }

    @Test
    fun `the parent reads a plain label`() {
        assertEquals("uninstall from the home screen", GuardAttemptWindow.label("launcher_uninstall"))
    }
}
