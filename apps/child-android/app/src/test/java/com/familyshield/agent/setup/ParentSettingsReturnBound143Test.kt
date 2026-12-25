package com.familyshield.agent.setup

import com.familyshield.agent.security.TamperScreenPolicy
import java.io.File
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * osra-security#143 (Ahmed's key read of #1724): parent settings stays open behind a prompt the screen opened
 * itself, and #1724 keeps it on the resume that follows. Nothing bounded that resume, so "open Accessibility
 * settings from parent settings, press Home, open OSRA from Recents later" reopened parent settings with no PIN.
 *
 * The rows replay the activity's fields through its callbacks with a clock; the decisions come from the policy
 * under test. The wiring rows read the source, because the activity itself needs a device.
 */
class ParentSettingsReturnBound143Test {

    private enum class Screen { CHILD_HOME, PARENT_SETTINGS }

    private class PairedScreenModel(
        var screen: Screen = Screen.PARENT_SETTINGS,
        private val bounded: Boolean = true,
        /** The first fix checked the age in `onStart` only (Codex's finding on osra-security#143). */
        private val checkOnlyInStart: Boolean = false,
    ) {
        var nowMs = 10_000_000L
        private var awaitingOwnPrompt = false
        private var openedAtMs = 0L
        private var resultPending = false

        /** An OS page opened with no result (Accessibility settings). */
        fun openOsPage() {
            awaitingOwnPrompt = true
            openedAtMs = nowMs
            resultPending = false
        }

        /** PIN screen, VPN consent, admin sheet: launched for a result. */
        fun openPromptForResult() {
            openOsPage()
            resultPending = true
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

        /** `closeParentSettingsIfReturnIsStale()`. */
        private fun closeIfStale() {
            if (!bounded) return
            if (!awaitingOwnPrompt || screen != Screen.PARENT_SETTINGS) return
            if (!SetupResumePolicy.ownPromptReturnIsFresh(openedAtMs, nowMs)) screen = Screen.CHILD_HOME
        }

        /** `onStart`. A dialog-style prompt only pauses the screen, so this is not called on that way back. */
        fun start() = closeIfStale()

        /** A result callback that redraws the status screen (#1725). */
        fun promptResult() {
            if (!checkOnlyInStart) closeIfStale()
            resultPending = false
            val keeps = SetupResumePolicy.statusRefreshKeepsParentSettings(true, GuidedStage.STATUS, screen == Screen.PARENT_SETTINGS)
            screen = if (keeps) Screen.PARENT_SETTINGS else Screen.CHILD_HOME
        }

        /** The PIN screen's result. */
        fun pinResult(verified: Boolean, action: () -> Unit) {
            if (!checkOnlyInStart) closeIfStale()
            resultPending = false
            if (verified) {
                // A verified PIN is the fresh authorization: the window counts from it.
                openedAtMs = nowMs
                action()
            } else {
                screen = Screen.CHILD_HOME
            }
        }

        fun resume() {
            if (!checkOnlyInStart) closeIfStale()
            val returning = awaitingOwnPrompt && !(bounded && resultPending)
            awaitingOwnPrompt = false
            resultPending = false
            val action = SetupResumePolicy.pairedResumeAction(
                pinConfigured = true,
                activeStage = GuidedStage.STATUS,
                parentSettingsVisible = screen == Screen.PARENT_SETTINGS,
                returningFromOwnPrompt = returning,
            )
            screen = if (action == PairedResumeAction.KEEP_PARENT_SETTINGS) Screen.PARENT_SETTINGS else Screen.CHILD_HOME
        }
    }

    private val window = SetupResumePolicy.OWN_PROMPT_RETURN_WINDOW_MS

    @Test
    fun `row 1 - at the head of 1724 an OS page left open reopens parent settings from Recents an hour later`() {
        // Control, and the finding: #1724's rule with no bound. This is what must not ship.
        val phone = PairedScreenModel(bounded = false)
        phone.openOsPage()
        phone.stop()
        phone.nowMs += 60 * 60_000L
        phone.start()
        phone.resume()
        assertEquals(Screen.PARENT_SETTINGS, phone.screen)
    }

    @Test
    fun `the same path now lands on Child Home, and the PIN is needed again`() {
        val phone = PairedScreenModel()
        phone.openOsPage()
        phone.stop()
        phone.nowMs += 60 * 60_000L
        phone.start()
        phone.resume()
        assertEquals(Screen.CHILD_HOME, phone.screen)
        // Nothing brings it back on a second resume either.
        phone.stop()
        phone.start()
        phone.resume()
        assertEquals(Screen.CHILD_HOME, phone.screen)
    }

    @Test
    fun `a return inside the window keeps parent settings, one millisecond past it does not`() {
        val onTime = PairedScreenModel()
        onTime.openOsPage()
        onTime.stop()
        onTime.nowMs += window
        onTime.start()
        onTime.resume()
        assertEquals(Screen.PARENT_SETTINGS, onTime.screen)

        val late = PairedScreenModel()
        late.openOsPage()
        late.stop()
        late.nowMs += window + 1
        late.start()
        late.resume()
        assertEquals(Screen.CHILD_HOME, late.screen)
    }

    @Test
    fun `a VPN consent answered after the window does not return to parent settings`() {
        // onStart runs before the result and before onResume, so the late result finds settings closed.
        val phone = PairedScreenModel()
        phone.openPromptForResult()
        phone.stop()
        phone.nowMs += window + 1
        phone.start()
        phone.promptResult()
        phone.resume()
        assertEquals(Screen.CHILD_HOME, phone.screen)

        val prompt = PairedScreenModel()
        prompt.openPromptForResult()
        prompt.stop()
        prompt.nowMs += 20_000L
        prompt.start()
        prompt.promptResult()
        prompt.resume()
        assertEquals("answered in 20 s: #1725 still holds", Screen.PARENT_SETTINGS, prompt.screen)
    }

    @Test
    fun `a dialog-style prompt answered inside the window keeps parent settings with no fresh start`() {
        // Pause, result, resume: `onStop` and `onStart` never run. The normal in-window return.
        val withResult = PairedScreenModel()
        withResult.openPromptForResult()
        withResult.nowMs += 30_000L
        withResult.promptResult()
        withResult.resume()
        assertEquals(Screen.PARENT_SETTINGS, withResult.screen)

        val noResult = PairedScreenModel()
        noResult.openOsPage()
        noResult.nowMs += window
        noResult.resume()
        assertEquals(Screen.PARENT_SETTINGS, noResult.screen)
    }

    @Test
    fun `an expired pause-to-resume return that never gets a fresh start closes parent settings`() {
        // Result first, then resume: the result's redraw must not keep the screen.
        val withResult = PairedScreenModel()
        withResult.openPromptForResult()
        withResult.nowMs += window + 1
        withResult.promptResult()
        assertEquals("the result handler checks the age itself", Screen.CHILD_HOME, withResult.screen)
        withResult.resume()
        assertEquals(Screen.CHILD_HOME, withResult.screen)

        // No result at all: resume checks before it consumes the prompt state.
        val noResult = PairedScreenModel()
        noResult.openOsPage()
        noResult.nowMs += window + 1
        noResult.resume()
        assertEquals(Screen.CHILD_HOME, noResult.screen)

        // Control: with the check in onStart only (the first fix), both paths kept parent settings.
        val firstFix = PairedScreenModel(checkOnlyInStart = true)
        firstFix.openPromptForResult()
        firstFix.nowMs += 60 * 60_000L
        firstFix.promptResult()
        firstFix.resume()
        assertEquals(Screen.PARENT_SETTINGS, firstFix.screen)
    }

    @Test
    fun `a PIN verified by a late dialog-path result still opens parent settings`() {
        val phone = PairedScreenModel()
        phone.openPromptForResult()
        phone.nowMs += 5 * 60_000L
        var opened = false
        phone.pinResult(verified = true) { opened = true; phone.screen = Screen.PARENT_SETTINGS }
        phone.resume()
        assertTrue(opened)
        assertEquals("the PIN was just verified", Screen.PARENT_SETTINGS, phone.screen)
    }

    @Test
    fun `a prompt launched for a result that resumes the screen without answering is not a return`() {
        val phone = PairedScreenModel()
        phone.openPromptForResult()
        phone.stop()
        phone.nowMs += 5_000L
        phone.start()
        phone.resume()
        assertEquals(Screen.CHILD_HOME, phone.screen)
    }

    @Test
    fun `a PIN typed slowly and correctly still opens parent settings`() {
        // From Child Home nothing is on display to close, and the PIN was just verified.
        val fromHome = PairedScreenModel(screen = Screen.CHILD_HOME)
        fromHome.openPromptForResult()
        fromHome.stop()
        fromHome.nowMs += 5 * 60_000L
        fromHome.start()
        fromHome.pinResult(verified = true) { fromHome.screen = Screen.PARENT_SETTINGS }
        fromHome.resume()
        assertEquals(Screen.PARENT_SETTINGS, fromHome.screen)

        // Re-pair's PIN left open past the window and then cancelled: closed.
        val fromSettings = PairedScreenModel()
        fromSettings.openPromptForResult()
        fromSettings.stop()
        fromSettings.nowMs += 5 * 60_000L
        fromSettings.start()
        assertEquals(Screen.CHILD_HOME, fromSettings.screen)
        fromSettings.pinResult(verified = false) { }
        fromSettings.resume()
        assertEquals(Screen.CHILD_HOME, fromSettings.screen)
    }

    @Test
    fun `a launcher tap is unchanged - it clears the flags and opens Child Home, inside or outside the window`() {
        // `onNewIntent` for a launcher intent resolves the launch stage with no setup handoff and no prompt return.
        for (pin in listOf(true)) {
            assertEquals(
                GuidedStage.STATUS,
                SetupResumePolicy.resolvePairedLaunchStage(
                    pinConfigured = pin,
                    activeStage = GuidedStage.STATUS,
                    openDeviceSetup = false,
                    returningFromSetupPrompt = false,
                ),
            )
        }
        val activity = readSource("src/main/java/com/familyshield/agent/setup/PairingActivity.kt")
        val launcher = activity.substringAfter("override fun onNewIntent(intent: Intent) {", "")
            .substringBefore("private fun isLauncherIntent(", "")
            .substringAfter("if (isLauncherIntent(intent)) {", "")
        assertTrue(launcher.contains("forceLegacyStatusView = false"))
        assertTrue(launcher.contains("legacyStatusVisible = false"))
        assertTrue(launcher.contains("awaitingExternalSetupReturn = false"))
        assertTrue(launcher.contains("returningFromSetupPrompt = false"))
    }

    @Test
    fun `freshness is the app's PIN grace, on the monotonic clock, and fails closed`() {
        assertEquals(TamperScreenPolicy.GRACE_MS, window)
        assertEquals(120_000L, window)
        assertTrue(SetupResumePolicy.ownPromptReturnIsFresh(1_000L, 1_000L))
        assertTrue(SetupResumePolicy.ownPromptReturnIsFresh(1_000L, 1_000L + window))
        assertFalse(SetupResumePolicy.ownPromptReturnIsFresh(1_000L, 1_001L + window))
        assertFalse("no stamp", SetupResumePolicy.ownPromptReturnIsFresh(0L, 5_000L))
        assertFalse("a reboot resets the clock below the stamp", SetupResumePolicy.ownPromptReturnIsFresh(900_000L, 4_000L))
        assertFalse(SetupResumePolicy.ownPromptReturnIsFresh(-5L, 10L))
    }

    @Test
    fun `onStart closes a stale parent settings before any result or resume can keep it`() {
        val activity = readSource("src/main/java/com/familyshield/agent/setup/PairingActivity.kt")
        val start = activity.substringAfter("override fun onStart() {", "").substringBefore("override fun onPause()", "")
        assertTrue(
            "first thing after super.onStart()",
            Regex("^\\s*super\\.onStart\\(\\)\\s*closeParentSettingsIfReturnIsStale\\(\\)").containsMatchIn(start),
        )
        val close = activity.substringAfter("private fun closeParentSettingsIfReturnIsStale() {", "")
            .substringBefore("override fun onStop()", "")
        assertTrue(close.contains("if (!awaitingExternalSetupReturn || !legacyStatusVisible) return"))
        assertTrue(
            close.contains("SetupResumePolicy.ownPromptReturnIsFresh(ownPromptOpenedAtElapsedMs, SystemClock.elapsedRealtime())"),
        )
        assertTrue(close.contains("legacyStatusVisible = false"))
        assertTrue(close.contains("forceLegacyStatusView = false"))
        assertTrue(close.contains("DeviceSetupHandoffGate.clear()"))
    }

    @Test
    fun `every prompt this screen opens stamps the clock, because the flag's own setter does it`() {
        val activity = readSource("src/main/java/com/familyshield/agent/setup/PairingActivity.kt")
        val setter = activity.substringAfter("private var awaitingExternalSetupReturn = false\n", "")
            .substringBefore("private var ownPromptOpenedAtElapsedMs", "")
        assertTrue(setter.trimStart().startsWith("set(value) {"))
        assertTrue(setter.contains("ownPromptOpenedAtElapsedMs = SystemClock.elapsedRealtime()"))
        assertEquals(
            "the stamp is written in the setter and when a PIN is verified, nowhere else",
            2,
            Regex("ownPromptOpenedAtElapsedMs = SystemClock\\.elapsedRealtime\\(\\)").findAll(activity).count(),
        )
        val pinOk = activity.substringAfter("private val guardLauncher = registerForActivityResult(", "")
            .substringAfter("if (result.resultCode == RESULT_OK) {", "").substringBefore("} else {", "")
        assertTrue(
            "a verified PIN restarts the window before its action runs",
            pinOk.indexOf("ownPromptOpenedAtElapsedMs = SystemClock.elapsedRealtime()") in 0 until pinOk.indexOf("action?.invoke()"),
        )
    }

    @Test
    fun `the four prompts launched for a result are marked pending and their callbacks clear it first`() {
        val activity = readSource("src/main/java/com/familyshield/agent/setup/PairingActivity.kt")
        for (launch in listOf("guardLauncher.launch(", "vpnConsentLauncher.launch(", "deviceAdminLauncher.launch(", "disclosureLauncher.launch(")) {
            val before = activity.substringBefore(launch).takeLast(400)
            assertTrue(
                launch,
                before.lastIndexOf("awaitingExternalSetupReturn = true") in 0 until before.lastIndexOf("ownPromptResultPending = true"),
            )
        }
        for (launcher in listOf("guardLauncher", "vpnConsentLauncher", "deviceAdminLauncher")) {
            val body = activity.substringAfter("private val $launcher = registerForActivityResult(ActivityResultContracts.StartActivityForResult()) { result ->\n", "")
            assertTrue(
                launcher,
                Regex("^\\s*closeParentSettingsIfReturnIsStale\\(\\)\\s*ownPromptResultPending = false").containsMatchIn(body),
            )
        }
        val disclosure = activity.substringAfter("private val disclosureLauncher = registerForActivityResult(DisclosureActivity.Contract()) { agreed ->\n", "")
        assertTrue(
            "disclosureLauncher",
            Regex("^\\s*closeParentSettingsIfReturnIsStale\\(\\)\\s*ownPromptResultPending = false").containsMatchIn(disclosure),
        )
        val resume = activity.substringAfter("override fun onResume() {", "").substringBefore("lifecycleScope.launch", "")
        assertTrue(resume.contains("val returningFromExternalSetup = awaitingExternalSetupReturn && !ownPromptResultPending"))
    }

    @Test
    fun `the age is checked first in onResume and first in every activity-result callback`() {
        val activity = readSource("src/main/java/com/familyshield/agent/setup/PairingActivity.kt")
        val resume = activity.substringAfter("override fun onResume() {", "").substringBefore("lifecycleScope.launch", "")
        assertTrue(
            "before the prompt state is consumed",
            resume.indexOf("closeParentSettingsIfReturnIsStale()") in 0 until resume.indexOf("awaitingExternalSetupReturn = false"),
        )
        assertTrue(
            resume.indexOf("closeParentSettingsIfReturnIsStale()") < resume.indexOf("val returningFromExternalSetup"),
        )
        // Every registered callback: the first statement of its body is the check. The comms callback is a
        // one-line call to its named handler (CommsGrantWiringTest binds to that shape), so the check is the
        // handler's first statement.
        val callbacks = Regex("registerForActivityResult\\((?:[^{]*?)\\)\\s*\\{(?:\\s*\\w+\\s*->)?\\s*(\\S[^\\n]*)", RegexOption.DOT_MATCHES_ALL)
            .findAll(activity).map { it.groupValues[1].trim() }.toList()
        assertEquals("guide, admin, disclosure, VPN, PIN, comms, location, notifications, background location, QR scan", 10, callbacks.size)
        assertEquals(listOf("onCommsPermissionsResult() }"), callbacks.filter { it != "closeParentSettingsIfReturnIsStale()" })
        val comms = activity.substringAfter("private fun onCommsPermissionsResult() {", "")
        assertTrue(comms.trimStart().startsWith("closeParentSettingsIfReturnIsStale()"))
    }

    private fun readSource(path: String): String {
        val candidates = listOf(File(path), File("app/$path"), File("apps/child-android/app/$path"))
        return candidates.first { it.exists() }.readText()
    }
}
