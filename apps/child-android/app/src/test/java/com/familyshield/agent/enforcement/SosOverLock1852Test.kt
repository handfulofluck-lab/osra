package com.familyshield.agent.enforcement

import com.familyshield.agent.commands.LockActivity
import com.familyshield.agent.location.LocationOffPolicy
import com.familyshield.agent.security.TamperScreen
import com.familyshield.agent.sos.SosActivity
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File

/**
 * #1852 (catalogue row AQ01): Child SOS must NEVER be covered by Device Lock, Bedtime, Block,
 * Filter Recovery, or Location-off overlays while [SosActivity] is showing — including during the
 * task-switch transition before `lastClassByPkg` updates to `SosActivity`.
 */
class SosOverLock1852Test {

    private val ownPkg = "com.osratech.child"

    private val facts = object : PackageFacts {
        override fun homePackages(): Set<String> = setOf("com.google.android.apps.nexuslauncher")
        override fun dialerRoleHolders(): Set<String> = setOf("com.google.android.dialer")
        override fun isSystemApp(packageName: String): Boolean =
            packageName.startsWith("com.android.") || packageName.startsWith("com.google.android.")
    }

    /**
     * #1852: `SosActivity.isShowing` tracks active instances via `VisibleScreens` and never goes
     * negative on unmatched stops.
     *
     * Mutant that breaks this test: returning a constant `false` from `SosActivity.isShowing`, or
     * decrementing below zero on extra `onStoppedVisible()` calls.
     */
    @Test
    fun `SosActivity isShowing tracks VisibleScreens lifecycle cleanly`() {
        while (SosActivity.isShowing) {
            SosActivity.onStoppedVisible()
        }
        assertFalse("SosActivity.isShowing must start false", SosActivity.isShowing)
        SosActivity.onStartedVisible()
        assertTrue("SosActivity.isShowing must be true after onStartedVisible", SosActivity.isShowing)
        SosActivity.onStartedVisible()
        SosActivity.onStoppedVisible()
        assertTrue("Nested start/stop must keep SosActivity.isShowing true until all instances stop", SosActivity.isShowing)
        SosActivity.onStoppedVisible()
        assertFalse("SosActivity.isShowing must clear after matching stop", SosActivity.isShowing)
        SosActivity.onStoppedVisible()
        assertFalse("Unmatched extra stop must not break subsequent starts", SosActivity.isShowing)
        SosActivity.onStartedVisible()
        assertTrue("Subsequent start after extra stop must immediately report true", SosActivity.isShowing)
        SosActivity.onStoppedVisible()
        assertFalse(SosActivity.isShowing)
    }

    /**
     * #1852: during the task transition from LockActivity to SosActivity, `lastClassByPkg` can
     * still hold `LockActivity` (or an unknown own window) while the launcher briefly appears in
     * `snapshot.windows`. Passing `protectedOwnScreenShowing = true` (from `SosActivity.isShowing`)
     * must suppress re-raising both manual Lock and Bedtime; once SOS closes (`false`), Lock/Bedtime
     * must return immediately.
     *
     * Mutant that breaks this test: removing the `if (protectedOwnScreenShowing) return false`
     * guard from `LockEnforcementPolicy.shouldReraise`, or removing `SosActivity` from
     * `LockEnforcementPolicy.PROTECTED_OWN_CLASSES`.
     */
    @Test
    fun `LockEnforcementPolicy shouldReraise protects SosActivity across Lock and Bedtime transitions`() {
        assertTrue(
            "SosActivity must stay in LockEnforcementPolicy.PROTECTED_OWN_CLASSES",
            "com.familyshield.agent.sos.SosActivity" in LockEnforcementPolicy.PROTECTED_OWN_CLASSES,
        )
        val transitionSnapshot = WindowSnapshot(
            activePackage = ownPkg,
            windows = listOf(
                VisibleWindow(ownPkg, inPictureInPicture = false),
                VisibleWindow("com.google.android.apps.nexuslauncher", inPictureInPicture = false),
            ),
        )
        for (mode in listOf(LockActivity.MODE_LOCKED, BedtimeLockPolicy.MODE_BEDTIME)) {
            assertFalse(
                "Active SOS ($mode) must not be covered during LockActivity -> SosActivity task swap",
                LockEnforcementPolicy.shouldReraise(
                    mode = mode,
                    snapshot = transitionSnapshot,
                    ownPackage = ownPkg,
                    facts = facts,
                    ownWindowClass = LockEnforcementPolicy.LOCK_ACTIVITY_CLASS,
                    protectedOwnScreenShowing = true,
                ),
            )
            assertTrue(
                "Paired control ($mode): after SOS closes, Lock/Bedtime must re-raise over launcher window",
                LockEnforcementPolicy.shouldReraise(
                    mode = mode,
                    snapshot = transitionSnapshot,
                    ownPackage = ownPkg,
                    facts = facts,
                    ownWindowClass = LockEnforcementPolicy.LOCK_ACTIVITY_CLASS,
                    protectedOwnScreenShowing = false,
                ),
            )
            assertFalse(
                "Single-package fallback ($mode) must stay uncovered while SOS is showing",
                LockEnforcementPolicy.shouldReraise(
                    mode = mode,
                    foregroundPackage = "com.google.android.apps.nexuslauncher",
                    ownPackage = ownPkg,
                    facts = facts,
                    ownWindowClass = LockEnforcementPolicy.UNKNOWN_OWN_WINDOW_CLASS,
                    protectedOwnScreenShowing = true,
                ),
            )
            assertTrue(
                "Paired control single-package fallback ($mode) must re-raise once SOS closes",
                LockEnforcementPolicy.shouldReraise(
                    mode = mode,
                    foregroundPackage = "com.google.android.apps.nexuslauncher",
                    ownPackage = ownPkg,
                    facts = facts,
                    ownWindowClass = LockEnforcementPolicy.UNKNOWN_OWN_WINDOW_CLASS,
                    protectedOwnScreenShowing = false,
                ),
            )
        }
    }

    /**
     * #1852: `shouldRaiseOnUserPresent` and `LocationOffPolicy.presentation` must likewise keep
     * SosActivity uncovered when `protectedOwnScreenShowing = true`, while restoring enforcement
     * when `protectedOwnScreenShowing = false`.
     *
     * Mutant that breaks this test: dropping `protectedOwnScreenShowing` from
     * `shouldRaiseOnUserPresent` or `LocationOffPolicy.presentation`.
     */
    @Test
    fun `shouldRaiseOnUserPresent and LocationOffPolicy keep SosActivity uncovered while showing`() {
        assertTrue(
            "SosActivity must stay in LocationOffPolicy.EXEMPT_OWN_CLASSES",
            "com.familyshield.agent.sos.SosActivity" in LocationOffPolicy.EXEMPT_OWN_CLASSES,
        )
        val launcherSnap = WindowSnapshot(
            activePackage = "com.google.android.apps.nexuslauncher",
            windows = listOf(VisibleWindow("com.google.android.apps.nexuslauncher", inPictureInPicture = false)),
        )
        for (mode in listOf(LockActivity.MODE_LOCKED, BedtimeLockPolicy.MODE_BEDTIME)) {
            assertFalse(
                "ACTION_USER_PRESENT ($mode) must not cover active SOS",
                LockEnforcementPolicy.shouldRaiseOnUserPresent(
                    mode = mode,
                    snapshot = launcherSnap,
                    ownPackage = ownPkg,
                    facts = facts,
                    ownWindowClass = LockEnforcementPolicy.UNKNOWN_OWN_WINDOW_CLASS,
                    lockScreenShowing = false,
                    protectedOwnScreenShowing = true,
                ),
            )
            assertTrue(
                "Paired control ACTION_USER_PRESENT ($mode): raises once SOS is closed",
                LockEnforcementPolicy.shouldRaiseOnUserPresent(
                    mode = mode,
                    snapshot = launcherSnap,
                    ownPackage = ownPkg,
                    facts = facts,
                    ownWindowClass = LockEnforcementPolicy.UNKNOWN_OWN_WINDOW_CLASS,
                    lockScreenShowing = false,
                    protectedOwnScreenShowing = false,
                ),
            )
        }

        val locWhileSos = LocationOffPolicy.presentation(
            locationOffActive = true,
            lockActive = false,
            ringing = false,
            keyguardLocked = false,
            protectedOwnScreenShowing = true,
            snapshot = launcherSnap,
            fallbackPackage = "com.google.android.apps.nexuslauncher",
            activeWindowClass = null,
            activeVisibleTexts = emptyList(),
            tamperScreen = TamperScreen.NONE,
            ownPackage = ownPkg,
            ownWindowClass = LockEnforcementPolicy.UNKNOWN_OWN_WINDOW_CLASS,
            facts = facts,
        )
        assertFalse("LocationOffBlockActivity must not raise while SOS is showing", locWhileSos.shouldRaise)
        assertEquals(emptySet<WindowBounds>(), locWhileSos.coveredWindows)

        val locAfterSos = LocationOffPolicy.presentation(
            locationOffActive = true,
            lockActive = false,
            ringing = false,
            keyguardLocked = false,
            protectedOwnScreenShowing = false,
            snapshot = launcherSnap,
            fallbackPackage = "com.google.android.apps.nexuslauncher",
            activeWindowClass = null,
            activeVisibleTexts = emptyList(),
            tamperScreen = TamperScreen.NONE,
            ownPackage = ownPkg,
            ownWindowClass = LockEnforcementPolicy.UNKNOWN_OWN_WINDOW_CLASS,
            facts = facts,
        )
        assertTrue("Paired control: LocationOffBlockActivity must raise once SOS closes", locAfterSos.shouldRaise)
    }

    /**
     * #1852 wiring contract: verifies `SosActivity.isShowing` is wired into every overlay re-raise
     * site (Lock/Bedtime, keyguard user-present, Location-off, Filter Recovery, Visible Blocks, and
     * `LocationOffController.launchBlockScreenIfAllowed`).
     *
     * Mutant that breaks this test: dropping `SosActivity.isShowing` from any of the overlay gates
     * in `AccessibilityMonitorService` or `LocationOffController`, or omitting `onStart`/`onStop`
     * visibility hooks in `SosActivity`.
     */
    @Test
    fun `SosActivity isShowing is wired into all overlay enforcement sites`() {
        val mainRoot = File("src/main").takeIf { it.isDirectory } ?: File("app/src/main")
        val sosSrc = File(mainRoot, "java/com/familyshield/agent/sos/SosActivity.kt").readText()
        val svcSrc = File(mainRoot, "java/com/familyshield/agent/services/AccessibilityMonitorService.kt").readText()
        val locCtrlSrc = File(mainRoot, "java/com/familyshield/agent/location/LocationOffController.kt").readText()

        assertTrue(
            "SosActivity must track visibility via VisibleScreens and onStart/onStop/onDestroy hooks",
            sosSrc.contains("VisibleScreens()") &&
                sosSrc.contains("override fun onStart()") &&
                sosSrc.contains("override fun onStop()") &&
                sosSrc.contains("override fun onDestroy()") &&
                sosSrc.contains("onStartedVisible()") &&
                sosSrc.contains("onStoppedVisible()"),
        )

        val enforceLockFn = svcSrc.substringAfter("private fun enforceLockState(").substringBefore("private fun ")
        assertTrue(
            "enforceLockState must include SosActivity.isShowing in protectedOwnScreenShowing",
            enforceLockFn.contains("GuardGateState.showing || SosActivity.isShowing"),
        )

        val userPresentFn = svcSrc.substringAfter("private fun onUserPresentLockCheck()").substringBefore("private fun enforceLockState(")
        assertTrue(
            "onUserPresentLockCheck must include SosActivity.isShowing in protectedOwnScreenShowing",
            userPresentFn.contains("GuardGateState.showing || SosActivity.isShowing"),
        )

        val locOffFn = svcSrc.substringAfter("private fun enforceLocationOffBlock(").substringBefore("private fun raiseBlockOrTimeLimit(")
        assertTrue(
            "enforceLocationOffBlock must include SosActivity.isShowing in protectedOwnScreenShowing",
            locOffFn.contains("GuardGateState.showing || SosActivity.isShowing"),
        )

        val resolveOwnFn = svcSrc.substringAfter("private fun resolveOwnLockWindowClass()").substringBefore("private fun onUserPresentLockCheck()")
        assertTrue(
            "resolveOwnLockWindowClass must exempt SosActivity.isShowing",
            resolveOwnFn.contains("!SosActivity.isShowing"),
        )

        val filterRecoveryFn = svcSrc.substringAfter("private fun enforceFilterRecovery(").substringBefore("private fun updateFilterRecoveryCovers(")
        assertTrue(
            "enforceFilterRecovery must exempt SosActivity.isShowing",
            filterRecoveryFn.contains("SosActivity.isShowing"),
        )

        val visibleBlocksFn = svcSrc.substringAfter("private fun enforceVisibleBlocks(").substringBefore("private fun ")
        assertTrue(
            "enforceVisibleBlocks must exempt SosActivity.isShowing",
            visibleBlocksFn.contains("SosActivity.isShowing"),
        )

        val launchLocBlockFn = locCtrlSrc.substringAfter("fun launchBlockScreenIfAllowed(").substringBefore("private fun notifyRestored()")
        assertTrue(
            "LocationOffController.launchBlockScreenIfAllowed must exempt SosActivity.isShowing",
            launchLocBlockFn.contains("SosActivity.isShowing"),
        )
    }
}
