package com.familyshield.agent

import android.app.NotificationManager
import com.familyshield.agent.capabilities.CapabilitiesPolicy
import com.familyshield.agent.commands.CommandAckPolicy
import com.familyshield.agent.commands.LocateFix
import com.familyshield.agent.enforcement.LockEnforcementPolicy
import com.familyshield.agent.enforcement.LockScreenPolicy
import com.familyshield.agent.enforcement.LockState
import com.familyshield.agent.recovery.ServiceRecoveryPolicy
import com.familyshield.agent.services.LocationService
import com.familyshield.agent.telemetry.TelemetryRecoveryPolicy
import java.io.File
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * #1454 Part 2 (Android child agent) verification suite covering Items 2-child, 3, 4, and 5:
 * - Item 2: locate_now returns explicit `location_services_disabled` when system Location is off.
 * - Item 3: LocationService uses silent low-importance ongoing channel (`location_ongoing`) and retires legacy `"location"`.
 * - Item 4: CommsLogger logs observer registration and syncs capabilities; TelemetryWorker settles after ServiceRecovery restarts.
 * - Item 5: Dead full-screen pause-screen path, command handler, capability key, and strings are removed.
 */
class LocationCommsAndPauseCleanup1454Test {

    private fun readSource(relativePath: String): String {
        val candidates = listOf(
            File(relativePath),
            File("app/$relativePath"),
            File("apps/child-android/app/$relativePath"),
        )
        val file = candidates.firstOrNull { it.isFile }
            ?: error("Could not locate $relativePath from ${File(".").absolutePath}")
        return file.readText()
    }

    // ---- Item 2: locate_now with system Location services off ---------------------------------

    @Test
    fun `locateAck returns explicit location_services_disabled when system Location switch is off`() {
        val noFix = CommandAckPolicy.locateAck(
            commandId = "cmd-loc-1",
            fix = null,
            uploaded = false,
            locationServicesEnabled = false,
        )!!
        assertEquals("failed", noFix.status)
        assertEquals(mapOf("reason" to CommandAckPolicy.REASON_LOCATION_SERVICES_DISABLED), noFix.detail)

        // Even if a stale cached fix were passed, disabled system location must still report the explicit reason.
        val cachedWhenOff = CommandAckPolicy.locateAck(
            commandId = "cmd-loc-2",
            fix = LocateFix.CACHED,
            uploaded = true,
            locationServicesEnabled = false,
        )!!
        assertEquals("failed", cachedWhenOff.status)
        assertEquals(mapOf("reason" to "location_services_disabled"), cachedWhenOff.detail)

        // With system location enabled and no fix, existing location_unavailable contract stays intact.
        val noFixWhenOn = CommandAckPolicy.locateAck(
            commandId = "cmd-loc-3",
            fix = null,
            uploaded = false,
            locationServicesEnabled = true,
        )!!
        assertEquals("failed", noFixWhenOn.status)
        assertEquals(mapOf("reason" to CommandAckPolicy.REASON_LOCATION_UNAVAILABLE), noFixWhenOn.detail)
    }

    @Test
    fun `CommandDispatcher and LocationService both guard locate_now on system location enabled`() {
        val dispatcher = readSource("src/main/java/com/familyshield/agent/commands/CommandDispatcher.kt")
        val service = readSource("src/main/java/com/familyshield/agent/services/LocationService.kt")

        assertTrue(dispatcher.contains("LocationService.isSystemLocationEnabled(context)"))
        assertTrue(dispatcher.contains("CommandAckPolicy.REASON_LOCATION_SERVICES_DISABLED"))
        assertTrue(service.contains("LocationManagerCompat.isLocationEnabled"))
        assertTrue(service.contains("locationServicesEnabled = false"))
    }

    // ---- Item 3: silent low-importance LocationService notification ---------------------------

    @Test
    fun `LocationService retires noisy high-importance channel and uses silent low-importance ongoing channel`() {
        assertEquals("location_ongoing", LocationService.CHANNEL_ID)
        assertEquals("location", LocationService.LEGACY_CHANNEL_ID)
        assertNotEquals(LocationService.LEGACY_CHANNEL_ID, LocationService.CHANNEL_ID)
        assertEquals(NotificationManager.IMPORTANCE_LOW, LocationService.CHANNEL_IMPORTANCE)

        val service = readSource("src/main/java/com/familyshield/agent/services/LocationService.kt")
        assertTrue("must delete legacy noisy channel", service.contains("deleteNotificationChannel(LEGACY_CHANNEL_ID)"))
        assertTrue("must disable channel sound", service.contains("setSound(null, null)"))
        assertTrue("must disable channel vibration", service.contains("enableVibration(false)"))
        assertTrue("must disable badge", service.contains("setShowBadge(false)"))
        assertTrue("must setOnlyAlertOnce(true)", service.contains(".setOnlyAlertOnce(true)"))
        assertTrue("must setSilent(true)", service.contains(".setSilent(true)"))
        assertTrue("must use PRIORITY_LOW", service.contains(".setPriority(NotificationCompat.PRIORITY_LOW)"))
        assertFalse("must not use NotificationManager.IMPORTANCE_HIGH", service.contains("IMPORTANCE_HIGH"))
        assertFalse("must not use NotificationCompat.PRIORITY_HIGH", service.contains("NotificationCompat.PRIORITY_HIGH"))
    }

    // ---- Item 4: CommsLogger re-grant capability push & TelemetryWorker recovery settle -------

    @Test
    fun `TelemetryRecoveryPolicy settles only when ServiceRecovery restarted a service`() {
        val empty = ServiceRecoveryPolicy.Plan(false, false, false, emptyList())
        assertEquals(0L, TelemetryRecoveryPolicy.settleDelayMs(empty))

        val unrecoverableGapOnly = ServiceRecoveryPolicy.Plan(
            restartFilter = false,
            restartLocation = false,
            showLock = false,
            gaps = listOf(ServiceRecoveryPolicy.Gap.ACCESSIBILITY_UNBOUND),
        )
        assertEquals(0L, TelemetryRecoveryPolicy.settleDelayMs(unrecoverableGapOnly))

        val restartedFilter = ServiceRecoveryPolicy.Plan(
            restartFilter = true,
            restartLocation = false,
            showLock = false,
            gaps = listOf(ServiceRecoveryPolicy.Gap.FILTER_DOWN),
        )
        assertEquals(TelemetryRecoveryPolicy.RECOVERY_SETTLE_DELAY_MS, TelemetryRecoveryPolicy.settleDelayMs(restartedFilter))

        val restartedLocation = ServiceRecoveryPolicy.Plan(
            restartFilter = false,
            restartLocation = true,
            showLock = false,
            gaps = listOf(ServiceRecoveryPolicy.Gap.LOCATION_DOWN),
        )
        assertEquals(TelemetryRecoveryPolicy.RECOVERY_SETTLE_DELAY_MS, TelemetryRecoveryPolicy.settleDelayMs(restartedLocation))

        val worker = readSource("src/main/java/com/familyshield/agent/telemetry/TelemetryWorker.kt")
        val recoveryIdx = worker.indexOf("ServiceRecovery.run(applicationContext, reportUnboundAccessibility = true)")
        val delayIdx = worker.indexOf("delay(settleMs)")
        val uploadIdx = worker.indexOf("aggregateAndUpload()")
        assertTrue("TelemetryWorker must settle after recovery before uploading", recoveryIdx in 0 until delayIdx && delayIdx < uploadIdx)
    }

    @Test
    fun `CommsLogger logs observer registration and triggers capability report when newly granted`() {
        val comms = readSource("src/full/java/com/familyshield/agent/comms/CommsLogger.kt")
        assertTrue(comms.contains("call log observer registered"))
        assertTrue(comms.contains("SMS observer registered"))
        assertTrue(comms.contains("usageReporter.get().reportCapabilitiesIfChanged()"))
    }

    // ---- Item 5: retired dead full-screen pause-screen path removed ---------------------------

    @Test
    fun `dead full-screen pause-screen path is removed from capabilities, lock policies, dispatcher, activity, and strings`() {
        val facts = CapabilitiesPolicy.CapabilityFacts(
            versionName = "0.5.0",
            versionCode = 50,
            fullBuild = true,
            applicableGrants = CapabilitiesPolicy.GRANT_WIRE.toSet(),
            grantedGrants = CapabilitiesPolicy.GRANT_WIRE.toSet(),
            accessibilityRunning = true,
            canOverlay = true,
            adminLocked = false,
            webFilterSetUp = true,
            tunnelRunning = true,
            backgroundLocation = true,
            callSmsGranted = true,
            profiles = null,
        )
        val features = CapabilitiesPolicy.features(facts)
        assertFalse("pause_screen must not be emitted", "pause_screen" in features)
        assertEquals("ready", features["lock_screen"])
        assertEquals("ready", features["pause_internet"])

        assertFalse(LockEnforcementPolicy.isLockingMode("paused"))
        assertTrue(LockEnforcementPolicy.isLegacyOverlayMode("paused"))
        assertEquals(LockState.MODE_NONE, LockEnforcementPolicy.normalizeStoredMode("paused"))
        assertEquals(LockScreenPolicy.Decision.Finish, LockScreenPolicy.resolve("paused", "locked"))

        val dispatcher = readSource("src/main/java/com/familyshield/agent/commands/CommandDispatcher.kt")
        val lockActivity = readSource("src/main/java/com/familyshield/agent/commands/LockActivity.kt")
        val enStrings = readSource("src/main/res/values/strings.xml")
        val arStrings = readSource("src/main/res/values-ar/strings.xml")

        assertFalse(dispatcher.contains("\"pause\" ->"))
        assertFalse(dispatcher.contains("private fun pause("))
        assertFalse(lockActivity.contains("MODE_PAUSED:"))
        assertFalse(lockActivity.contains("lock_paused_title"))
        assertFalse(enStrings.contains("lock_paused_title"))
        assertFalse(enStrings.contains("lock_paused_body"))
        assertFalse(arStrings.contains("lock_paused_title"))
        assertFalse(arStrings.contains("lock_paused_body"))
    }
}
