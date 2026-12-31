package com.familyshield.agent.location

import android.app.Application
import android.content.Context
import android.content.Intent
import android.content.pm.ActivityInfo
import android.content.pm.ApplicationInfo
import android.content.pm.ResolveInfo
import android.os.LocaleList
import android.provider.Settings
import com.familyshield.agent.enforcement.EssentialPackages
import com.familyshield.agent.enforcement.PackageFacts
import com.familyshield.agent.enforcement.VisibleWindow
import com.familyshield.agent.enforcement.WindowBounds
import com.familyshield.agent.enforcement.WindowSnapshot
import com.familyshield.agent.location.LocationOffPolicy.PageLoad
import com.familyshield.agent.location.LocationOffPolicy.RaiseReason
import com.familyshield.agent.security.TamperScreen
import java.io.File
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config

/** #1438: our button "Open location settings" really leads to that page, in every language, and to no other page. */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34], application = Application::class)
class LocationPageOpens1438Test {

    private val context: Context = RuntimeEnvironment.getApplication()
    private val own = EssentialPackages.OWN_PACKAGE
    private val settings = "com.android.settings"
    private val ourPage = "com.familyshield.agent.location.LocationOffBlockActivity"
    private val right = "com.android.settings.Settings\$LocationSettingsActivity"
    private val home = "com.android.settings.homepage.SettingsHomepageActivity"
    private val general = "com.android.settings.SubSettings"
    private val facts = object : PackageFacts {
        override fun isSystemApp(pkg: String) = pkg.startsWith("com.android.")
        override fun homePackages() = setOf("com.sec.android.app.launcher")
        override fun dialerRoleHolders() = emptySet<String>()
    }

    @Before fun setUp() = LocationSettingsPage.forget()

    @After fun tearDown() = LocationPageOpening.cancel()

    private fun shown(
        active: String,
        windowClass: String?,
        load: PageLoad,
        texts: List<String> = emptyList(),
        title: String? = null,
        page: LocationSettingsPage? = LocationSettingsPage(setOf("localisation")),
        others: List<VisibleWindow> = emptyList(),
        tamper: TamperScreen = TamperScreen.NONE,
        settingsClass: String? = null,
    ) = LocationOffPolicy.presentation(
        locationOffActive = true,
        lockActive = false,
        ringing = false,
        keyguardLocked = false,
        protectedOwnScreenShowing = false,
        snapshot = WindowSnapshot(active, listOf(window(active)) + others),
        fallbackPackage = active,
        activeWindowClass = windowClass,
        activeVisibleTexts = texts,
        tamperScreen = tamper,
        ownPackage = own,
        ownWindowClass = ourPage,
        facts = facts,
        activeWindowTitle = title,
        page = page,
        load = load,
        namedPageClass = settingsClass,
    ).reason

    private fun window(pkg: String, pip: Boolean = false) = VisibleWindow(pkg, pip, WindowBounds(0, 0, 1080, 2400))

    // The A33, 31 Dec: 87 ms after the page was in front, with the class still that of the page before.
    // Mutants: believe the old class; count the page as another app's window beside ours.
    @Test fun `the page our button opened is not covered before Settings have named it`() {
        for (before in listOf(home, general, null)) for (texts in listOf(emptyList(), listOf("Localisation", "Désactivé"))) {
            assertEquals("$before", null, shown(settings, before, PageLoad.CLASS_UNKNOWN, texts))
        }
        for (load in listOf(PageLoad.CLASS_UNKNOWN, PageLoad.CONTENT_UNKNOWN)) {
            for (type in listOf(right, general)) {
                assertEquals("our page is still the active one, $load", null, shown(own, ourPage, load, others = listOf(window(settings)), settingsClass = type))
            }
        }
    }

    // Mutant: end the time as soon as the class is there.
    @Test fun `a page in a general window gets time for its title and texts`() {
        assertEquals("nothing on it yet", null, shown(settings, general, PageLoad.CONTENT_UNKNOWN))
        assertEquals("no title yet", null, shown(settings, general, PageLoad.CONTENT_UNKNOWN, listOf("Désactivé")))
        assertEquals("another page", RaiseReason.SETTINGS_NOT_RECOGNISED, shown(settings, general, PageLoad.CONTENT_UNKNOWN, listOf("Son"), "Son"))
    }

    // Mutants: open the time to every app; to every page of Settings, in front or beside ours; forget the guard's word; count a small window.
    @Test fun `what is closed stays closed while the page opens`() {
        for (load in listOf(PageLoad.CLASS_UNKNOWN, PageLoad.CONTENT_UNKNOWN)) {
            for (pkg in listOf("com.android.chrome", "com.google.android.youtube", "com.sec.android.app.launcher", "com.android.vending")) {
                assertEquals("$load $pkg", RaiseReason.OTHER_APP, shown(pkg, right, load))
            }
            assertEquals(RaiseReason.SETTINGS_PROTECTED_PAGE, shown(settings, null, load, tamper = TamperScreen.APP_INFO))
            for (words in listOf("Force stop", "Uninstall", "Accessibility", "Private DNS", "فرض الإيقاف")) {
                assertEquals("$load $words", RaiseReason.SETTINGS_OTHER_WORDS, shown(settings, general, load, listOf(words)))
            }
            assertEquals(RaiseReason.SECOND_WINDOW, shown(own, ourPage, load, others = listOf(window("com.android.chrome"))))
            assertEquals(RaiseReason.SECOND_WINDOW, shown(own, ourPage, load, others = listOf(window(settings, pip = true))))
        }
        for (page in listOf(home, "com.android.settings.applications.InstalledAppDetails", "com.android.settings.DeviceAdminAdd", "com.android.settings.Settings\$WifiSettingsActivity")) {
            assertEquals(page, RaiseReason.SETTINGS_OTHER_CLASS, shown(settings, page, PageLoad.CONTENT_UNKNOWN))
            assertEquals("$page beside ours", RaiseReason.SECOND_WINDOW, shown(own, ourPage, PageLoad.CONTENT_UNKNOWN, others = listOf(window(settings)), settingsClass = page))
        }
    }

    // Mutants: never end the time; compare a row of the page instead of its title; ignore the class.
    @Test fun `after that time only the Location page itself stays open, in the phone's language`() {
        val done = PageLoad.DONE
        for (type in listOf(right, general, null)) assertEquals("$type", null, shown(settings, type, done, listOf("Désactivé"), " Localisation "))
        assertEquals(RaiseReason.SETTINGS_NOT_READABLE, shown(settings, general, done))
        assertEquals("a row", RaiseReason.SETTINGS_NOT_RECOGNISED, shown(settings, general, done, listOf("Localisation", "Son"), "Paramètres"))
        assertEquals("a longer title", RaiseReason.SETTINGS_NOT_RECOGNISED, shown(settings, general, done, listOf("Son"), "Localisation du son"))
        assertEquals(RaiseReason.SETTINGS_OTHER_CLASS, shown(settings, home, done, listOf("Son"), "Localisation"))
        assertEquals(RaiseReason.SETTINGS_OTHER_WORDS, shown(settings, general, done, listOf("Force stop"), "Localisation"))
        assertEquals(RaiseReason.OTHER_APP, shown("com.android.chrome", right, done, title = "Localisation"))
        assertEquals("beside our page", RaiseReason.SECOND_WINDOW, shown(own, ourPage, done, others = listOf(window(settings)), settingsClass = right))
        for (page in listOf(null, LocationSettingsPage(emptySet()))) for (title in listOf("Localisation", "", null)) {
            assertEquals("a phone without an answer", RaiseReason.SETTINGS_NOT_RECOGNISED, shown(settings, general, done, listOf("Son"), title, page))
        }
    }

    // Mutants: no end; start without a tap.
    @Test fun `the time starts with the tap and ends by itself`() {
        assertEquals(0L, LocationPageOpening.remainingMs(500L))
        LocationPageOpening.opened(1_000L)
        assertEquals(2_000L, LocationPageOpening.remainingMs(1_000L))
        assertEquals(1L, LocationPageOpening.remainingMs(2_999L))
        for (now in listOf(3_000L, 60_000L, 999L)) assertEquals("$now", 0L, LocationPageOpening.remainingMs(now))
        LocationPageOpening.cancel()
        assertEquals(0L, LocationPageOpening.remainingMs(1_001L))
        assertEquals(PageLoad.DONE, LocationPageOpening.load(1_001L))
    }

    // The A33 and the simulated phone, 31 Dec: this order of events brought our page back over the right one.
    // Mutants: a start picture names the page; the stopover does; a name from before the tap counts.
    @Test fun `the start picture of Settings doesn't name the page`() {
        val picture = "android.widget.FrameLayout"
        val stopover = "com.android.settings.homepage.DeepLinkHomepageActivity"
        LocationPageOpening.named(home, 900L)
        LocationPageOpening.opened(1_000L)
        LocationPageOpening.named(home, 999L)
        for ((step, windowClass) in listOf(null, picture, "androidx.appcompat.widget.Toolbar", stopover).withIndex()) {
            LocationPageOpening.named(windowClass, 1_100L + step)
            assertEquals("$windowClass", PageLoad.CLASS_UNKNOWN, LocationPageOpening.load(1_200L))
        }
        LocationPageOpening.named(right, 1_300L)
        LocationPageOpening.named(picture, 1_310L)
        assertEquals(PageLoad.CONTENT_UNKNOWN, LocationPageOpening.load(1_320L))
        assertEquals("a view on the page doesn't rename it", right, LocationPageOpening.pageClass)
        assertEquals(null, shown(settings, LocationPageOpening.pageClass, LocationPageOpening.load(1_320L)))
        LocationPageOpening.named(home, 1_400L)
        assertEquals("the child went back", RaiseReason.SETTINGS_OTHER_CLASS, shown(settings, LocationPageOpening.pageClass, LocationPageOpening.load(1_450L)))
        assertEquals(PageLoad.DONE, LocationPageOpening.load(3_000L))
    }

    // Mutant: forget to close what a view leaves behind when the time is over.
    @Test fun `after the time a start picture or a stopover stays closed`() {
        for (type in listOf("android.widget.FrameLayout", "com.android.settings.homepage.DeepLinkHomepageActivity")) {
            assertEquals(type, RaiseReason.SETTINGS_OTHER_CLASS, shown(settings, type, PageLoad.DONE, listOf("Son"), "Localisation"))
        }
    }

    private fun phoneAnswers(label: String?, res: Int = 0, pkg: String = settings, appLabel: String = "Settings") {
        val info = ResolveInfo().apply {
            activityInfo = ActivityInfo().apply {
                packageName = pkg
                name = right
                nonLocalizedLabel = label
                labelRes = res
                applicationInfo = ApplicationInfo().apply { packageName = pkg; nonLocalizedLabel = appLabel }
            }
        }
        @Suppress("DEPRECATION")
        shadowOf(context.packageManager).setResolveInfosForIntent(Intent(Settings.ACTION_LOCATION_SOURCE_SETTINGS), listOf(info))
    }

    // Mutants: take the title also when it is only the app's name; take the answer of any app.
    @Test fun `the phone says what the page is called`() {
        assertEquals(emptySet<String>(), LocationSettingsPage.of(context).names)
        for (name in listOf("Location", "الموقع", "Localisation", "Konum", "Lokasi", "مقام")) {
            LocationSettingsPage.forget()
            phoneAnswers(name)
            assertTrue(name, LocationSettingsPage.of(context).isTitle(name))
            assertFalse(name, LocationSettingsPage.of(context).isTitle("Settings"))
            assertFalse(name, LocationSettingsPage.of(context).isTitle(null))
        }
        phoneAnswers("Settings")
        assertEquals(emptySet<String>(), LocationSettingsPage.read(context, LocaleList.getDefault()).names)
        phoneAnswers("Maps", pkg = "com.google.android.apps.maps")
        assertEquals(emptySet<String>(), LocationSettingsPage.read(context, LocaleList.getDefault()).names)
    }

    // Mutant: take the event's class for Settings although the phone hasn't named the page since the tap.
    @Test fun `the service and the button use it`() {
        val main = File("src/main/java/com/familyshield/agent")
        val service = File(main, "services/AccessibilityMonitorService.kt").readText()
        val look = service.substringAfter("private fun enforceLocationOffBlock(").substringBefore("Issue #460: show the screen")
        for (line in listOf(
            "LocationPageOpening.load(uptime)",
            "main.postDelayed(locationPageRecheck, pageLoadsForMs)",
            "windowTitle = runCatching { root.window?.title }.getOrNull()",
            "LocationSettingsPage.of(this)",
            "load = load,",
            "namedPageClass = com.familyshield.agent.location.LocationPageOpening.pageClass,",
        )) assertTrue(line, line in look)
        assertTrue("LocationPageOpening.named(event.className?.toString(), event.eventTime)" in service)
        assertTrue("main.removeCallbacks(locationPageRecheck)" in service.substringAfter("override fun onDestroy()"))
        val button = File(main, "location/LocationOffBlockActivity.kt").readText()
            .substringAfter("private fun openLocationSettings()").substringBefore("private fun openEmergencyDialer()")
        assertTrue(button.indexOf("LocationPageOpening.opened(") in 0 until button.indexOf("startActivity(locationIntent)"))
        assertEquals("only the button starts it", 1, main.walk().filter { it.extension == "kt" }.sumOf { it.readText().split("LocationPageOpening.opened(").size - 1 })
    }
}
