package com.familyshield.agent.enforcement

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/** Plan 1.3: when the persisted lock must be re-raised over the foreground window. */
class LockEnforcementPolicyTest {
    private val own = "com.familyshield.agent"

    private class FakeFacts(
        private val system: Set<String> = emptySet(),
        private val roles: Set<String> = emptySet(),
    ) : PackageFacts {
        override fun isSystemApp(pkg: String): Boolean = pkg in system
        override fun dialerRoleHolders(): Set<String> = roles
    }

    /** The call surfaces the OS ships, plus two stand-ins for an OEM nobody listed. */
    private val oemSystem = setOf(
        "com.samsung.android.emergency",
        "com.android.emergency",
        "com.google.android.emergency",
        "com.android.dialer",
        "com.google.android.dialer",
        "com.samsung.android.dialer",
        "com.android.incallui",
        "com.samsung.android.incallui",
        "com.google.android.incallui",
        "com.android.systemui",
        "com.android.phone",
        "com.samsung.android.phone",
        "com.someoem.emergency",
        "com.another.dialer",
    )
    private val facts = FakeFacts(system = oemSystem)

    @Test
    fun `locking mode is locked only - legacy paused and paused_internet are retired (#1240 B2, #1454 item 5)`() {
        assertTrue(LockEnforcementPolicy.isLockingMode("locked"))
        assertFalse(LockEnforcementPolicy.isLockingMode("paused"))
        assertFalse(LockEnforcementPolicy.isLockingMode("paused_internet"))
        assertTrue(LockEnforcementPolicy.isLegacyOverlayMode("paused_internet"))
        assertTrue(LockEnforcementPolicy.isLegacyOverlayMode("paused"))
        assertFalse(LockEnforcementPolicy.isLegacyOverlayMode("locked"))
        assertEquals(LockState.MODE_NONE, LockEnforcementPolicy.normalizeStoredMode("paused_internet"))
        assertEquals(LockState.MODE_NONE, LockEnforcementPolicy.normalizeStoredMode("paused"))
        assertEquals("locked", LockEnforcementPolicy.normalizeStoredMode("locked"))
        assertFalse(LockEnforcementPolicy.isLockingMode("none"))
        assertFalse(LockEnforcementPolicy.isLockingMode("unlock"))
        assertFalse(LockEnforcementPolicy.isLockingMode(null))
    }

    @Test
    fun `re-raises over the launcher, recents, settings and other apps while locked but never for retired pause modes`() {
        for (pkg in listOf("com.sec.android.app.launcher", "com.android.settings", "com.whatsapp", "com.google.android.youtube")) {
            assertTrue(pkg, LockEnforcementPolicy.shouldReraise("locked", pkg, own, facts))
            assertFalse(pkg, LockEnforcementPolicy.shouldReraise("paused", pkg, own, facts))
            assertFalse(pkg, LockEnforcementPolicy.shouldReraise("paused_internet", pkg, own, facts))
        }
    }

    @Test
    fun `never over a call, the emergency dialer, the system UI or itself, and never when not locked`() {
        for (pkg in listOf("com.samsung.android.incallui", "com.android.incallui", "com.android.emergency", "com.android.systemui", "com.google.android.dialer", own)) {
            assertFalse(pkg, LockEnforcementPolicy.shouldReraise("locked", pkg, own, facts))
        }
        assertFalse(LockEnforcementPolicy.shouldReraise("none", "com.whatsapp", own, facts))
        assertFalse(LockEnforcementPolicy.shouldReraise("locked", null, own, facts))
        assertFalse(LockEnforcementPolicy.shouldReraise("locked", "", own, facts))
    }

    /**
     * Issue #80: the exemption list was written against AOSP names, so the one device we test — a
     * Samsung Flip4 whose emergency dialer is `com.samsung.android.emergency` — had the overlay raised
     * over its own dialer while this suite was green. A missed OEM name blocks an emergency call, so the
     * table is explicit and the rule also matches the segment for names we have not seen.
     */
    @Test
    fun `every OEM emergency and dialer package stays reachable under lock`() {
        val packages = linkedMapOf(
            "Samsung Flip4 emergency dialer (the #80 case)" to "com.samsung.android.emergency",
            "AOSP emergency" to "com.android.emergency",
            "Google emergency" to "com.google.android.emergency",
            "AOSP dialer" to "com.android.dialer",
            "Google dialer" to "com.google.android.dialer",
            "Samsung dialer" to "com.samsung.android.dialer",
            "AOSP in-call UI" to "com.android.incallui",
            "Samsung in-call UI" to "com.samsung.android.incallui",
            "Google in-call UI" to "com.google.android.incallui",
            "system UI" to "com.android.systemui",
            "telephony" to "com.android.phone",
            "Samsung telephony" to "com.samsung.android.phone",
            "an OEM nobody listed yet" to "com.someoem.emergency",
            "another OEM gesture dialer" to "com.another.dialer",
        )
        for ((label, pkg) in packages) {
            assertFalse("$label ($pkg) must stay reachable", LockEnforcementPolicy.shouldReraise("locked", pkg, own, facts))
            assertTrue("$label ($pkg) is exempt", LockEnforcementPolicy.isExemptPackage(pkg, facts))
        }
    }

    @Test
    fun `the segment rule does not exempt ordinary apps that merely mention those words`() {
        val mustLock = listOf(
            "com.whatsapp",
            "com.instagram.android",
            "com.example.emergencygame", // a game, not a dialer: segment equality, not substring
            "com.example.dialerapp",
            "com.example.phonebook",
        )
        for (pkg in mustLock) {
            assertTrue("$pkg must be locked", LockEnforcementPolicy.shouldReraise("locked", pkg, own, facts))
            assertFalse("$pkg is not exempt", LockEnforcementPolicy.isExemptPackage(pkg, facts))
        }
        assertFalse("own app", LockEnforcementPolicy.shouldReraise("locked", own, own, facts))
    }

    /**
     * Review of #83, F1 (blocking): the segment fallback matched a name the child chooses, so any app
     * called `com.anything.dialer` escaped the lock. Each of these must fail on `f338412` — where the
     * name alone was enough — and pass here, where a name only counts for a system app.
     */
    @Test
    fun `a name the child can choose is not a lock exemption`() {
        val namedButNotSystem = listOf(
            "com.evil.dialer", // a Play Store app can call itself this
            "com.android.phonebook.game", // startsWith("com.android.phone") before the boundary fix
            "com.anything.emergency",
            "com.example.incallui",
        )
        val noSystemFacts = FakeFacts(system = emptySet())
        for (pkg in namedButNotSystem) {
            assertTrue("$pkg must be locked", LockEnforcementPolicy.shouldReraise("locked", pkg, own, noSystemFacts))
            assertFalse("$pkg is not exempt", LockEnforcementPolicy.isExemptPackage(pkg, noSystemFacts))
        }
    }

    /** Review of #83, F1: the OS's dialer role outranks every name, including one no list contains. */
    @Test
    fun `the OS-assigned dialer role is exempt even when no list matches`() {
        val roleFacts = FakeFacts(system = emptySet(), roles = setOf("com.example.oemphone"))
        assertFalse(
            "a role holder must stay reachable",
            LockEnforcementPolicy.shouldReraise("locked", "com.example.oemphone", own, roleFacts),
        )
        assertTrue(LockEnforcementPolicy.isExemptPackage("com.example.oemphone", roleFacts))
        // The same package without the role and without the system flag is an ordinary app.
        assertTrue(
            LockEnforcementPolicy.shouldReraise("locked", "com.example.oemphone", own, FakeFacts()),
        )
    }

    /**
     * osra-security#95: own-package non-enforcement activities (such as Child Home `PairingActivity`)
     * must trigger lock re-raise, while enforcement/security screens stay exempt even when
     * `applicationId` (`com.osratech.child.full`) differs from namespace (`com.familyshield.agent`).
     *
     * Mutant that breaks this test: reverting `LockEnforcementPolicy.shouldReraise` to blanket
     * `if (foregroundPackage == ownPackage) return false` or `active != ownPackage`.
     */
    @Test
    fun `own-package Child Home triggers lock reraise while enforcement screens stay exempt`() {
        val prodOwn = "com.osratech.child.full"
        val pairingClass = "com.familyshield.agent.setup.PairingActivity"
        val pairingSnap = WindowSnapshot(
            activePackage = prodOwn,
            windows = listOf(VisibleWindow(prodOwn, inPictureInPicture = false)),
        )
        assertTrue(
            "PairingActivity (single-package) must trigger lock reraise",
            LockEnforcementPolicy.shouldReraise("locked", prodOwn, prodOwn, facts, ownWindowClass = pairingClass),
        )
        assertTrue(
            "PairingActivity (WindowSnapshot) must trigger lock reraise",
            LockEnforcementPolicy.shouldReraise("locked", pairingSnap, prodOwn, facts, ownWindowClass = pairingClass),
        )
        assertFalse(
            "PairingActivity when unlocked must not trigger reraise",
            LockEnforcementPolicy.shouldReraise("none", pairingSnap, prodOwn, facts, ownWindowClass = pairingClass),
        )
        for (exemptClass in LockEnforcementPolicy.LOCK_EXEMPT_OWN_CLASSES) {
            assertFalse(
                "$exemptClass (single-package) must stay exempt",
                LockEnforcementPolicy.shouldReraise("locked", prodOwn, prodOwn, facts, ownWindowClass = exemptClass),
            )
            assertFalse(
                "$exemptClass (WindowSnapshot) must stay exempt",
                LockEnforcementPolicy.shouldReraise("locked", pairingSnap, prodOwn, facts, ownWindowClass = exemptClass),
            )
        }
    }

    /**
     * osra-security#95: `OverlayRetryBudget.reset()` re-arms after exhaustion so keyguard dismissal
     * gets a fresh retry budget.
     *
     * Mutant that breaks this test: removing `reset()` or failing to clear `attempts` / `signature`.
     */
    @Test
    fun `OverlayRetryBudget reset re-arms after exhaustion`() {
        val budget = OverlayRetryBudget(maxAttempts = 2)
        assertEquals(RetryDecision.ATTEMPT, budget.attempt("sig-a"))
        assertEquals(RetryDecision.ATTEMPT, budget.attempt("sig-a"))
        assertEquals(RetryDecision.EXHAUSTED_ONCE, budget.attempt("sig-a"))
        budget.reset()
        assertEquals(RetryDecision.ATTEMPT, budget.attempt("sig-a"))
    }

    /**
     * Codex review on #1302: an active protected own screen (PIN gate, Ring, SOS, ResetCode) must
     * stay uncovered even when a non-exempt secondary app is visible beside it in split screen or
     * PiP, while an active LockActivity in PiP or split screen still re-raises.
     *
     * Mutant that breaks this test: letting `active == ownPackage` with `ownWindowClass in
     * PROTECTED_OWN_CLASSES` fall through to the secondary-window scan, or short-circuiting
     * `LockActivity` PiP/split-screen detection.
     */
    @Test
    fun `active protected own screens stay uncovered with secondary visible app while LockActivity PiP still reraises`() {
        val prodOwn = "com.osratech.child.full"
        val splitWithBlocked = WindowSnapshot(
            activePackage = prodOwn,
            windows = listOf(
                VisibleWindow(prodOwn, inPictureInPicture = false),
                VisibleWindow("com.whatsapp", inPictureInPicture = false),
            ),
        )
        for (protectedClass in LockEnforcementPolicy.PROTECTED_OWN_CLASSES) {
            assertFalse(
                "$protectedClass must not be covered even when a secondary app is visible",
                LockEnforcementPolicy.shouldReraise("locked", splitWithBlocked, prodOwn, facts, ownWindowClass = protectedClass),
            )
        }
        val lockInPip = WindowSnapshot(
            activePackage = prodOwn,
            windows = listOf(VisibleWindow(prodOwn, inPictureInPicture = true)),
        )
        assertTrue(
            "LockActivity in PiP must still trigger reraise",
            LockEnforcementPolicy.shouldReraise(
                "locked",
                lockInPip,
                prodOwn,
                facts,
                ownWindowClass = LockEnforcementPolicy.LOCK_ACTIVITY_CLASS,
            ),
        )
        assertTrue(
            "LockActivity beside a non-exempt split app must still trigger reraise",
            LockEnforcementPolicy.shouldReraise(
                "locked",
                splitWithBlocked,
                prodOwn,
                facts,
                ownWindowClass = LockEnforcementPolicy.LOCK_ACTIVITY_CLASS,
            ),
        )
        val allowedWithOwnSplit = WindowSnapshot(
            activePackage = "com.duolingo",
            windows = listOf(
                VisibleWindow("com.duolingo", inPictureInPicture = false),
                VisibleWindow(prodOwn, inPictureInPicture = false),
            ),
        )
        assertTrue(
            "non-exempt own window in inactive split pane beside always-allowed app must trigger reraise",
            LockEnforcementPolicy.shouldReraise(
                "locked",
                allowedWithOwnSplit,
                prodOwn,
                facts,
                alwaysAllowedPackages = setOf("com.duolingo"),
                ownWindowClass = "com.familyshield.agent.setup.PairingActivity",
            ),
        )
        assertTrue(
            "UNKNOWN_OWN_WINDOW_CLASS sentinel must trigger reraise",
            LockEnforcementPolicy.shouldReraise(
                "locked",
                allowedWithOwnSplit,
                prodOwn,
                facts,
                alwaysAllowedPackages = setOf("com.duolingo"),
                ownWindowClass = LockEnforcementPolicy.UNKNOWN_OWN_WINDOW_CLASS,
            ),
        )
        assertFalse(
            "exempt LockActivity beside always-allowed app stays uncovered",
            LockEnforcementPolicy.shouldReraise(
                "locked",
                allowedWithOwnSplit,
                prodOwn,
                facts,
                alwaysAllowedPackages = setOf("com.duolingo"),
                ownWindowClass = LockEnforcementPolicy.LOCK_ACTIVITY_CLASS,
            ),
        )
        // Codex review on #1302 (ordinary enforceLockState entry point): authoritative showing flag
        // overrides null or stale cached ownWindowClass even with a secondary visible window.
        val stalePairingClass = "com.familyshield.agent.setup.PairingActivity"
        assertFalse(
            "active PIN gate with null ownWindowClass and secondary app stays uncovered (WindowSnapshot)",
            LockEnforcementPolicy.shouldReraise(
                "locked",
                splitWithBlocked,
                prodOwn,
                facts,
                ownWindowClass = null,
                protectedOwnScreenShowing = true,
            ),
        )
        assertTrue(
            "paired control: null ownWindowClass with secondary app and gate absent still reraises (WindowSnapshot)",
            LockEnforcementPolicy.shouldReraise(
                "locked",
                splitWithBlocked,
                prodOwn,
                facts,
                ownWindowClass = null,
                protectedOwnScreenShowing = false,
            ),
        )
        assertFalse(
            "active PIN gate with stale cached PairingActivity stays uncovered (WindowSnapshot)",
            LockEnforcementPolicy.shouldReraise(
                "locked",
                splitWithBlocked,
                prodOwn,
                facts,
                ownWindowClass = stalePairingClass,
                protectedOwnScreenShowing = true,
            ),
        )
        assertTrue(
            "paired control: stale cached PairingActivity with gate absent reraises (WindowSnapshot)",
            LockEnforcementPolicy.shouldReraise(
                "locked",
                splitWithBlocked,
                prodOwn,
                facts,
                ownWindowClass = stalePairingClass,
                protectedOwnScreenShowing = false,
            ),
        )
        assertFalse(
            "active PIN gate with stale cached PairingActivity stays uncovered (single-package fallback)",
            LockEnforcementPolicy.shouldReraise(
                "locked",
                prodOwn,
                prodOwn,
                facts,
                ownWindowClass = stalePairingClass,
                protectedOwnScreenShowing = true,
            ),
        )
        assertTrue(
            "paired control: stale cached PairingActivity with gate absent reraises (single-package fallback)",
            LockEnforcementPolicy.shouldReraise(
                "locked",
                prodOwn,
                prodOwn,
                facts,
                ownWindowClass = stalePairingClass,
                protectedOwnScreenShowing = false,
            ),
        )
    }

    /**
     * Codex review on #1302: `shouldRaiseOnUserPresent` routes `ACTION_USER_PRESENT` through the
     * same emergency, always-allowed, and protected-screen exemptions while restoring Lock after
     * keyguard teardown.
     *
     * Mutant that breaks this test: bypassing emergency/protected exemptions on `ACTION_USER_PRESENT`
     * or refusing to raise when `activePackage` is transient `com.android.systemui` / null.
     */
    @Test
    fun `shouldRaiseOnUserPresent preserves exemptions and raises over transient keyguard teardown or Child Home`() {
        val prodOwn = "com.osratech.child.full"
        val emptySnap = WindowSnapshot(activePackage = null, windows = emptyList())
        val systemUiSnap = WindowSnapshot(
            activePackage = "com.android.systemui",
            windows = listOf(VisibleWindow("com.android.systemui", inPictureInPicture = false)),
        )
        val dialerSnap = WindowSnapshot(
            activePackage = "com.samsung.android.emergency",
            windows = listOf(VisibleWindow("com.samsung.android.emergency", inPictureInPicture = false)),
        )
        val ownSnap = WindowSnapshot(
            activePackage = prodOwn,
            windows = listOf(VisibleWindow(prodOwn, inPictureInPicture = false)),
        )
        val allowedSnap = WindowSnapshot(
            activePackage = "com.duolingo",
            windows = listOf(VisibleWindow("com.duolingo", inPictureInPicture = false)),
        )

        assertTrue("transient systemui with no lock screen showing raises", LockEnforcementPolicy.shouldRaiseOnUserPresent("locked", systemUiSnap, prodOwn, facts))
        assertTrue("empty snapshot with no lock screen showing raises", LockEnforcementPolicy.shouldRaiseOnUserPresent("locked", emptySnap, prodOwn, facts))
        assertTrue("Child Home PairingActivity raises", LockEnforcementPolicy.shouldRaiseOnUserPresent("locked", ownSnap, prodOwn, facts, ownWindowClass = "com.familyshield.agent.setup.PairingActivity"))
        assertTrue(
            "own package with null class, no gate active, and no lock screen showing raises",
            LockEnforcementPolicy.shouldRaiseOnUserPresent(
                "locked",
                ownSnap,
                prodOwn,
                facts,
                ownWindowClass = null,
                lockScreenShowing = false,
                protectedOwnScreenShowing = false,
            ),
        )
        assertFalse(
            "cold-start active PIN gate with unavailable class stays uncovered (#1302 Codex review)",
            LockEnforcementPolicy.shouldRaiseOnUserPresent(
                "locked",
                ownSnap,
                prodOwn,
                facts,
                ownWindowClass = null,
                lockScreenShowing = false,
                protectedOwnScreenShowing = true,
            ),
        )

        assertFalse("emergency dialer stays uncovered", LockEnforcementPolicy.shouldRaiseOnUserPresent("locked", dialerSnap, prodOwn, facts))
        assertFalse("active PIN gate stays uncovered", LockEnforcementPolicy.shouldRaiseOnUserPresent("locked", ownSnap, prodOwn, facts, ownWindowClass = "com.familyshield.agent.security.TamperGuardActivity"))
        assertFalse("solo always-allowed app stays uncovered", LockEnforcementPolicy.shouldRaiseOnUserPresent("locked", allowedSnap, prodOwn, facts, alwaysAllowedPackages = setOf("com.duolingo")))
        assertFalse("already-showing LockActivity does not relaunch", LockEnforcementPolicy.shouldRaiseOnUserPresent("locked", systemUiSnap, prodOwn, facts, lockScreenShowing = true))
        assertFalse("ringing call stays uncovered", LockEnforcementPolicy.shouldRaiseOnUserPresent("locked", systemUiSnap, prodOwn, facts, callRinging = true))
        assertFalse("ongoing answered call stays uncovered", LockEnforcementPolicy.shouldRaiseOnUserPresent("locked", systemUiSnap, prodOwn, facts, inCall = true))
        val systemUiWithInCall = WindowSnapshot(
            activePackage = "com.android.systemui",
            windows = listOf(
                VisibleWindow("com.android.systemui", inPictureInPicture = false),
                VisibleWindow("com.samsung.android.incallui", inPictureInPicture = false),
            ),
        )
        assertFalse("visible incallui window beside systemui stays uncovered", LockEnforcementPolicy.shouldRaiseOnUserPresent("locked", systemUiWithInCall, prodOwn, facts))
        assertFalse("ringing alarm stays uncovered", LockEnforcementPolicy.shouldRaiseOnUserPresent("locked", systemUiSnap, prodOwn, facts, alarmRinging = true))
    }

    /**
     * osra-security#95: wiring check on `AccessibilityMonitorService` — own-package branch runs
     * `enforceLockState` before returning, `enforceLockState` defers while keyguard is locked, and
     * `screenStateReceiver`'s `ACTION_USER_PRESENT` branch calls `onUserPresentLockCheck()` which
     * resets `lockRetryBudget` and delegates to `LockEnforcementPolicy.shouldRaiseOnUserPresent`.
     *
     * Mutant that breaks this test: deleting any of the hooks, or removing `onUserPresentLockCheck()`
     * from `screenStateReceiver`'s `Intent.ACTION_USER_PRESENT` branch.
     */
    @Test
    fun `AccessibilityMonitorService wires own-package lock enforcement, keyguard check, and ACTION_USER_PRESENT`() {
        val serviceFile = java.io.File("src/main/java/com/familyshield/agent/services/AccessibilityMonitorService.kt")
            .takeIf { it.isFile }
            ?: java.io.File("app/src/main/java/com/familyshield/agent/services/AccessibilityMonitorService.kt")
        val src = serviceFile.readText()
        val ownBranch = src.substringAfter("if (eventPkg == packageName) {").substringBefore("val snapshot = windowSnapshot()")
        assertTrue(
            "own-package branch must call enforceLockState before return",
            ownBranch.contains("enforceLockState(windowSnapshot(), packageName)"),
        )
        val enforceLockFn = src.substringAfter("private fun enforceLockState(").substringBefore("private fun collectTexts(")
        assertTrue(
            "enforceLockState must skip while keyguard is locked",
            enforceLockFn.contains("isKeyguardLocked == true"),
        )
        assertTrue(
            "screenFilter must register ACTION_USER_PRESENT",
            src.contains("addAction(Intent.ACTION_USER_PRESENT)"),
        )
        val receiverBody = src.substringAfter("private val screenStateReceiver =").substringBefore("private val filterRecoveryCovers")
        val userPresentCase = receiverBody.substringAfter("Intent.ACTION_USER_PRESENT ->")
        assertTrue(
            "screenStateReceiver ACTION_USER_PRESENT branch must call onUserPresentLockCheck()",
            userPresentCase.contains("onUserPresentLockCheck()"),
        )
        val userPresentFn = src.substringAfter("private fun onUserPresentLockCheck()").substringBefore("private fun enforceLockState(")
        assertTrue(
            "onUserPresentLockCheck must reset lockRetryBudget",
            userPresentFn.contains("lockRetryBudget.reset()"),
        )
        assertTrue(
            "onUserPresentLockCheck must delegate to LockEnforcementPolicy.shouldRaiseOnUserPresent",
            userPresentFn.contains("LockEnforcementPolicy.shouldRaiseOnUserPresent("),
        )
        assertTrue(
            "onUserPresentLockCheck must pass TelecomManager inCall and GuardGateState.showing",
            userPresentFn.contains("isInCall == true") &&
                userPresentFn.contains("inCall = inCall") &&
                userPresentFn.contains("protectedOwnScreenShowing = GuardGateState.showing"),
        )
        assertTrue(
            "enforceLockState must use resolveOwnLockWindowClass() and GuardGateState.showing",
            enforceLockFn.contains("val ownWindowClass = resolveOwnLockWindowClass()") &&
                enforceLockFn.contains("val protectedOwnScreenShowing = GuardGateState.showing"),
        )
    }

    @Test
    fun `late accessibility binding catches up the post-PIN lock check after setup`() {
        val serviceFile = java.io.File("src/main/java/com/familyshield/agent/services/AccessibilityMonitorService.kt")
            .takeIf { it.isFile }
            ?: java.io.File("app/src/main/java/com/familyshield/agent/services/AccessibilityMonitorService.kt")
        val src = serviceFile.readText()
            .replace(Regex("/\\*.*?\\*/"), "")
            .replace(Regex("(?m)//.*$"), "")
        val connected = src.substringAfter("override fun onServiceConnected()")
            .substringBefore("override fun onUnbind(")
        val runningAt = connected.indexOf("isRunning = true")
        val callsAt = connected.indexOf("calls.onConnected()")
        val rulesAt = connected.indexOf("rules.addRulesChangedListener")
        val catchUpAt = connected.indexOf("onUserPresentLockCheck()")

        assertTrue("service must be marked running before the catch-up", runningAt >= 0 && runningAt < catchUpAt)
        assertTrue("call/media setup must precede the catch-up", callsAt >= 0 && callsAt < catchUpAt)
        assertTrue("rule listener setup must precede the catch-up", rulesAt >= 0 && rulesAt < catchUpAt)

        val userPresentFn = src.substringAfter("private fun onUserPresentLockCheck()")
            .substringBefore("private fun enforceLockState(")
        assertTrue("the catch-up must retain the keyguard guard", userPresentFn.contains("isKeyguardLocked"))
    }

    /**
     * osra-security#95/#97 L4: LockEmergencyDialPolicy chooses the OS emergency dialer when a
     * handler resolves and falls back to Intent.ACTION_DIAL otherwise, using only the public-SDK
     * action string matching `AndroidPackageFacts.EmergencyDialerIntent`.
     *
     * Mutant that breaks this test: returning the same route for both booleans, or changing
     * `EMERGENCY_DIALER_ACTION` away from `"com.android.phone.EmergencyDialer.DIAL"`.
     */
    @Test
    fun `LockEmergencyDialPolicy selects emergency dialer when resolvable and ACTION_DIAL fallback otherwise`() {
        assertEquals(
            "com.android.phone.EmergencyDialer.DIAL",
            com.familyshield.agent.commands.LockEmergencyDialPolicy.EMERGENCY_DIALER_ACTION,
        )
        assertEquals(
            com.familyshield.agent.commands.LockEmergencyDialPolicy.EmergencyRoute.SYSTEM_EMERGENCY_DIALER,
            com.familyshield.agent.commands.LockEmergencyDialPolicy.selectEmergencyRoute(hasEmergencyDialerHandler = true),
        )
        assertEquals(
            com.familyshield.agent.commands.LockEmergencyDialPolicy.EmergencyRoute.DIALER_FALLBACK,
            com.familyshield.agent.commands.LockEmergencyDialPolicy.selectEmergencyRoute(hasEmergencyDialerHandler = false),
        )
    }

    /**
     * osra-security#95/#97 L4: LockActivity renders Emergency call and Call a parent unconditionally
     * (outside `if (alwaysAllowedApps.isNotEmpty())`), launches public-SDK EmergencyDialer.DIAL with
     * ACTION_DIAL fallback (never ACTION_CALL or @SystemApi), and ships EN + AR labels.
     *
     * Mutant that breaks this test: moving the emergency button inside `if (alwaysAllowedApps.isNotEmpty())`,
     * dropping the `openDialer()` fallback, using `ACTION_CALL`, or omitting EN/AR `lock_emergency_call`.
     */
    @Test
    fun `LockActivity wires unconditional emergency-call and call-parent actions with public SDK intents and EN+AR copy`() {
        val mainRoot = java.io.File("src/main").takeIf { it.isDirectory }
            ?: java.io.File("app/src/main")
        val lockSrc = java.io.File(mainRoot, "java/com/familyshield/agent/commands/LockActivity.kt").readText()
        val enStrings = java.io.File(mainRoot, "res/values/strings.xml").readText()
        val arStrings = java.io.File(mainRoot, "res/values-ar/strings.xml").readText()

        assertTrue(
            "LockActivity must wire onEmergencyCall and onCallParent into OverlayScreen",
            lockSrc.contains("onEmergencyCall = ::openEmergencyDialer") &&
                lockSrc.contains("onCallParent = ::openCallParent"),
        )
        val openEmergencyFn = lockSrc.substringAfter("private fun openEmergencyDialer()")
            .substringBefore("private fun openCallParent()")
        assertTrue(
            "openEmergencyDialer must use LockEmergencyDialPolicy.EMERGENCY_DIALER_ACTION and fall back to openDialer()",
            openEmergencyFn.contains("LockEmergencyDialPolicy.EMERGENCY_DIALER_ACTION") &&
                openEmergencyFn.contains("LockEmergencyDialPolicy.selectEmergencyRoute(hasHandler)") &&
                openEmergencyFn.contains("openDialer()"),
        )
        val openDialerFn = lockSrc.substringAfter("private fun openDialer()")
            .substringBefore("companion object")
        assertTrue(
            "openDialer must launch Intent.ACTION_DIAL with FLAG_ACTIVITY_NEW_TASK",
            openDialerFn.contains("Intent(Intent.ACTION_DIAL)") &&
                openDialerFn.contains("Intent.FLAG_ACTIVITY_NEW_TASK"),
        )
        assertFalse(
            "LockActivity must never use Intent.ACTION_CALL (must not place calls automatically)",
            lockSrc.contains("Intent.ACTION_CALL") || lockSrc.contains("android.intent.action.CALL"),
        )
        assertFalse(
            "LockActivity must stay on public SDK (no @SystemApi createLaunchEmergencyDialerIntent)",
            lockSrc.contains("createLaunchEmergencyDialerIntent"),
        )
        val overlayBody = lockSrc.substringAfter("private fun OverlayScreen(")
        val afterAlwaysAllowed = overlayBody.substringAfter("alwaysAllowedApps.chunked(3)")
            .substringAfter("        }")
        assertTrue(
            "Emergency call and Call a parent buttons must render outside if (alwaysAllowedApps.isNotEmpty())",
            afterAlwaysAllowed.contains("onClick = onEmergencyCall") &&
                afterAlwaysAllowed.contains("R.string.lock_emergency_call") &&
                afterAlwaysAllowed.contains("onClick = onCallParent") &&
                afterAlwaysAllowed.contains("R.string.c02_call_parent") &&
                afterAlwaysAllowed.contains("R.string.lock_emergency_note"),
        )
        assertTrue(
            "LockActivity must load real launcher icons via PackageManager.getApplicationIcon and render them in AllowedAppIconTile (#1305 item 1)",
            lockSrc.contains("packageManager.getApplicationIcon(packageId)") &&
                lockSrc.contains(".toBitmap(APP_ICON_PX, APP_ICON_PX") &&
                lockSrc.contains(".asImageBitmap()") &&
                lockSrc.contains("AllowedAppIconTile(") &&
                lockSrc.contains("bitmap = app.icon"),
        )
        val openAllowedFn = lockSrc.substringAfter("private fun openAllowedApp(")
            .substringBefore("private fun openEmergencyDialer()")
        assertTrue(
            "openAllowedApp must verify packageId is in allowedAppsState before launching only that package",
            openAllowedFn.contains("allowedAppsState.value.none { it.packageId == packageId }") &&
                openAllowedFn.contains("packageManager.getLaunchIntentForPackage(packageId)"),
        )
        for (key in listOf("lock_emergency_call", "c02_call_parent", "c02_emergency_note", "lock_emergency_note")) {
            assertTrue("EN strings missing $key", enStrings.contains("name=\"$key\""))
            assertTrue("AR strings missing $key", arStrings.contains("name=\"$key\""))
        }
    }

    @Test
    fun `a lock given before the newest unlock is older, one given at the same time or later is not`() {
        assertTrue(LockEnforcementPolicy.isOlderThanUnlock(lockIssuedMs = 999L, newestUnlockMs = 1_000L))
        assertFalse(LockEnforcementPolicy.isOlderThanUnlock(lockIssuedMs = 1_000L, newestUnlockMs = 1_000L))
        assertFalse(LockEnforcementPolicy.isOlderThanUnlock(lockIssuedMs = 1_001L, newestUnlockMs = 1_000L))
        assertFalse(LockEnforcementPolicy.isOlderThanUnlock(lockIssuedMs = null, newestUnlockMs = 1_000L))
        assertFalse(LockEnforcementPolicy.isOlderThanUnlock(lockIssuedMs = 1L, newestUnlockMs = 0L))
    }
}
