package com.familyshield.agent.location

import com.familyshield.agent.enforcement.EssentialPackages
import com.familyshield.agent.enforcement.PackageFacts
import com.familyshield.agent.enforcement.VisibleWindow
import com.familyshield.agent.enforcement.WindowBounds
import com.familyshield.agent.enforcement.WindowLayout
import com.familyshield.agent.enforcement.WindowSnapshot
import com.familyshield.agent.security.TamperAlertDedupe
import com.familyshield.agent.security.TamperAlertWorker
import com.familyshield.agent.security.TamperScreen
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File

class LocationOffPolicyTest {

    private val ownPkg = EssentialPackages.OWN_PACKAGE
    private val fakeFacts = object : PackageFacts {
        override fun isSystemApp(pkg: String): Boolean =
            pkg.startsWith("com.android.") || pkg.startsWith("com.samsung.android.") || pkg == "com.google.android.gms"
        override fun homePackages(): Set<String> = setOf("com.sec.android.app.launcher")
        override fun dialerRoleHolders(): Set<String> = setOf("com.samsung.android.dialer", "com.samsung.android.emergency")
    }

    @Test
    fun `transitions ignore unpaired, incomplete setup, and paused consent`() {
        assertEquals(
            LocationOffPolicy.Transition.NotActive,
            LocationOffPolicy.evaluateTransition(
                previouslyOff = false,
                locationEnabled = false,
                paired = false,
                setupCompleted = true,
                consentPaused = false,
                nowMs = 1_000L,
            ),
        )
        assertEquals(
            LocationOffPolicy.Transition.NotActive,
            LocationOffPolicy.evaluateTransition(
                previouslyOff = false,
                locationEnabled = false,
                paired = true,
                setupCompleted = false,
                consentPaused = false,
                nowMs = 1_000L,
            ),
        )
        assertEquals(
            LocationOffPolicy.Transition.NotActive,
            LocationOffPolicy.evaluateTransition(
                previouslyOff = true,
                locationEnabled = true,
                paired = true,
                setupCompleted = true,
                consentPaused = true,
                nowMs = 1_000L,
            ),
        )
    }

    @Test
    fun `transitions emit TurnedOff once, StillOff while off, TurnedBackOn once, and StillOn on boot`() {
        assertEquals(
            LocationOffPolicy.Transition.StillOn,
            LocationOffPolicy.evaluateTransition(
                previouslyOff = false,
                locationEnabled = true,
                paired = true,
                setupCompleted = true,
                consentPaused = false,
                nowMs = 1_000L,
            ),
        )
        assertEquals(
            LocationOffPolicy.Transition.TurnedOff(2_000L),
            LocationOffPolicy.evaluateTransition(
                previouslyOff = false,
                locationEnabled = false,
                paired = true,
                setupCompleted = true,
                consentPaused = false,
                nowMs = 2_000L,
            ),
        )
        assertEquals(
            LocationOffPolicy.Transition.StillOff,
            LocationOffPolicy.evaluateTransition(
                previouslyOff = true,
                locationEnabled = false,
                paired = true,
                setupCompleted = true,
                consentPaused = false,
                nowMs = 3_000L,
            ),
        )
        assertEquals(
            LocationOffPolicy.Transition.TurnedBackOn(4_000L),
            LocationOffPolicy.evaluateTransition(
                previouslyOff = true,
                locationEnabled = true,
                paired = true,
                setupCompleted = true,
                consentPaused = false,
                nowMs = 4_000L,
            ),
        )
    }

    @Test
    fun `location settings allowlist accepts AOSP, Samsung, MIUI EN and AR location screens and GMS accuracy dialog`() {
        assertTrue(
            LocationOffPolicy.isAllowedLocationSettingsWindow(
                packageName = "com.android.settings",
                windowClass = "com.android.settings.Settings\$LocationSettingsActivity",
            ),
        )
        assertTrue(
            LocationOffPolicy.isAllowedLocationSettingsWindow(
                packageName = "com.android.settings",
                windowClass = "com.android.settings.SubSettings",
                visibleTexts = listOf("Location", "Use location", "Off"),
            ),
        )
        assertTrue(
            LocationOffPolicy.isAllowedLocationSettingsWindow(
                packageName = "com.android.settings",
                windowClass = "com.android.settings.SubSettings",
                visibleTexts = listOf("الموقع", "دقة الموقع", "متوقف"),
            ),
        )
        assertTrue(
            LocationOffPolicy.isAllowedLocationSettingsWindow(
                packageName = "com.google.android.gms",
                windowClass = "com.google.android.gms.location.settings.LocationSettingsCheckerActivity",
            ),
        )
    }

    @Test
    fun `location settings allowlist rejects Settings hub, App Info, tamper screens, and third-party apps`() {
        assertFalse(
            LocationOffPolicy.isAllowedLocationSettingsWindow(
                packageName = "com.android.settings",
                windowClass = "com.android.settings.homepage.SettingsHomepageActivity",
                visibleTexts = listOf("Settings", "Location", "Apps"),
            ),
        )
        assertFalse(
            LocationOffPolicy.isAllowedLocationSettingsWindow(
                packageName = "com.android.settings",
                windowClass = "com.android.settings.SubSettings",
                visibleTexts = listOf("App info", "Force stop", "Permissions: Location"),
            ),
        )
        assertFalse(
            LocationOffPolicy.isAllowedLocationSettingsWindow(
                packageName = "com.android.settings",
                windowClass = "com.android.settings.Settings\$LocationSettingsActivity",
                visibleTexts = listOf("Location"),
                tamperScreen = TamperScreen.APP_INFO,
            ),
        )
        assertFalse(
            LocationOffPolicy.isAllowedLocationSettingsWindow(
                packageName = "com.google.android.youtube",
                windowClass = "com.android.settings.Settings\$LocationSettingsActivity",
                visibleTexts = listOf("Use location"),
            ),
        )
    }

    @Test
    fun `enforcement blocks other apps, launcher, and general Settings while keeping Quick Settings, Location Settings, and emergency calls reachable`() {
        fun snap(pkg: String) = WindowSnapshot(
            activePackage = pkg,
            windows = listOf(VisibleWindow(pkg, false, WindowBounds(0, 0, 1080, 2400))),
        )

        // Third-party app -> BLOCKED
        assertTrue(
            LocationOffPolicy.presentation(
                locationOffActive = true,
                lockActive = false,
                ringing = false,
                keyguardLocked = false,
                protectedOwnScreenShowing = false,
                snapshot = snap("com.google.android.youtube"),
                fallbackPackage = "com.google.android.youtube",
                activeWindowClass = "com.google.android.youtube.HomeActivity",
                activeVisibleTexts = emptyList(),
                tamperScreen = TamperScreen.NONE,
                ownPackage = ownPkg,
                ownWindowClass = null,
                facts = fakeFacts,
            ).shouldRaise,
        )

        // Home launcher -> BLOCKED (full-screen block stays up)
        assertTrue(
            LocationOffPolicy.presentation(
                locationOffActive = true,
                lockActive = false,
                ringing = false,
                keyguardLocked = false,
                protectedOwnScreenShowing = false,
                snapshot = snap("com.sec.android.app.launcher"),
                fallbackPackage = "com.sec.android.app.launcher",
                activeWindowClass = "Launcher",
                activeVisibleTexts = emptyList(),
                tamperScreen = TamperScreen.NONE,
                ownPackage = ownPkg,
                ownWindowClass = null,
                facts = fakeFacts,
            ).shouldRaise,
        )

        // General Settings root -> BLOCKED
        assertTrue(
            LocationOffPolicy.presentation(
                locationOffActive = true,
                lockActive = false,
                ringing = false,
                keyguardLocked = false,
                protectedOwnScreenShowing = false,
                snapshot = snap("com.android.settings"),
                fallbackPackage = "com.android.settings",
                activeWindowClass = "com.android.settings.homepage.SettingsHomepageActivity",
                activeVisibleTexts = listOf("Settings", "Connections", "Apps"),
                tamperScreen = TamperScreen.NONE,
                ownPackage = ownPkg,
                ownWindowClass = null,
                facts = fakeFacts,
            ).shouldRaise,
        )

        // Quick Settings (SystemUI) -> ALLOWED
        assertFalse(
            LocationOffPolicy.presentation(
                locationOffActive = true,
                lockActive = false,
                ringing = false,
                keyguardLocked = false,
                protectedOwnScreenShowing = false,
                snapshot = snap("com.android.systemui"),
                fallbackPackage = "com.android.systemui",
                activeWindowClass = "com.android.systemui.shade.NotificationShadeWindowView",
                activeVisibleTexts = emptyList(),
                tamperScreen = TamperScreen.NONE,
                ownPackage = ownPkg,
                ownWindowClass = null,
                facts = fakeFacts,
            ).shouldRaise,
        )

        // System Location Settings -> ALLOWED
        assertFalse(
            LocationOffPolicy.presentation(
                locationOffActive = true,
                lockActive = false,
                ringing = false,
                keyguardLocked = false,
                protectedOwnScreenShowing = false,
                snapshot = snap("com.android.settings"),
                fallbackPackage = "com.android.settings",
                activeWindowClass = "com.android.settings.Settings\$LocationSettingsActivity",
                activeVisibleTexts = listOf("Location", "Use location"),
                tamperScreen = TamperScreen.NONE,
                ownPackage = ownPkg,
                ownWindowClass = null,
                facts = fakeFacts,
            ).shouldRaise,
        )

        // Emergency dialer -> ALLOWED
        assertFalse(
            LocationOffPolicy.presentation(
                locationOffActive = true,
                lockActive = false,
                ringing = false,
                keyguardLocked = false,
                protectedOwnScreenShowing = false,
                snapshot = snap("com.samsung.android.emergency"),
                fallbackPackage = "com.samsung.android.emergency",
                activeWindowClass = "EmergencyDialer",
                activeVisibleTexts = emptyList(),
                tamperScreen = TamperScreen.NONE,
                ownPackage = ownPkg,
                ownWindowClass = null,
                facts = fakeFacts,
            ).shouldRaise,
        )

        // Parent manual/bedtime lock active -> LocationOffPolicy defers cleanly to LockActivity
        assertFalse(
            LocationOffPolicy.presentation(
                locationOffActive = true,
                lockActive = true,
                ringing = false,
                keyguardLocked = false,
                protectedOwnScreenShowing = false,
                snapshot = snap("com.google.android.youtube"),
                fallbackPackage = "com.google.android.youtube",
                activeWindowClass = "HomeActivity",
                activeVisibleTexts = emptyList(),
                tamperScreen = TamperScreen.NONE,
                ownPackage = ownPkg,
                ownWindowClass = null,
                facts = fakeFacts,
            ).shouldRaise,
        )
    }

    @Test
    fun `split-screen escape beside Location Settings covers the blocked pane while keeping Location Settings usable`() {
        val youtubeBounds = WindowBounds(0, 1200, 1080, 2400)
        val splitSnapshot = WindowSnapshot(
            activePackage = "com.android.settings",
            windows = listOf(
                VisibleWindow("com.android.settings", false, WindowBounds(0, 0, 1080, 1200)),
                VisibleWindow("com.google.android.youtube", false, youtubeBounds),
            ),
        )
        val pres = LocationOffPolicy.presentation(
            locationOffActive = true,
            lockActive = false,
            ringing = false,
            keyguardLocked = false,
            protectedOwnScreenShowing = false,
            snapshot = splitSnapshot,
            fallbackPackage = "com.android.settings",
            activeWindowClass = "com.android.settings.Settings\$LocationSettingsActivity",
            activeVisibleTexts = listOf("Location", "Use location"),
            tamperScreen = TamperScreen.NONE,
            ownPackage = ownPkg,
            ownWindowClass = null,
            facts = fakeFacts,
        )
        assertFalse(pres.shouldRaise)
        assertEquals(setOf(youtubeBounds), pres.coveredWindows)
    }

    @Test
    fun `tamper worker keys, severities, and work names keep off and restored episodes distinct`() {
        assertEquals("critical", TamperAlertWorker.severityFor(TamperAlertWorker.TYPE_LOCATION_DISABLED))
        assertEquals("info", TamperAlertWorker.severityFor(TamperAlertWorker.TYPE_LOCATION_RESTORED))

        val offKey1 = TamperAlertWorker.dedupeKeyFor(
            type = TamperAlertWorker.TYPE_LOCATION_DISABLED,
            deviceId = "dev-1",
            guardWindow = null,
            app = "",
            layout = "",
            eventAtMs = 1_000L,
            adminRemovedAtMs = 0L,
        )
        val offKey2 = TamperAlertWorker.dedupeKeyFor(
            type = TamperAlertWorker.TYPE_LOCATION_DISABLED,
            deviceId = "dev-1",
            guardWindow = null,
            app = "",
            layout = "",
            eventAtMs = 2_000L,
            adminRemovedAtMs = 0L,
        )
        val onKey = TamperAlertWorker.dedupeKeyFor(
            type = TamperAlertWorker.TYPE_LOCATION_RESTORED,
            deviceId = "dev-1",
            guardWindow = null,
            app = "",
            layout = "",
            eventAtMs = 1_500L,
            adminRemovedAtMs = 0L,
        )

        assertEquals(TamperAlertDedupe.locationDisabledKey("dev-1", 1_000L), offKey1)
        assertEquals(TamperAlertDedupe.locationRestoredKey("dev-1", 1_500L), onKey)
        assertNotEquals(offKey1, offKey2)
        assertNotEquals(offKey1, onKey)

        assertEquals(
            "tamper_alert_location_disabled_1000",
            TamperAlertWorker.uniqueWorkName(
                TamperAlertWorker.TYPE_LOCATION_DISABLED,
                TamperAlertWorker.workNameInstant(TamperAlertWorker.TYPE_LOCATION_DISABLED, 1_000L, 0L),
            ),
        )
        assertEquals(
            "tamper_alert_location_restored_1500",
            TamperAlertWorker.uniqueWorkName(
                TamperAlertWorker.TYPE_LOCATION_RESTORED,
                TamperAlertWorker.workNameInstant(TamperAlertWorker.TYPE_LOCATION_RESTORED, 1_500L, 0L),
            ),
        )
    }

    @Test
    fun `manifest and services wire MODE_CHANGED_ACTION, LocationOffBlockActivity, and auto-lift`() {
        val mainDir = locateMainDir()
        val manifest = File(mainDir, "AndroidManifest.xml").readText()
        assertTrue(manifest.contains(".location.LocationOffBlockActivity"))
        assertTrue(manifest.contains("android:resizeableActivity=\"false\""))

        val acc = File(mainDir, "java/com/familyshield/agent/services/AccessibilityMonitorService.kt").readText()
        assertTrue(acc.contains("MODE_CHANGED_ACTION"))
        assertTrue(acc.contains("enforceLocationOffBlock("))

        val loc = File(mainDir, "java/com/familyshield/agent/services/LocationService.kt").readText()
        assertTrue(loc.contains("MODE_CHANGED_ACTION"))
        assertTrue(loc.contains("LocationOffController.evaluate("))

        val act = File(mainDir, "java/com/familyshield/agent/location/LocationOffBlockActivity.kt").readText()
        assertTrue(act.contains("ACTION_LOCATION_SOURCE_SETTINGS"))
        assertTrue(act.contains("registerRestoredListener"))
    }

    private fun locateMainDir(): File {
        val candidates = listOf(
            File("src/main"),
            File("app/src/main"),
            File("apps/child-android/app/src/main"),
        )
        return candidates.firstOrNull { it.isDirectory }
            ?: error("Could not locate src/main from ${File(".").absolutePath}")
    }
}
