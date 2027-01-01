package com.familyshield.agent.services

import android.app.Activity
import android.app.Application
import android.location.LocationManager
import android.os.SystemClock
import android.view.accessibility.AccessibilityEvent
import com.familyshield.agent.data.AgentSettings
import com.familyshield.agent.data.ConsentState
import com.familyshield.agent.enforcement.OwnPageInFront
import com.familyshield.agent.enforcement.PackageFacts
import com.familyshield.agent.enforcement.VisibleWindow
import com.familyshield.agent.enforcement.WindowBounds
import com.familyshield.agent.enforcement.WindowSnapshot
import com.familyshield.agent.location.LocationOffBlockActivity
import com.familyshield.agent.location.LocationOffState
import com.familyshield.agent.location.LocationPageOpening
import com.familyshield.agent.setup.PairingActivity
import java.io.File
import org.junit.After
import org.junit.Assert.assertFalse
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
import org.robolectric.shadows.ShadowLog

/**
 * #1438: after a tap on its own button the location page leaves, also when the service still remembers the name of an older
 * page of ours. These rows run the service's own look at the windows.
 */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34], application = Application::class)
class LocationPageLeaves1438Test {
    private val app: Application get() = RuntimeEnvironment.getApplication()
    private val ours get() = app.packageName
    private lateinit var service: AccessibilityMonitorService
    private val locationPage = Mockito.mock(LocationOffBlockActivity::class.java)
    private val olderPage: Activity = Mockito.mock(PairingActivity::class.java)
    private var visible = 0

    @Before
    fun setUp() {
        OwnPageInFront.reset()
        shadowOf(app.getSystemService(LocationManager::class.java)).setLocationEnabled(false)
        LocationOffState.markTurnedOff(app, 1L)
        service = Robolectric.buildService(AccessibilityMonitorService::class.java).get()
        service.settings = Mockito.mock(AgentSettings::class.java)
        Mockito.`when`(service.settings.isManagedToStartNewSync()).thenReturn(true)
        Mockito.`when`(service.settings.deviceIdSync()).thenReturn("device")
        com.familyshield.agent.setup.SetupCompletionStore.markCompleted(app, "device")
        service.consentState = Mockito.mock(ConsentState::class.java)
        service.packageFacts = object : PackageFacts {
            override fun homePackages() = setOf("com.android.launcher3")
            override fun dialerRoleHolders() = emptySet<String>()
            override fun isSystemApp(packageName: String) = packageName == SETTINGS
        }
        remembered(PairingActivity::class.java.name)
    }

    @After
    fun tearDown() {
        repeat(visible) { LocationOffBlockActivity.onStoppedVisible() }
        OwnPageInFront.reset()
        LocationPageOpening.cancel()
        LocationOffState.clear(app)
    }

    private fun remembered(name: String?) {
        @Suppress("UNCHECKED_CAST")
        val names = AccessibilityMonitorService::class.java.getDeclaredField("lastClassByPkg").apply { isAccessible = true }.get(service) as HashMap<String, String>
        if (name == null) names.remove(ours) else names[ours] = name
    }

    private fun locationPageOpens() {
        LocationOffBlockActivity.onStartedVisible()
        visible++
        OwnPageInFront.onResumed(locationPage)
    }

    private fun locationPageStops() {
        OwnPageInFront.onPaused(locationPage)
        LocationOffBlockActivity.onStoppedVisible()
        visible--
    }

    /** The tap: our page pauses and is still visible, and Settings haven't come yet. */
    private fun tapOnTheButton() {
        LocationPageOpening.opened(SystemClock.uptimeMillis())
        OwnPageInFront.onPaused(locationPage)
    }

    /** True when the service puts the location page in front or covers a window. */
    private fun comesBack(front: String, vararg windows: VisibleWindow = arrayOf(VisibleWindow(front))): Boolean =
        AccessibilityMonitorService::class.java
            .getDeclaredMethod("enforceLocationOffBlock", WindowSnapshot::class.java, String::class.java, AccessibilityEvent::class.java)
            .apply { isAccessible = true }
            .invoke(service, WindowSnapshot(front, windows.toList()), front, null) as Boolean

    // Mutant: the remembered name decides, as before.
    @Test
    fun `after the tap the page isn't started again, whatever page of ours the service remembers`() {
        locationPageOpens()
        assertFalse("before the tap", comesBack(ours))
        tapOnTheButton()
        for (name in listOf(PairingActivity::class.java.name, LocationOffBlockActivity::class.java.name, null)) {
            remembered(name)
            assertFalse("$name", comesBack(ours))
            assertFalse("$name, Settings are behind it", comesBack(ours, VisibleWindow(ours), VisibleWindow(SETTINGS)))
        }
    }

    @Test
    fun `once the page has stopped, every other app brings it back`() {
        locationPageOpens()
        tapOnTheButton()
        locationPageStops()
        assertTrue(comesBack(GAME))
    }

    // Mutants: ask only whether the page is visible somewhere; without a remembered name take a visible location page (K31);
    // believe the location page's remembered name.
    @Test
    fun `another page of ours over it or beside it isn't the location page, whatever is remembered`() {
        val halves = arrayOf(VisibleWindow(ours, bounds = UPPER), VisibleWindow(ours, bounds = LOWER))
        locationPageOpens()
        for (name in listOf(PairingActivity::class.java.name, null, LocationOffBlockActivity::class.java.name)) {
            remembered(name)
            OwnPageInFront.onPaused(locationPage)
            OwnPageInFront.onResumed(olderPage)
            assertTrue("$name, over it", comesBack(ours))
            OwnPageInFront.onResumed(locationPage)
            assertTrue("$name, beside it, both in use", comesBack(ours, *halves))
            OwnPageInFront.onPaused(olderPage)
            assertFalse("$name, the location page alone again", comesBack(ours))
        }
    }

    @Test
    fun `a page that has just become visible is known before it reports itself`() {
        remembered(null)
        LocationOffBlockActivity.onStartedVisible()
        visible++
        assertFalse(comesBack(ours))
    }

    @Test
    fun `a page of ours after the location page has stopped isn't the location page`() {
        locationPageOpens()
        locationPageStops()
        assertTrue(comesBack(ours))
    }

    // Mutant: an exempt page of ours excuses the other windows too.
    @Test
    fun `split screen and a small window are still answered`() {
        locationPageOpens()
        val small = WindowBounds(600, 1800, 1040, 2050)
        assertTrue("split screen", comesBack(ours, VisibleWindow(ours, bounds = UPPER), VisibleWindow(GAME, bounds = LOWER)))
        assertTrue("small window", comesBack(ours, VisibleWindow(GAME, true, small), VisibleWindow(ours)))
        assertTrue("our own small window", comesBack(ours, VisibleWindow(ours, true, small)))
        assertTrue("another app in front", comesBack(GAME, VisibleWindow(GAME), VisibleWindow(ours)))
    }

    @Test
    fun `the log tells the kind of the remembered name and no name`() {
        ShadowLog.clear()
        assertTrue(comesBack(ours))
        val line = ShadowLog.getLogs().map { it.msg }.single { "block shown" in it }
        assertTrue(line, "(OSRA, name other, visible false)" in line)
        assertFalse(line, "PairingActivity" in line)
    }

    // Mutant: take a line out of FamilyShieldApp.
    @Test
    fun `every page of ours reports itself`() {
        val source = File("src/main/java/com/familyshield/agent/FamilyShieldApp.kt").readText()
        fun part(name: String) = source.substringAfter("override fun $name(").substringBefore("override fun")
        assertTrue("OwnPageInFront.onResumed(activity)" in part("onActivityResumed"))
        assertTrue("OwnPageInFront.onPaused(activity)" in part("onActivityPaused"))
    }

    private companion object {
        const val SETTINGS = "com.android.settings"
        const val GAME = "com.example.game"
        val UPPER = WindowBounds(0, 0, 1080, 1200)
        val LOWER = WindowBounds(0, 1200, 1080, 2400)
    }
}
