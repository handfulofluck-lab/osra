package com.familyshield.agent.security

import com.familyshield.agent.R
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File

/** #1304: "Remove protection" is reachable in the final UX, and the Settings guard says where it is. */
class RemoveProtectionReachable1304Test {

    @Test
    fun `a correct PIN on the Settings guard shows the where-to-remove hint`() {
        assertEquals(R.string.pin_gate_settings_unlocked_hint,
            SettingsGuardPostUnlockHint.messageRes(TamperGuardActivity.REASON_SETTINGS, manageSpace = false))
    }

    @Test
    fun `no hint when the parent already asked for the action or the App-info route opens management`() {
        for (reason in listOf(TamperGuardActivity.REASON_REPAIR, TamperGuardActivity.REASON_REMOVE, TamperGuardActivity.REASON_RING)) {
            assertNull(reason, SettingsGuardPostUnlockHint.messageRes(reason, manageSpace = false))
        }
        assertNull(SettingsGuardPostUnlockHint.messageRes(TamperGuardActivity.REASON_SETTINGS, manageSpace = true))
        assertNull(SettingsGuardPostUnlockHint.messageRes(TamperGuardActivity.REASON_REMOVE, manageSpace = true))
    }

    private fun source(path: String): String {
        val candidates = listOf(File(path), File("app/$path"), File("apps/child-android/app/$path"))
        return candidates.first { it.exists() }.readText()
    }

    @Test
    fun `Child Home passes the Parent settings row its copy and wires it to device setup`() {
        // The Compose row cannot run on the JVM; these pins fail if the row loses its copy or its click target.
        val activity = source("src/main/java/com/familyshield/agent/setup/PairingActivity.kt")
        assertTrue(activity.contains("parentSettingsTitle = getString(R.string.c01_parent_settings)"))
        assertTrue(activity.contains("parentSettingsSubtitle = getString(R.string.c01_parent_settings_subtitle)"))
        val screen = source("src/main/java/com/familyshield/agent/ui/home/ChildHomeScreen.kt")
        assertTrue(screen.contains("onOpenParentSettings = onOpenDeviceSetup"))
        assertTrue(screen.contains("onClick = onOpenParentSettings"))
    }

    @Test
    fun `device setup still PIN-gates Remove protection and Re-pair`() {
        val activity = source("src/main/java/com/familyshield/agent/setup/PairingActivity.kt")
        // #1419 (Batch B) routes Remove protection through requirePinWithStatus: the guard result (true only
        // after TamperGuardActivity returns RESULT_OK) is the proof passed to removeAdmin. A direct call or a
        // hard-coded `pinVerified = true` must fail this pin (Codex review on #1499).
        val removeBlock = activity.substringAfter("requirePinWithStatus(TamperGuardActivity.REASON_REMOVE) { pinVerified ->", "")
            .substringBefore("lifecycleScope.launch", "")
        assertTrue("Remove protection must enter requirePinWithStatus", removeBlock.isNotEmpty())
        assertTrue(removeBlock.contains("deviceAdmin.removeAdmin(pinVerified = pinVerified)"))
        assertEquals(1, Regex("""removeAdmin\(""").findAll(activity).count())
        assertFalse(activity.contains("removeAdmin(pinVerified = true)"))
        assertFalse(activity.contains("requirePin(TamperGuardActivity.REASON_REMOVE)"))
        // The guard passes `true` only on the PIN-verified path; the no-PIN path passes `false` ONLY
        // when PIN absence is positively confirmed (`CONFIRMED_ABSENT`), while `UNVERIFIABLE` stays closed.
        assertTrue(activity.contains("ParentPinStatus.CONFIRMED_ABSENT -> { action(false); return }"))
        assertTrue(activity.contains("ParentPinStatus.UNVERIFIABLE -> { showTemporarilyUnavailableRetry(); return }"))
        assertTrue(activity.contains("pendingGuardedAction = { action(true) }"))
        assertTrue(activity.contains("guardLauncher.launch(Intent(this, TamperGuardActivity::class.java).putExtra(TamperGuardActivity.EXTRA_REASON, reason))"))
        assertTrue(activity.contains("requirePin(TamperGuardActivity.REASON_REPAIR)"))
    }

    @Test
    fun `the new strings exist in English and Arabic`() {
        val en = source("src/main/res/values/strings.xml")
        val ar = source("src/main/res/values-ar/strings.xml")
        for (key in listOf("c01_parent_settings", "c01_parent_settings_subtitle", "pin_gate_settings_unlocked_hint")) {
            assertTrue(key, en.contains("name=\"$key\""))
            assertTrue(key, ar.contains("name=\"$key\""))
        }
    }
}
