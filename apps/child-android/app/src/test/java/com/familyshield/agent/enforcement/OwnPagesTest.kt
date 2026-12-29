package com.familyshield.agent.enforcement

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File

/** An app that the parent allows stays in front of Lock once the child has opened it. */
class OwnPagesTest {
    private val own = "com.osratech.child"
    private val allowed = "com.example.chat"
    private val game = "com.example.game"
    private val lock = LockEnforcementPolicy.LOCK_ACTIVITY_CLASS
    private val home = "com.familyshield.agent.setup.PairingActivity"

    private val facts = object : PackageFacts {
        override fun homePackages(): Set<String> = setOf("com.example.launcher")
        override fun dialerRoleHolders(): Set<String> = emptySet()
        override fun isSystemApp(packageName: String): Boolean = false
    }

    private fun raises(ownClass: String?, vararg packages: String) = LockEnforcementPolicy.shouldReraise(
        mode = "locked",
        snapshot = WindowSnapshot(packages.first(), packages.map { VisibleWindow(it, inPictureInPicture = false) }),
        ownPackage = own,
        facts = facts,
        alwaysAllowedPackages = setOf(allowed),
        ownWindowClass = ownClass,
    )

    /** Mutant: a part's name takes the place of the page's. */
    @Test
    fun `a part of Lock's page doesn't take the page's name`() {
        assertTrue(raises("android.view.View", own))
        for (part in listOf("android.view.View", "android.widget.FrameLayout", "android.app.AlertDialog", "", null)) {
            assertEquals(lock, OwnPages.nameToKeep(lock, part, lockShowing = true))
            val kept = OwnPages.nameToKeep(lock, part, lockShowing = false)
            assertEquals("also after the page has left", lock, kept)
            assertFalse(raises(kept, own))
        }
    }

    @Test
    fun `while Lock is shown a part stands for Lock's page, whatever was known before`() {
        assertEquals(lock, OwnPages.nameToKeep(null, "android.view.View", lockShowing = true))
        assertEquals(lock, OwnPages.nameToKeep(home, "android.view.View", lockShowing = true))
        assertNull(OwnPages.nameToKeep(null, "android.view.View", lockShowing = false))
    }

    /** Mutant: keep Lock's name when another page of ours comes. */
    @Test
    fun `another page of ours is named at once and Lock comes back over it`() {
        for (showing in listOf(true, false)) {
            val name = OwnPages.nameToKeep(lock, home, lockShowing = showing)
            assertEquals(home, name)
            assertTrue(raises(name, own))
        }
        assertEquals(home, OwnPages.nameToKeep(home, "android.app.Dialog", lockShowing = false))
    }

    /** Mutant: any change that holds back the events of other apps. */
    @Test
    fun `an app that isn't allowed is judged at once, also beside an allowed one`() {
        assertTrue(raises(lock, game))
        assertTrue(raises(lock, allowed, game))
        assertTrue(raises(lock, own, game))
        assertFalse(raises(lock, allowed))
    }

    /** Mutant: a look for each late event, which would be a chain of them. */
    @Test
    fun `one look for each time that Lock's page was left`() {
        val left = OwnPages.LeftLock()
        assertFalse(left.lookIsDue(lock, lockShowing = true))
        assertTrue(left.lookIsDue(lock, lockShowing = false))
        repeat(5) { assertFalse(left.lookIsDue(lock, lockShowing = false)) }
        assertFalse(left.lookIsDue(lock, lockShowing = true))
        assertTrue("left again", left.lookIsDue(lock, lockShowing = false))
        assertFalse("another page of ours is judged by its own name", OwnPages.LeftLock().lookIsDue(home, lockShowing = false))
    }

    /** Mutant: raise without asking which app is in front, or never. */
    @Test
    fun `the look brings Lock back only over a page of ours`() {
        fun back(active: String?, ownClass: String? = lock, showing: Boolean = false) = OwnPages.LeftLock.lockComesBack(active, own, ownClass, showing)
        assertTrue(back(own))
        assertTrue(raises(LockEnforcementPolicy.UNKNOWN_OWN_WINDOW_CLASS, own))
        assertFalse(back(allowed))
        assertFalse(back(null))
        assertFalse("Lock is there again", back(own, showing = true))
        assertFalse("Ring, SOS and the PIN page have their own names", back(own, ownClass = "com.familyshield.agent.sos.SosActivity"))
    }

    /** The service must do what the rules above say. */
    @Test
    fun `the service keeps the names and looks once`() {
        val service = source()
        assertEquals(1, Regex("OwnPages\\.nameToKeep\\(lastClassByPkg\\[eventPkg]").findAll(service).count())
        val ownBranch = service.substringAfter("if (eventPkg == packageName) {\n            // Issue #1236").substringBefore("            return\n")
        inOrder(ownBranch, "\n            enforceLockState(windowSnapshot(), packageName)\n", "\n            if (leftLock.lookIsDue(")
        assertTrue(ownBranch.contains("main.postDelayed(leftLockLook, OwnPages.LOOK_AFTER_MS)"))
        val look = service.substringAfter("private val leftLockLook = Runnable {").substringBefore("\n    }\n")
        assertTrue(look.contains("val snapshot = windowSnapshot()") && look.contains("OwnPages.LeftLock.lockComesBack("))
        assertTrue(look.contains("ownPageUnknown = true") && !look.contains("postDelayed"))
        assertTrue(service.contains("resolveOwnLockWindowClass().takeUnless { ownPageUnknown } ?: LockEnforcementPolicy.UNKNOWN_OWN_WINDOW_CLASS.takeIf { ownPageUnknown }"))
    }

    /** Mutant: take the call away, or post it: an app that isn't allowed would have to wait. */
    @Test
    fun `the service judges another app on its own event`() {
        val others = source().substringAfter("override fun onAccessibilityEvent(").substringAfter("guardProtectionScreens(event, foreground)\n")
        inOrder(
            others,
            "\n        restoreRingScreen(event, foreground)\n",
            "\n        enforceLockState(snapshot, foreground ?: eventPkg)\n",
            "\n        if (consentState.isPaused()) {\n",
        )
        assertFalse(others.substringBefore("if (consentState.isPaused())").contains("post"))
    }

    private fun inOrder(text: String, vararg parts: String) {
        val places = parts.map { part -> text.indexOf(part).also { assertTrue("not there: $part", it >= 0) } }
        assertEquals(places.sorted(), places)
    }

    private fun source(): String {
        val relative = "apps/child-android/app/src/main/java/com/familyshield/agent/services/AccessibilityMonitorService.kt"
        var dir: File? = File(System.getProperty("user.dir") ?: ".").absoluteFile
        while (dir != null) {
            val candidate = File(dir, relative)
            if (candidate.isFile) return candidate.readText().replace("\r\n", "\n")
            dir = dir.parentFile
        }
        throw AssertionError("not found: $relative")
    }
}
