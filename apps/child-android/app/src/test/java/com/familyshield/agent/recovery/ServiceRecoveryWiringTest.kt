package com.familyshield.agent.recovery

import java.io.File
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * Issue #1085, Hydrogen's #1098 review: three facts `ServiceRecoveryPolicy` cannot read for itself, each of
 * which the reviewed tree read from the wrong source — and the policy rows stayed green, because a pure row
 * cannot see which reader the production code called.
 *
 * - `tunnelRunning` came from `VpnState.isEstablished`, a persisted flag cleared only in `onDestroy`, so
 *   after a kill it read `true` and the filter was never restarted. The in-process `tunnelMode` is `null` in
 *   a fresh process by construction.
 * - the location start checked fine-or-coarse only, skipping `LocationStartPolicy`, which is how a background
 *   worker starts `LocationService` without the background grant on API 29+ and crashes (#128/#132 again).
 * - the accessibility check hand-rolled the Settings split and never asked whether the service is bound,
 *   which is the exact state a MIUI kill leaves.
 *
 * Read as text, the technique `LocationServiceStartSitesTest` and `CapabilityWiringTest` use: a reference,
 * not the semantics. The semantics are `ServiceRecoveryPolicyTest` and `LocationStartPolicyTest`.
 *
 * Mutants: point any reader back at the old source and the matching row goes red.
 */
class ServiceRecoveryWiringTest {

    private val source = sourceFile("app/src/main/java/com/familyshield/agent/recovery/ServiceRecovery.kt")

    private val lockRecovery = sourceFile("app/src/main/java/com/familyshield/agent/recovery/LockRecovery.kt")

    /**
     * The source with `//` comments removed. A scan that reads comments too fails on the note that explains the
     * finding (it names the old flag), which is a test that punishes documentation. Strings containing `//` are
     * not handled; this file has none, and a false positive would be obvious rather than silent.
     */
    private val code = source.lineSequence().joinToString(System.lineSeparator()) { line ->
        val cut = line.indexOf("//")
        if (cut < 0) line else line.substring(0, cut)
    }

    @Test
    fun `the tunnel fact is the in-process mode, not the persisted flag`() {
        assertTrue(
            "readState must ask the process, not SharedPreferences",
            source.contains("tunnelRunning = FilterVpnService.tunnelMode != null"),
        )
        assertFalse(
            "the persisted established flag stays true after a kill, which is what kept the filter down",
            code.contains("VpnState.isEstablished"),
        )
    }

    @Test
    fun `the location start goes through the background-start policy`() {
        assertTrue(source.contains("LocationStartPolicy.shouldStart("))
        assertTrue(
            "and asks for the background grant, which is what API 29+ actually requires",
            source.contains("Manifest.permission.ACCESS_BACKGROUND_LOCATION"),
        )
        assertTrue(source.contains("apiLevel = Build.VERSION.SDK_INT"))
    }

    @Test
    fun `the accessibility report separates switched off from not bound`() {
        assertTrue(
            "the shared parser handles the global switch and the pkg/.Class form",
            source.contains("AccessibilityOffPolicy.isEffectivelyEnabled("),
        )
        assertTrue(
            "and being bound is a different fact from being enabled",
            source.contains("accessibilityBound = AccessibilityMonitorService.isRunning"),
        )
    }

    @Test
    fun `a background lock launch is guarded and reorders instead of stacking`() {
        assertTrue(
            "Android 10+ drops the launch with neither the overlay app-op nor a bound service",
            lockRecovery.contains("SDK_INT >= Build.VERSION_CODES.Q && !Settings.canDrawOverlays(context)"),
        )
        assertTrue(lockRecovery.contains("FLAG_ACTIVITY_REORDER_TO_FRONT"))
    }

    @Test
    fun `every background start of Lock goes through the one check`() {
        // Mutant: a direct start in either place skips the exceptions for SOS, the PIN screen, a ring and calls.
        val boot = sourceFile("app/src/main/java/com/familyshield/agent/receivers/BootReceiver.kt")
        assertTrue(source.contains("showLock = { step(\"lock screen\") { LockRecovery.check(context) } }"))
        assertTrue(boot.contains("LockRecovery.check(ctx)"))
        assertFalse(code.contains("LockActivity::class.java"))
        assertFalse(boot.contains("LockActivity::class.java"))
    }

    @Test
    fun `a Lock command looks before it locks the phone or starts Lock`() {
        // Mutant: lockNow() before the look turns the screen off during SOS.
        val dispatcher = sourceFile("app/src/main/java/com/familyshield/agent/commands/CommandDispatcher.kt")
        val raise = dispatcher.substringAfter("private fun raiseLock(").substringBefore("private fun waitWithLock(")
        val look = raise.indexOf("LockRecovery.holdsCommand(context)")
        assertTrue(look >= 0 && look < raise.indexOf("deviceAdmin.lockNow()"))
        assertTrue(look < raise.indexOf("context.startActivity("))
        assertFalse(dispatcher.replace(raise, "").contains("lockNow()\n"))
    }

    @Test
    fun `a ring tone alone is no call, any app can set it`() {
        // Mutant: an app that keeps the ring mode on would hold Lock back without end.
        val call = lockRecovery.substringAfter("private fun callRunning(").substringBefore("private fun start(")
        assertFalse(call.contains("MODE_RINGTONE"))
        assertTrue(lockRecovery.contains("IncomingRingWindow.isSharedRinging("))
    }

    @Test
    fun `every button that opens SOS says so before the screen starts`() {
        // Mutant: without it Lock can come up between the tap and the start of the SOS screen; removing either
        // LockActivity.onNewIntent or LockActivity.openSos noteOpening() must fail this test independently.
        val path = "app/src/main/java/com/familyshield/agent/"
        fun assertNotedBeforeStart(label: String, body: String) {
            val noted = body.indexOf("SosActivity.noteOpening()")
            assertTrue(label, noted >= 0 && noted < body.indexOf("SosActivity::class.java", noted))
        }
        val lock = sourceFile(path + "commands/LockActivity.kt")
        assertNotedBeforeStart(
            "LockActivity.onNewIntent",
            lock.substringAfter("override fun onNewIntent(").substringBefore("private fun currentEffectiveMode("),
        )
        assertNotedBeforeStart(
            "LockActivity.openSos",
            lock.substringAfter("private fun openSos()").substringBefore("companion object"),
        )
        for (file in listOf("enforcement/BlockActivity.kt", "location/LocationOffBlockActivity.kt", "setup/PairingActivity.kt", "sos/SosTileService.kt")) {
            assertNotedBeforeStart(file, sourceFile(path + file))
        }
        val service = sourceFile(path + "services/AccessibilityMonitorService.kt")
        assertTrue(service.contains("protectedOwnScreenShowing = GuardGateState.showing || SosActivity.isOpenOrOpening && !childLeftSos(snapshot),"))
        assertTrue(service.contains("val protectedOwnScreenShowing = GuardGateState.showing || SosActivity.isOpenOrOpening"))
    }

    @Test
    fun `MIUI force-stop ACCESSIBILITY_OFF also reaches the accessibility tamper alert path (#1085)`() {
        // Mutant: checking only Gap.ACCESSIBILITY_UNBOUND (the pre-#1085 bug) silently drops
        // MIUI App Info -> Force Stop where Settings.Secure is cleared (ACCESSIBILITY_OFF / DISABLED).
        assertTrue(
            "ServiceRecovery.runWith must alert for both ACCESSIBILITY_OFF and ACCESSIBILITY_UNBOUND",
            source.contains("ServiceRecoveryPolicy.shouldReportAccessibilityGap(plan.gaps)"),
        )
        assertTrue(
            "ServiceRecovery must route through ServiceRecoveryPolicy.accessibilityGapAction",
            source.contains("ServiceRecoveryPolicy.accessibilityGapAction("),
        )
        assertFalse(
            "ServiceRecovery must not return early for DISABLED bindingState before handling ACCESSIBILITY_OFF",
            code.contains("if (bindingState != com.familyshield.agent.setup.AccessibilityBindingState.ENABLED_BUT_NOT_BOUND) return"),
        )
    }

    @Test
    fun `guard opening burst folds duplicate count only after keeping the PIN gate launch (#1085)`() {
        val monitorSource = sourceFile("app/src/main/java/com/familyshield/agent/services/AccessibilityMonitorService.kt")
        val stepInBody = monitorSource.substringAfter("private fun stepIn(").substringBefore("private fun coverSharedProtectionScreens(")
        val launchIdx = stepInBody.indexOf("TamperGuardTaskActivity::class.java")
        val burstIdx = stepInBody.indexOf("GuardAttemptWindow.isSameOpeningBurst(")
        val recordIdx = stepInBody.indexOf("GuardAttemptWindow.record(")
        // Mutant A: omitting isSameOpeningBurst inflates 1 MIUI App-info open into count=2.
        // Mutant B: checking isSameOpeningBurst before startActivity would skip launching the PIN gate on a new window (osra-security#7).
        assertTrue("stepIn must still launch TamperGuardTaskActivity first", launchIdx >= 0)
        assertTrue("stepIn must guard GuardAttemptWindow.record with GuardAttemptWindow.isSameOpeningBurst", burstIdx > launchIdx)
        assertTrue("isSameOpeningBurst must run before GuardAttemptWindow.record", recordIdx > burstIdx)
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
