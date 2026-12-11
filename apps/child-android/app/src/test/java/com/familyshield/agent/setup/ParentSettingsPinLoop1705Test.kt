package com.familyshield.agent.setup

import java.io.File
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * Issue #1705 (Ahmed, Redmi, Child 1788): "Parent settings" accepted the PIN and dropped back to Child Home.
 *
 * Android delivers the PIN screen's result before `onResume`. The decision rows are pure; the order rows replay
 * the activity's own four fields through `onActivityResult` then `onResume`; the wiring rows read the source,
 * because the activity itself needs a device (Ahmed's Redmi row and the Flip4 row on the PR are that proof).
 */
class ParentSettingsPinLoop1705Test {

    private enum class Screen { CHILD_HOME, PARENT_SETTINGS }

    /**
     * The fields `PairingActivity` keeps for a paired phone with a PIN whose setup is finished, and the three
     * callbacks in the order Android runs them. `resume` takes its decision from the policy under test.
     */
    private class PairedScreenModel(
        var screen: Screen = Screen.CHILD_HOME,
        private val decide: (parentSettingsVisible: Boolean, returning: Boolean) -> PairedResumeAction = { v, r ->
            SetupResumePolicy.pairedResumeAction(
                pinConfigured = true,
                activeStage = GuidedStage.STATUS,
                parentSettingsVisible = v,
                returningFromOwnPrompt = r,
            )
        },
    ) {
        private var awaitingOwnPrompt = false
        private var pending: (() -> Unit)? = null

        fun requirePin(action: () -> Unit) {
            pending = action
            awaitingOwnPrompt = true
        }

        fun openOwnPrompt() {
            awaitingOwnPrompt = true
        }

        /** `onStop`: leaving without a prompt of our own closes parent settings (#1647 Item A). */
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

        /** `guardLauncher`'s callback. */
        fun activityResult(pinVerified: Boolean) {
            val action = pending
            pending = null
            if (pinVerified) action?.invoke() else screen = Screen.CHILD_HOME
        }

        fun resume() {
            val returning = awaitingOwnPrompt
            awaitingOwnPrompt = false
            when (decide(screen == Screen.PARENT_SETTINGS, returning)) {
                PairedResumeAction.KEEP_PARENT_SETTINGS -> screen = Screen.PARENT_SETTINGS
                PairedResumeAction.RENDER_STAGE -> screen = Screen.CHILD_HOME
                PairedResumeAction.CONTINUE_SETUP -> error("no guided stage is active in these rows")
            }
        }
    }

    @Test
    fun `a correct PIN lands on parent settings and stays there after onResume`() {
        val phone = PairedScreenModel()
        phone.requirePin { phone.screen = Screen.PARENT_SETTINGS }
        phone.stop()
        phone.activityResult(pinVerified = true)
        assertEquals(Screen.PARENT_SETTINGS, phone.screen)
        phone.resume()
        assertEquals("onResume must not replace the screen the PIN just opened", Screen.PARENT_SETTINGS, phone.screen)
    }

    @Test
    fun `the rule in the released build drops the same sequence back to Child Home`() {
        // Control: 1788 resolved every resume at the STATUS stage to "render the stage". Same order, same
        // fields, the old decision; this is Ahmed's finding, and it is why the row above is not vacuous.
        val phone = PairedScreenModel(decide = { _, _ -> PairedResumeAction.RENDER_STAGE })
        phone.requirePin { phone.screen = Screen.PARENT_SETTINGS }
        phone.stop()
        phone.activityResult(pinVerified = true)
        phone.resume()
        assertEquals(Screen.CHILD_HOME, phone.screen)
    }

    @Test
    fun `Re-pair asked from parent settings returns to parent settings after its PIN`() {
        val phone = PairedScreenModel(screen = Screen.PARENT_SETTINGS)
        var confirmShown = false
        phone.requirePin { confirmShown = true }
        phone.stop()
        phone.activityResult(pinVerified = true)
        phone.resume()
        assertTrue("the Re-pair confirmation is offered", confirmShown)
        assertEquals("Cancel on that dialog leaves the parent in settings", Screen.PARENT_SETTINGS, phone.screen)
    }

    @Test
    fun `a prompt opened from parent settings returns to parent settings`() {
        // The VPN consent sheet opened from the web filter row.
        val phone = PairedScreenModel(screen = Screen.PARENT_SETTINGS)
        phone.openOwnPrompt()
        phone.stop()
        phone.resume()
        assertEquals(Screen.PARENT_SETTINGS, phone.screen)
    }

    @Test
    fun `a PIN prompt that is not passed never leaves parent settings open`() {
        val fromHome = PairedScreenModel()
        fromHome.requirePin { fromHome.screen = Screen.PARENT_SETTINGS }
        fromHome.stop()
        fromHome.activityResult(pinVerified = false)
        fromHome.resume()
        assertEquals(Screen.CHILD_HOME, fromHome.screen)

        // Asked from inside parent settings (Re-pair, Remove protection) and abandoned: closed, not kept.
        val fromSettings = PairedScreenModel(screen = Screen.PARENT_SETTINGS)
        fromSettings.requirePin { }
        fromSettings.stop()
        fromSettings.activityResult(pinVerified = false)
        fromSettings.resume()
        assertEquals(Screen.CHILD_HOME, fromSettings.screen)
    }

    @Test
    fun `leaving to Home from parent settings still comes back to Child Home`() {
        // #1647 Item A is unchanged: no prompt of our own, so onStop closes parent settings.
        val phone = PairedScreenModel(screen = Screen.PARENT_SETTINGS)
        phone.stop()
        phone.resume()
        assertEquals(Screen.CHILD_HOME, phone.screen)
    }

    @Test
    fun `the decision keeps parent settings only for a PIN-holding phone returning from its own prompt`() {
        fun action(pin: Boolean, stage: GuidedStage?, visible: Boolean, returning: Boolean) =
            SetupResumePolicy.pairedResumeAction(pin, stage, visible, returning)
        for (stage in listOf(null, GuidedStage.STATUS)) {
            assertEquals(PairedResumeAction.KEEP_PARENT_SETTINGS, action(true, stage, visible = true, returning = true))
            assertEquals(PairedResumeAction.RENDER_STAGE, action(true, stage, visible = true, returning = false))
            assertEquals(PairedResumeAction.RENDER_STAGE, action(true, stage, visible = false, returning = true))
            assertEquals(PairedResumeAction.RENDER_STAGE, action(true, stage, visible = false, returning = false))
            // ADR-0010 §2: no PIN, no parent settings; the stage resolver sends this phone to the PIN step.
            assertEquals(PairedResumeAction.RENDER_STAGE, action(false, stage, visible = true, returning = true))
        }
        for (stage in GuidedStage.values().filter { it != GuidedStage.STATUS }) {
            assertEquals(stage.name, PairedResumeAction.CONTINUE_SETUP, action(true, stage, visible = true, returning = true))
            assertEquals(stage.name, PairedResumeAction.CONTINUE_SETUP, action(true, stage, visible = false, returning = false))
        }
    }

    @Test
    fun `onResume takes its decision from the policy and keeps parent settings without re-rendering the stage`() {
        val activity = readSource("src/main/java/com/familyshield/agent/setup/PairingActivity.kt")
        val resume = activity.substringAfter("override fun onResume() {", "")
            .substringBefore("private fun onPermissionOrActionReturned(", "")
        assertTrue("onResume asks the policy", resume.contains("SetupResumePolicy.pairedResumeAction("))
        assertTrue(resume.contains("parentSettingsVisible = legacyStatusVisible"))
        assertTrue(resume.contains("returningFromOwnPrompt = returningFromExternalSetup"))
        val keep = resume.substringAfter("PairedResumeAction.KEEP_PARENT_SETTINGS -> {", "")
            .substringBefore("PairedResumeAction.RENDER_STAGE", "")
        assertTrue("the kept screen is refreshed as parent settings", keep.contains("forceLegacyStatusView = true"))
        assertTrue(keep.contains("showStatus()"))
        assertFalse("the kept screen is not sent through the stage renderer", keep.contains("renderStage("))
        assertEquals(
            "the stage is rendered from one place in onResume",
            1,
            Regex("renderStage\\(").findAll(resume).count(),
        )
    }

    @Test
    fun `every guarded action marks the PIN prompt as its own and a refused PIN closes parent settings`() {
        val activity = readSource("src/main/java/com/familyshield/agent/setup/PairingActivity.kt")
        val gate = activity.substringAfter("private fun requirePinWithStatus(", "").substringBefore("private fun showComplete()", "")
        assertTrue(
            "the prompt is marked before it is launched, so onStop does not reset and onResume knows the return",
            gate.indexOf("awaitingExternalSetupReturn = true") in 0 until gate.indexOf("guardLauncher.launch("),
        )
        assertEquals(
            "there is one launch of the PIN screen, shared by Parent settings, Finish setup, Re-pair, Remove and the MIUI confirms",
            1,
            Regex("guardLauncher\\.launch\\(").findAll(activity).count(),
        )
        val callback = activity.substringAfter("private val guardLauncher = registerForActivityResult(", "")
            .substringBefore("private fun ", "")
        val refused = callback.substringAfter("} else {", "")
        assertTrue(refused.contains("DeviceSetupHandoffGate.clear()"))
        assertTrue(refused.contains("legacyStatusVisible = false"))
        assertTrue(refused.contains("forceLegacyStatusView = false"))
    }

    private fun readSource(path: String): String {
        val candidates = listOf(File(path), File("app/$path"), File("apps/child-android/app/$path"))
        return candidates.first { it.exists() }.readText()
    }
}
