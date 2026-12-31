package com.familyshield.agent.setup

import java.io.File
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * Issue #1725: turning the web filter on from parent settings showed Android's VPN consent, and accepting it
 * landed the parent on Child Home, behind the PIN they had just entered.
 *
 * The consent's result reaches `onPermissionOrActionReturned()`, which drew the STATUS stage (Child Home). The
 * rows here replay the activity's fields through the callbacks in the order Android runs them, with the
 * decisions taken from the policy under test; the wiring rows read the source, because the activity itself
 * needs a device.
 */
class ParentSettingsStaysAfterPrompt1725Test {

    private enum class Screen { CHILD_HOME, PARENT_SETTINGS }

    private class PairedScreenModel(
        var screen: Screen = Screen.PARENT_SETTINGS,
        private val refreshKeeps: (parentSettingsVisible: Boolean) -> Boolean = { visible ->
            SetupResumePolicy.statusRefreshKeepsParentSettings(
                pinConfigured = true,
                activeStage = GuidedStage.STATUS,
                parentSettingsVisible = visible,
            )
        },
    ) {
        private var awaitingOwnPrompt = false

        /** `launchVpnConsent`, `launchAdminSheet` and the location launchers all mark the prompt first. */
        fun openOwnPrompt() {
            awaitingOwnPrompt = true
        }

        fun stop() {
            val reset = SetupResumePolicy.shouldResetToChildHomeOnBackground(
                paired = true,
                pinConfigured = true,
                activeStage = GuidedStage.STATUS,
                legacyStatusVisible = screen == Screen.PARENT_SETTINGS,
                awaitingExternalSetupReturn = awaitingOwnPrompt,
            )
            if (reset) screen = Screen.CHILD_HOME
        }

        /** The launcher callback's `onPermissionOrActionReturned()`, and the rows' delayed redraw. */
        fun statusRefresh() {
            screen = if (refreshKeeps(screen == Screen.PARENT_SETTINGS)) Screen.PARENT_SETTINGS else Screen.CHILD_HOME
        }

        /** `onResume` reads the flag at once; its drawing runs in a coroutine, returned here to be run later. */
        fun resume(): () -> Unit {
            val returning = awaitingOwnPrompt
            awaitingOwnPrompt = false
            return {
                val action = SetupResumePolicy.pairedResumeAction(
                    pinConfigured = true,
                    activeStage = GuidedStage.STATUS,
                    parentSettingsVisible = screen == Screen.PARENT_SETTINGS,
                    returningFromOwnPrompt = returning,
                )
                screen = if (action == PairedResumeAction.KEEP_PARENT_SETTINGS) Screen.PARENT_SETTINGS else Screen.CHILD_HOME
            }
        }
    }

    @Test
    fun `accepting the VPN consent from parent settings leaves the parent in parent settings`() {
        // Android's order: onStop (the consent covers the screen), the result callback, then onResume. Both
        // draw from a coroutine, so either may finish first; the parent must be in settings both ways.
        val resultFirst = PairedScreenModel()
        resultFirst.openOwnPrompt()
        resultFirst.stop()
        val resumeDraw = resultFirst.resume()
        resultFirst.statusRefresh()
        resumeDraw()
        assertEquals(Screen.PARENT_SETTINGS, resultFirst.screen)

        val resumeFirst = PairedScreenModel()
        resumeFirst.openOwnPrompt()
        resumeFirst.stop()
        resumeFirst.resume()()
        resumeFirst.statusRefresh()
        assertEquals(Screen.PARENT_SETTINGS, resumeFirst.screen)
    }

    @Test
    fun `the released rule drops the same sequence to Child Home`() {
        // Control: before this fix the result callback always drew the STATUS stage. Same order, old decision.
        val phone = PairedScreenModel(refreshKeeps = { false })
        phone.openOwnPrompt()
        phone.stop()
        val resumeDraw = phone.resume()
        phone.statusRefresh()
        resumeDraw()
        assertEquals(Screen.CHILD_HOME, phone.screen)
    }

    @Test
    fun `a permission dialog that never stops the activity keeps parent settings too`() {
        // The location prompts are dialogs: no onStop, no onResume, only the result callback.
        val phone = PairedScreenModel()
        phone.openOwnPrompt()
        phone.statusRefresh()
        assertEquals(Screen.PARENT_SETTINGS, phone.screen)
    }

    @Test
    fun `a row's delayed redraw keeps parent settings while the parent is still there`() {
        // Reconnect web filter (800 ms), restart location (500 ms).
        val phone = PairedScreenModel()
        phone.statusRefresh()
        assertEquals(Screen.PARENT_SETTINGS, phone.screen)
    }

    @Test
    fun `a delayed redraw that fires after the parent left shows Child Home, and coming back needs the PIN`() {
        val phone = PairedScreenModel()
        phone.stop()
        phone.statusRefresh()
        assertEquals(Screen.CHILD_HOME, phone.screen)
        phone.resume()()
        assertEquals(Screen.CHILD_HOME, phone.screen)
    }

    @Test
    fun `a redraw never opens parent settings from Child Home`() {
        val phone = PairedScreenModel(screen = Screen.CHILD_HOME)
        phone.openOwnPrompt()
        phone.stop()
        val resumeDraw = phone.resume()
        phone.statusRefresh()
        resumeDraw()
        assertEquals(Screen.CHILD_HOME, phone.screen)
    }

    @Test
    fun `the decision keeps parent settings only when it is on display, a PIN exists and no setup stage is active`() {
        fun keeps(pin: Boolean, stage: GuidedStage?, visible: Boolean) =
            SetupResumePolicy.statusRefreshKeepsParentSettings(pin, stage, visible)
        for (stage in listOf(null, GuidedStage.STATUS)) {
            assertTrue(keeps(true, stage, visible = true))
            assertFalse(keeps(true, stage, visible = false))
            // ADR-0010 §2: without a PIN the status screen is the PIN step, never parent settings.
            assertFalse(keeps(false, stage, visible = true))
            assertFalse(keeps(false, stage, visible = false))
        }
        for (stage in GuidedStage.values().filter { it != GuidedStage.STATUS }) {
            assertFalse(stage.name, keeps(true, stage, visible = true))
        }
    }

    @Test
    fun `a prompt result at the STATUS stage goes through the one redraw that asks the policy`() {
        val activity = readSource("src/main/java/com/familyshield/agent/setup/PairingActivity.kt")
        val returned = activity.substringAfter("private fun onPermissionOrActionReturned(", "")
            .substringBefore("private fun parentSettingsOnDisplay(", "")
        assertTrue(
            returned.contains("if (next == GuidedStage.STATUS && parentSettingsOnDisplay(pinStatus)) refreshStatusScreen(pinStatus) else renderStage(next)"),
        )
        assertEquals("the returned stage is rendered from that one line", 1, Regex("renderStage\\(").findAll(returned).count())

        val onDisplay = activity.substringAfter("private fun parentSettingsOnDisplay(pinStatus: ParentPinStatus)", "")
            .substringBefore("private fun refreshStatusScreen(", "")
        assertTrue(onDisplay.contains("SetupResumePolicy.statusRefreshKeepsParentSettings("))
        assertTrue("the flag is read at the moment of the redraw", onDisplay.contains("parentSettingsVisible = legacyStatusVisible"))
        assertTrue(onDisplay.contains("activeStage = activeGuidedStage"))
        assertTrue(onDisplay.contains("pinConfigured = pinStatus == ParentPinStatus.SET"))

        val refresh = activity.substringAfter("private fun refreshStatusScreen(pinStatus: ParentPinStatus? = null) {", "")
            .substringBefore("private fun renderUnpairedStage(", "")
        assertTrue(refresh.contains("if (keeps) forceLegacyStatusView = true"))
        assertTrue(refresh.contains("showStatus()"))
        assertFalse("a redraw that keeps nothing draws what showStatus() always drew", refresh.contains("renderStage("))
    }

    @Test
    fun `the VPN consent result and the delayed redraws of the web filter and location rows use that redraw`() {
        val activity = readSource("src/main/java/com/familyshield/agent/setup/PairingActivity.kt")
        val vpn = activity.substringAfter("private val vpnConsentLauncher = registerForActivityResult(", "")
            .substringBefore("private fun launchVpnConsent(", "")
        assertTrue(vpn.contains("onPermissionOrActionReturned()"))
        val launch = activity.substringAfter("private fun launchVpnConsent(", "").substringBefore("private var pendingGuardedAction", "")
        assertTrue(
            "the consent is marked as this screen's own prompt before it opens, so onStop does not close parent settings",
            launch.indexOf("awaitingExternalSetupReturn = true") in 0 until launch.indexOf("vpnConsentLauncher.launch("),
        )
        assertEquals(
            "web filter reconnect and location restart",
            2,
            Regex("delay\\(\\d+\\)\\s*;?\\s*(if \\(settings\\.(?:isPaired|isSignAndUploadAllowed)\\(\\)\\) )?refreshStatusScreen\\(\\)").findAll(activity).count(),
        )
        // Lead, 31 Dec 2026 (before: #1724): Remove protection ends on its own page, so no delayed redraw is plain.
        val plain = Regex("delay\\(\\d+\\)\\s*;?\\s*(//[^\\n]*\\s*)?(if \\(settings\\.(?:isPaired|isSignAndUploadAllowed)\\(\\)\\) )?showStatus\\(\\)").findAll(activity).toList()
        assertEquals(0, plain.size)
        val remove = activity.substringAfter("requirePinWithStatus(TamperGuardActivity.REASON_REMOVE)", "").take(800)
        val wait = remove.indexOf("delay(ADMIN_REMOVAL_CHECK_MS)")
        assertTrue(wait >= 0 && remove.indexOf("showProtectionOff()") > wait)
    }

    @Test
    fun `an unpaired screen clears the parent settings flag so a later redraw cannot read a stale one`() {
        val activity = readSource("src/main/java/com/familyshield/agent/setup/PairingActivity.kt")
        for (screen in listOf("private fun showWelcome(", "private fun showForm(")) {
            val head = activity.substringAfter(screen, "").substringBefore("replaceWith", "").take(700)
            assertTrue(screen, head.contains("legacyStatusVisible = false"))
        }
    }

    private fun readSource(path: String): String {
        val candidates = listOf(File(path), File("app/$path"), File("apps/child-android/app/$path"))
        return candidates.first { it.exists() }.readText()
    }
}
