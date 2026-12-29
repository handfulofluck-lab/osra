package com.familyshield.agent.services

import android.app.Application
import com.familyshield.agent.commands.LockActivity
import com.familyshield.agent.data.AgentSettings
import com.familyshield.agent.data.RuleRepository
import com.familyshield.agent.data.ConsentState
import com.familyshield.agent.enforcement.LockEnforcementPolicy
import com.familyshield.agent.enforcement.LockState
import com.familyshield.agent.enforcement.OwnPages
import com.familyshield.agent.enforcement.PackageFacts
import com.familyshield.agent.enforcement.VisibleWindow
import com.familyshield.agent.enforcement.WindowSnapshot
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.mockito.Mockito
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config

/** The one look after Lock's page was left belongs to the service that asked for it, and ends with it. */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34], application = Application::class)
class LeftLockLookTest {
    private val app: Application get() = RuntimeEnvironment.getApplication()

    @Before
    fun setUp() {
        LockState.set(app, LockActivity.MODE_LOCKED)
        AccessibilityMonitorService.isRunning = true
    }

    @After
    fun tearDown() {
        connect(null)
        AccessibilityMonitorService.isRunning = false
        LockState.clear(app)
    }

    private fun service() = Robolectric.buildService(AccessibilityMonitorService::class.java).get().also {
        it.settings = Mockito.mock(AgentSettings::class.java)
        it.rules = Mockito.mock(RuleRepository::class.java)
        it.consentState = Mockito.mock(ConsentState::class.java)
        it.packageFacts = object : PackageFacts {
            override fun homePackages(): Set<String> = emptySet()
            override fun dialerRoleHolders(): Set<String> = emptySet()
            override fun isSystemApp(packageName: String): Boolean = false
        }
        @Suppress("UNCHECKED_CAST")
        (field("lastClassByPkg").get(it) as HashMap<String, String>)[app.packageName] = LockEnforcementPolicy.LOCK_ACTIVITY_CLASS
        val oursInFront: (WindowSnapshot) -> WindowSnapshot = {
            WindowSnapshot(app.packageName, listOf(VisibleWindow(app.packageName, inPictureInPicture = false)))
        }
        field("snapshotForTest").set(it, oursInFront)
    }

    private fun field(name: String) = AccessibilityMonitorService::class.java.getDeclaredField(name).apply { isAccessible = true }

    private fun connect(service: AccessibilityMonitorService?) = field("activeInstance").set(null, service)

    private fun ask(service: AccessibilityMonitorService): OwnPages.LeftLock {
        val leftLock = field("leftLock").get(service) as OwnPages.LeftLock
        assertTrue(leftLock.lookIsDue(LockEnforcementPolicy.LOCK_ACTIVITY_CLASS, lockShowing = false))
        (field("main").get(service) as android.os.Handler).postDelayed(field("leftLockLook").get(service) as Runnable, OwnPages.LOOK_AFTER_MS)
        return leftLock
    }

    private fun afterTheLook(): String? {
        shadowOf(android.os.Looper.getMainLooper()).idleFor(java.time.Duration.ofMillis(OwnPages.LOOK_AFTER_MS + 50))
        return shadowOf(app).nextStartedActivity?.component?.className
    }

    /** Without this row the two others would prove nothing. */
    @Test
    fun `the connected service looks and Lock comes back over a page of ours`() {
        val service = service()
        connect(service)
        ask(service)
        assertEquals(LockActivity::class.java.name, afterTheLook())
    }

    /** Mutant: ask only isRunning, which the next service has set again. */
    @Test
    fun `an old service's look does nothing once another one is connected`() {
        val old = service()
        connect(old)
        ask(old)
        connect(service())
        assertNull(afterTheLook())
    }

    /** Mutant: leave the look in the queue, or keep that it was asked for. */
    @Test
    fun `cancelling takes the look away and the next bind may ask again`() {
        val service = service()
        connect(service)
        val leftLock = ask(service)
        AccessibilityMonitorService::class.java.getDeclaredMethod("cancelLeftLockLook").apply { isAccessible = true }.invoke(service)
        assertNull(afterTheLook())
        assertTrue(leftLock.lookIsDue(LockEnforcementPolicy.LOCK_ACTIVITY_CLASS, lockShowing = false))
        assertFalse(leftLock.lookIsDue(LockEnforcementPolicy.LOCK_ACTIVITY_CLASS, lockShowing = false))
    }

    @Test
    fun `unbinding and destroying both cancel it`() {
        val service = source()
        for (end in listOf("override fun onUnbind(", "override fun onDestroy()")) {
            assertTrue(end, service.substringAfter(end).substringBefore("\n    }\n").contains("\n        cancelLeftLockLook()\n"))
        }
    }

    private fun source(): String {
        val relative = "src/main/java/com/familyshield/agent/services/AccessibilityMonitorService.kt"
        var dir: java.io.File? = java.io.File(System.getProperty("user.dir") ?: ".").absoluteFile
        while (dir != null) {
            for (at in listOf(relative, "app/$relative", "apps/child-android/app/$relative")) {
                java.io.File(dir, at).takeIf { it.isFile }?.let { return it.readText().replace("\r\n", "\n") }
            }
            dir = dir.parentFile
        }
        throw AssertionError("not found: $relative")
    }
}
