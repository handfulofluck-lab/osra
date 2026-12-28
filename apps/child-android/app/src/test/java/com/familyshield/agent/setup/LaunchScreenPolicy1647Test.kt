package com.familyshield.agent.setup

import com.familyshield.agent.security.SettingsGuardPostUnlockHint
import com.familyshield.agent.security.TamperGuardActivity
import java.io.File
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * #1647 Part 1 (Item A — Launch screen):
 * - A paired phone with a parent PIN opens Child Home (`GuidedStage.STATUS`) on launcher open,
 *   even if Step 3 of 3 (`GuidedStage.COMPLETE`) was left unfinished.
 * - Leaving OSRA to Home from the legacy setup/status screen or from Step 3 of 3 resets back
 *   to Child Home, while leaving to an OS permission/Settings/PIN screen started by setup preserves
 *   the active setup stage.
 * - The setup/status screen and "Finish setup" row are only reachable behind the parent PIN
 *   (`TamperGuardActivity.REASON_PARENT_SETTINGS`), without showing the Android-Settings toast.
 */
class LaunchScreenPolicy1647Test {

    @Test
    fun `paired launcher open lands on Child Home even when Step 3 was left unfinished`() {
        for (stage in listOf(
            null,
            GuidedStage.STATUS,
            GuidedStage.COMPLETE,
            GuidedStage.CHECKLIST,
            GuidedStage.PERMISSION_STEP,
            GuidedStage.PROTECTION_SETUP,
        )) {
            assertEquals(
                "Launcher open from $stage must land on STATUS (Child Home)",
                GuidedStage.STATUS,
                SetupResumePolicy.resolvePairedLaunchStage(
                    pinConfigured = true,
                    activeStage = stage,
                    openDeviceSetup = false,
                    returningFromSetupPrompt = false,
                ),
            )
        }
    }

    @Test
    fun `paired phone without PIN still forces SET_PIN on launch`() {
        assertEquals(
            GuidedStage.SET_PIN,
            SetupResumePolicy.resolvePairedLaunchStage(
                pinConfigured = false,
                activeStage = GuidedStage.COMPLETE,
                openDeviceSetup = false,
                returningFromSetupPrompt = false,
            ),
        )
        assertEquals(
            GuidedStage.SET_PIN,
            SetupResumePolicy.resolvePairedLaunchStage(
                pinConfigured = false,
                activeStage = null,
                openDeviceSetup = true,
                returningFromSetupPrompt = false,
            ),
        )
    }

    @Test
    fun `returning from an OS setup prompt preserves the active guided stage`() {
        assertEquals(
            GuidedStage.COMPLETE,
            SetupResumePolicy.resolvePairedLaunchStage(
                pinConfigured = true,
                activeStage = GuidedStage.COMPLETE,
                openDeviceSetup = false,
                returningFromSetupPrompt = true,
            ),
        )
        assertEquals(
            GuidedStage.PERMISSION_STEP,
            SetupResumePolicy.resolvePairedLaunchStage(
                pinConfigured = true,
                activeStage = GuidedStage.PERMISSION_STEP,
                openDeviceSetup = false,
                returningFromSetupPrompt = true,
            ),
        )
    }

    @Test
    fun `backgrounding resets legacy setup screen or unfinished Step 3 back to Child Home`() {
        // Leaving legacy Parent Settings to Home resets to Child Home.
        assertTrue(
            SetupResumePolicy.shouldResetToChildHomeOnBackground(
                paired = true,
                pinConfigured = true,
                activeStage = GuidedStage.STATUS,
                legacyStatusVisible = true,
                awaitingExternalSetupReturn = false,
            ),
        )
        // Leaving Step 3 of 3 ("Your family rules") to Home resets to Child Home.
        assertTrue(
            SetupResumePolicy.shouldResetToChildHomeOnBackground(
                paired = true,
                pinConfigured = true,
                activeStage = GuidedStage.COMPLETE,
                legacyStatusVisible = false,
                awaitingExternalSetupReturn = false,
            ),
        )
        // Opening an OS permission/Settings/PIN screen from setup must NOT reset.
        assertFalse(
            SetupResumePolicy.shouldResetToChildHomeOnBackground(
                paired = true,
                pinConfigured = true,
                activeStage = GuidedStage.COMPLETE,
                legacyStatusVisible = false,
                awaitingExternalSetupReturn = true,
            ),
        )
        assertFalse(
            SetupResumePolicy.shouldResetToChildHomeOnBackground(
                paired = true,
                pinConfigured = true,
                activeStage = GuidedStage.STATUS,
                legacyStatusVisible = true,
                awaitingExternalSetupReturn = true,
            ),
        )
        // Already on Child Home or unpaired or no PIN yet -> no reset needed.
        assertFalse(
            SetupResumePolicy.shouldResetToChildHomeOnBackground(
                paired = true,
                pinConfigured = true,
                activeStage = GuidedStage.STATUS,
                legacyStatusVisible = false,
                awaitingExternalSetupReturn = false,
            ),
        )
        assertFalse(
            SetupResumePolicy.shouldResetToChildHomeOnBackground(
                paired = true,
                pinConfigured = false,
                activeStage = GuidedStage.SET_PIN,
                legacyStatusVisible = false,
                awaitingExternalSetupReturn = false,
            ),
        )
    }

    @Test
    fun `Child Home shows Finish setup row only when Step 3 is pending or required grants are missing`() {
        assertFalse(
            SetupResumePolicy.shouldShowFinishSetupRow(
                finalPagePending = false,
                requiredGrantsComplete = true,
            ),
        )
        assertTrue(
            SetupResumePolicy.shouldShowFinishSetupRow(
                finalPagePending = true,
                requiredGrantsComplete = true,
            ),
        )
        assertTrue(
            SetupResumePolicy.shouldShowFinishSetupRow(
                finalPagePending = false,
                requiredGrantsComplete = false,
            ),
        )
    }

    @Test
    fun `parent settings PIN gate does not trigger the Android-Settings removal toast`() {
        assertNull(
            SettingsGuardPostUnlockHint.messageRes(
                TamperGuardActivity.REASON_PARENT_SETTINGS,
                manageSpace = false,
            ),
        )
    }

    @Test
    fun `PairingActivity PIN-gates device setup and finish-setup and resets on background or launcher`() {
        val activity = readSource("src/main/java/com/familyshield/agent/setup/PairingActivity.kt")
        val openSetupBlock = activity.substringAfter("onOpenDeviceSetup = {", "")
            .substringBefore("onFinishSetup = {", "")
        assertTrue("onOpenDeviceSetup must be PIN-gated", openSetupBlock.contains("requirePin(TamperGuardActivity.REASON_PARENT_SETTINGS)"))
        val finishSetupBlock = activity.substringAfter("onFinishSetup = {", "")
            .substringBefore("requestSendState =", "")
        assertTrue("onFinishSetup must be PIN-gated", finishSetupBlock.contains("requirePin(TamperGuardActivity.REASON_PARENT_SETTINGS)"))
        assertTrue(activity.contains("SetupResumePolicy.shouldResetToChildHomeOnBackground("))
        assertTrue(activity.contains("SetupResumePolicy.resolvePairedLaunchStage("))
        assertTrue(activity.contains("SetupResumePolicy.shouldShowFinishSetupRow("))
        assertTrue(activity.contains("SetupCompletionStore.markFinalPagePending(this, settings.deviceIdSync())"))
        assertTrue(activity.contains("SetupCompletionStore.markFinalPageFinished(this, settings.deviceIdSync())"))
        assertTrue(
            "onCreate must apply resolvePairedLaunchStage only on fresh launch (savedInstanceState == null)",
            activity.contains("if (savedInstanceState == null && isLauncherIntent(intent)"),
        )
        val consumeBlock = activity.substringAfter("private fun consumeOpenDeviceSetupIntent(", "")
            .substringBefore("/**", "")
        assertTrue(
            "consumeOpenDeviceSetupIntent must validate DeviceSetupHandoffGate",
            consumeBlock.contains("DeviceSetupHandoffGate.consumeIfAuthorized("),
        )
        val guard = readSource("src/main/java/com/familyshield/agent/security/TamperGuardActivity.kt")
        assertTrue(
            "openManagementScreen must authorize a single-use DeviceSetupHandoffGate token",
            guard.contains("DeviceSetupHandoffGate.authorize("),
        )
        assertTrue(
            "TamperGuardActivity.goHome must clear any pending DeviceSetupHandoffGate approval",
            guard.contains("DeviceSetupHandoffGate.clear()"),
        )
    }

    @Test
    fun `external device-setup handoff without internal approval is rejected and routes to Child Home`() {
        DeviceSetupHandoffGate.clear()
        assertFalse(
            DeviceSetupHandoffGate.consumeIfAuthorized(
                token = null,
                currentDeviceId = "dev-1",
                nowElapsedMs = 1_000L,
            ),
        )
        assertFalse(
            DeviceSetupHandoffGate.consumeIfAuthorized(
                token = "forged-token",
                currentDeviceId = "dev-1",
                nowElapsedMs = 1_000L,
            ),
        )
    }

    @Test
    fun `internal device-setup handoff is device-bound, single-use, bounded by TTL, and cleared on cancel`() {
        DeviceSetupHandoffGate.clear()
        val token = DeviceSetupHandoffGate.authorize(deviceId = "dev-1", nowElapsedMs = 10_000L, token = "tok-1")
        // Valid within TTL for the same device succeeds once.
        assertTrue(
            DeviceSetupHandoffGate.consumeIfAuthorized(
                token = token,
                currentDeviceId = "dev-1",
                nowElapsedMs = 12_000L,
            ),
        )
        // Replay with the same token fails.
        assertFalse(
            DeviceSetupHandoffGate.consumeIfAuthorized(
                token = token,
                currentDeviceId = "dev-1",
                nowElapsedMs = 12_500L,
            ),
        )

        // Device mismatch is rejected and burns the pending approval.
        val token2 = DeviceSetupHandoffGate.authorize(deviceId = "dev-1", nowElapsedMs = 20_000L, token = "tok-2")
        assertFalse(
            DeviceSetupHandoffGate.consumeIfAuthorized(
                token = token2,
                currentDeviceId = "dev-other",
                nowElapsedMs = 21_000L,
            ),
        )
        assertFalse(
            DeviceSetupHandoffGate.consumeIfAuthorized(
                token = token2,
                currentDeviceId = "dev-1",
                nowElapsedMs = 21_500L,
            ),
        )

        // Expired token is rejected.
        val token3 = DeviceSetupHandoffGate.authorize(deviceId = "dev-1", nowElapsedMs = 30_000L, token = "tok-3")
        assertFalse(
            DeviceSetupHandoffGate.consumeIfAuthorized(
                token = token3,
                currentDeviceId = "dev-1",
                nowElapsedMs = 30_000L + DeviceSetupHandoffGate.HANDOFF_TTL_MS + 1L,
            ),
        )

        // Cancellation clears any pending transition.
        val token4 = DeviceSetupHandoffGate.authorize(deviceId = "dev-1", nowElapsedMs = 40_000L, token = "tok-4")
        DeviceSetupHandoffGate.clear()
        assertFalse(
            DeviceSetupHandoffGate.consumeIfAuthorized(
                token = token4,
                currentDeviceId = "dev-1",
                nowElapsedMs = 40_500L,
            ),
        )
    }

    @Test
    fun `new launch-screen and parent-settings strings exist in all 7 locales`() {
        val keys = listOf(
            "pin_gate_reason_parent_settings",
            "c01_finish_setup_title",
            "c01_finish_setup_subtitle",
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
