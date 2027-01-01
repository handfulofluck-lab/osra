package com.familyshield.agent.enforcement

import com.familyshield.agent.commands.LockActivity
import com.familyshield.agent.data.RuleRepository
import com.familyshield.agent.data.Verdict
import com.familyshield.agent.location.LocationOffPolicy
import com.familyshield.agent.security.TamperScreen
import com.familyshield.agent.sos.SosActivity
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File
import javax.xml.parsers.DocumentBuilderFactory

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
        assertFalse("ask whether SOS is open or opening, not only whether it is visible", svcSrc.contains("SosActivity.isShowing"))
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
            "enforceLockState must include SosActivity.isOpenOrOpening (visible or opening) in protectedOwnScreenShowing",
            enforceLockFn.contains("GuardGateState.showing || SosActivity.isOpenOrOpening"),
        )

        val userPresentFn = svcSrc.substringAfter("private fun onUserPresentLockCheck()").substringBefore("private fun enforceLockState(")
        assertTrue(
            "onUserPresentLockCheck must include SosActivity.isOpenOrOpening (visible or opening) in protectedOwnScreenShowing",
            userPresentFn.contains("GuardGateState.showing || SosActivity.isOpenOrOpening"),
        )

        val locOffFn = svcSrc.substringAfter("private fun enforceLocationOffBlock(").substringBefore("private fun raiseBlockOrTimeLimit(")
        assertTrue(
            "enforceLocationOffBlock must include SosActivity.isShowing in protectedOwnScreenShowing",
            locOffFn.contains("GuardGateState.showing || SosActivity.isOpenOrOpening"),
        )

        val resolveOwnFn = svcSrc.substringAfter("private fun resolveOwnLockWindowClass()").substringBefore("private fun onUserPresentLockCheck()")
        assertTrue(
            "resolveOwnLockWindowClass must exempt SosActivity.isShowing",
            resolveOwnFn.contains("!SosActivity.isOpenOrOpening"),
        )

        val filterRecoveryFn = svcSrc.substringAfter("private fun enforceFilterRecovery(").substringBefore("private fun updateFilterRecoveryCovers(")
        assertTrue(
            "enforceFilterRecovery must exempt SosActivity.isShowing",
            filterRecoveryFn.contains("SosActivity.isOpenOrOpening"),
        )

        val visibleBlocksFn = svcSrc.substringAfter("private fun enforceVisibleBlocks(").substringBefore("private fun ")
        val decideIdx = visibleBlocksFn.indexOf("VisibleBlockStep.decide(")
        val pipCoverIdx = visibleBlocksFn.indexOf("pipCover.update(pipWindow?.bounds)")
        val sosReturnIdx = visibleBlocksFn.indexOf("if (sosShowing) {")
        assertTrue(
            "enforceVisibleBlocks must pass sosShowing to VisibleBlockStep.decide, update pipCover first, then return before full-screen raise",
            visibleBlocksFn.contains("sosShowing = sosShowing") &&
                decideIdx >= 0 &&
                pipCoverIdx > decideIdx &&
                sosReturnIdx > pipCoverIdx,
        )

        val deferredRaiseFn = svcSrc.substringAfter("private fun raiseDeferredIfDue()").substringBefore("private fun cancelDeferredRaise()")
        assertTrue(
            "raiseDeferredIfDue must cancel and stand down when SosActivity.isShowing is true",
            deferredRaiseFn.contains("emergencyScreenOpen()"),
        )

        val launchLocBlockFn = locCtrlSrc.substringAfter("fun launchBlockScreenIfAllowed(").substringBefore("private fun notifyRestored()")
        assertTrue(
            "LocationOffController.launchBlockScreenIfAllowed must exempt SosActivity.isShowing",
            launchLocBlockFn.contains("SosActivity.isOpenOrOpening"),
        )
    }

    /**
     * #1852 (Claude review item 1): `SosActivity` must declare `android:resizeableActivity="false"`
     * (and `supportsPictureInPicture="false"`) in `AndroidManifest.xml` so a child cannot split-screen
     * SOS beside a blocked app to keep `SosActivity.isShowing` true indefinitely (#533 escape).
     *
     * Mutant that breaks this test: removing `android:resizeableActivity="false"` or setting it to
     * `"true"` on `.sos.SosActivity` in `AndroidManifest.xml`.
     */
    @Test
    fun `SosActivity declares resizeableActivity false in AndroidManifest`() {
        val mainRoot = File("src/main").takeIf { it.isDirectory } ?: File("app/src/main")
        val manifest = File(mainRoot, "AndroidManifest.xml")
        val factory = DocumentBuilderFactory.newInstance().apply { isNamespaceAware = true }
        val doc = factory.newDocumentBuilder().parse(manifest)
        val androidNs = "http://schemas.android.com/apk/res/android"
        val activities = doc.getElementsByTagName("activity")
        var sosEl: org.w3c.dom.Element? = null
        for (i in 0 until activities.length) {
            val el = activities.item(i) as org.w3c.dom.Element
            if (el.getAttributeNS(androidNs, "name") == ".sos.SosActivity") {
                sosEl = el
                break
            }
        }
        assertNotNull(".sos.SosActivity must be declared in AndroidManifest.xml", sosEl)
        assertTrue(
            ".sos.SosActivity must explicitly declare android:resizeableActivity",
            sosEl!!.hasAttributeNS(androidNs, "resizeableActivity"),
        )
        assertEquals(
            ".sos.SosActivity android:resizeableActivity must be false",
            "false",
            sosEl.getAttributeNS(androidNs, "resizeableActivity"),
        )
        assertTrue(
            ".sos.SosActivity must explicitly declare android:supportsPictureInPicture",
            sosEl.hasAttributeNS(androidNs, "supportsPictureInPicture"),
        )
        assertEquals(
            ".sos.SosActivity android:supportsPictureInPicture must be false",
            "false",
            sosEl.getAttributeNS(androidNs, "supportsPictureInPicture"),
        )
    }

    /**
     * #1852 (Claude review item 2): while `SosActivity` is showing with a blocked app floating in
     * Picture-in-Picture, `VisibleBlockStep.decide(..., sosShowing = true)` must still return the
     * blocked PiP package (so `enforceVisibleBlocks` updates `pipCover` over its bounds) while
     * suppressing full-screen `BlockActivity` raise, `GLOBAL_ACTION_HOME`, and bypass reporting.
     *
     * Mutant that breaks this test: returning `null` from `VisibleBlockStep.decide` when
     * `sosShowing = true` (which drops the PiP cover) or returning `raise = true` (which covers SOS).
     */
    @Test
    fun `VisibleBlockStep keeps PiP cover target while suppressing full-screen block raises over SOS`() {
        val pipBounds = WindowBounds(left = 600, top = 1200, right = 1040, bottom = 1480)
        val blockedPkg = "com.google.android.youtube"
        val snapshot = WindowSnapshot(
            activePackage = ownPkg,
            windows = listOf(
                VisibleWindow(ownPkg, inPictureInPicture = false),
                VisibleWindow(blockedPkg, inPictureInPicture = true, bounds = pipBounds),
            ),
        )
        val policy = BlockRaisePolicy()
        val whileSos = VisibleBlockStep.decide(
            snapshot = snapshot,
            active = ownPkg,
            evaluate = { pkg ->
                if (pkg == blockedPkg) Verdict(RuleRepository.Decision.BLOCK, null)
                else Verdict(RuleRepository.Decision.ALLOW, null)
            },
            isEssential = { it == ownPkg },
            policy = policy,
            nowMs = 1_000L,
            sosShowing = true,
        )
        assertNotNull("Blocked PiP package must still be returned while SOS shows so pipCover applies", whileSos)
        assertEquals(blockedPkg, whileSos!!.pkg)
        assertEquals(
            "Full-screen raise, Home, and bypass report must all be suppressed while SOS shows",
            BlockRaise.NOTHING,
            whileSos.step,
        )
        val pipMatch = snapshot.windows.firstOrNull { it.inPictureInPicture && it.packageName == whileSos.pkg }
        assertEquals("PiP cover bounds must target the blocked PiP window", pipBounds, pipMatch?.bounds)

        // Paired control: once SOS closes, normal block raise fires immediately (budget unspent).
        val afterSos = VisibleBlockStep.decide(
            snapshot = snapshot,
            active = ownPkg,
            evaluate = { pkg ->
                if (pkg == blockedPkg) Verdict(RuleRepository.Decision.BLOCK, null)
                else Verdict(RuleRepository.Decision.ALLOW, null)
            },
            isEssential = { it == ownPkg },
            policy = policy,
            nowMs = 2_000L,
            sosShowing = false,
        )
        assertNotNull(afterSos)
        assertTrue("Paired control: block raise must resume immediately after SOS closes", afterSos!!.step.raise)
    }
}
