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
import org.robolectric.shadows.ShadowLog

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

    @Before fun setUp() {
        LocationSettingsPage.forget()
        LocationPageOpening.cancel()
    }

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
        named: String? = null,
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
        namedPage = named?.let { LocationPageOpening.Page(settings, it, 1L) },
    ).reason

    private fun window(pkg: String, pip: Boolean = false) = VisibleWindow(pkg, pip, WindowBounds(0, 0, 1080, 2400))

    // The A33, 31 Dec: 87 ms after the page was in front, with the class still that of the page before.
    // Mutants: believe the old class; count the page as another app's window beside ours.
    @Test fun `the page our button opened is not covered before Settings have named it`() {
        for (before in listOf(home, general, null)) for (texts in listOf(emptyList(), listOf("Localisation", "Désactivé"))) {
            assertEquals("$before", null, shown(settings, before, PageLoad.CLASS_UNKNOWN, texts))
        }
        assertEquals("our page is still the active one", null, shown(own, ourPage, PageLoad.CLASS_UNKNOWN, others = listOf(window(settings))))
        assertEquals("and the page is named", null, shown(own, ourPage, PageLoad.CONTENT_UNKNOWN, others = listOf(window(settings)), named = right))
    }

    // Mutant: end the time as soon as the class is there.
    // Mutant: a page without a title stays open although its rows are there.
    @Test fun `a page in a general window gets time until its first text`() {
        assertEquals("nothing on it yet", null, shown(settings, general, PageLoad.CONTENT_UNKNOWN))
        for (title in listOf(null, "", " ")) {
            assertEquals("rows and no title", RaiseReason.SETTINGS_NOT_RECOGNISED, shown(settings, general, PageLoad.CONTENT_UNKNOWN, listOf("Wi-Fi", "Son"), title))
        }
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
        for (page in listOf(home, "com.android.settings.applications.InstalledAppDetails", "com.android.settings.DeviceAdminAdd", "com.android.settings.Settings\$WifiSettingsActivity", general)) {
            if (page != general) assertEquals(page, RaiseReason.SETTINGS_OTHER_CLASS, shown(settings, page, PageLoad.CONTENT_UNKNOWN))
            assertEquals("$page beside ours", RaiseReason.SECOND_WINDOW, shown(own, ourPage, PageLoad.CONTENT_UNKNOWN, others = listOf(window(settings)), named = page))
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
        assertEquals("beside our page", RaiseReason.SECOND_WINDOW, shown(own, ourPage, done, others = listOf(window(settings)), named = right))
        for (page in listOf(null, LocationSettingsPage(emptySet()))) for (title in listOf("Localisation", "", null)) {
            assertEquals("a phone without an answer", RaiseReason.SETTINGS_NOT_RECOGNISED, shown(settings, general, done, listOf("Son"), title, page))
        }
    }

    // Mutants: no end; start without a tap.
    @Test fun `the time starts with the tap and ends by itself`() {
        assertEquals(0L, LocationPageOpening.remainingMs(500L))
        LocationPageOpening.opened(1_000L)
        assertEquals(LocationPageOpening.LOAD_MS, LocationPageOpening.remainingMs(1_000L))
        assertEquals(1L, LocationPageOpening.remainingMs(1_000L + LocationPageOpening.LOAD_MS - 1L))
        for (now in listOf(1_000L + LocationPageOpening.LOAD_MS, 60_000L, 999L)) assertEquals("$now", 0L, LocationPageOpening.remainingMs(now))
        LocationPageOpening.cancel()
        assertEquals(0L, LocationPageOpening.remainingMs(1_001L))
        assertEquals(PageLoad.DONE, LocationPageOpening.load(1_001L))
    }

    // Hosted API 34, 1 Jan: Location settings gained focus 2.85 s after the tap, after the old two-second window.
    // Mutants: restore that shorter window; allow every named Settings page during the longer window.
    @Test fun `a slow first focus stays inside the bounded opening time`() {
        LocationPageOpening.opened(1_000L)
        event(picture, 3_850L)
        assertEquals("the real page is still opening", null, shownAt(3_850L, null, emptyList()))
        event(right, 4_000L)
        assertEquals("named after three seconds", PageLoad.CONTENT_UNKNOWN, LocationPageOpening.load(4_000L))
        assertEquals("the Location page stays open", null, shownAt(4_000L, name))
        event(home, 4_100L)
        assertEquals("another named page is covered at once", RaiseReason.SETTINGS_OTHER_CLASS, shownAt(4_100L, name))
    }

    // Mutants: no end; the button's longer time also applies to Settings arriving on their own.
    @Test fun `only the button has the longer time`() {
        LocationPageOpening.opened(1_000L)
        event(picture, 1_100L)
        assertEquals("five seconds without a name", RaiseReason.SETTINGS_OTHER_CLASS, shownAt(6_000L, null, emptyList()))

        LocationPageOpening.cancel()
        LocationPageOpening.entered(settings, right, 4_000L, 4_000L)
        assertEquals("Settings on their own keep two seconds", 1_500L, LocationPageOpening.remainingMs(4_000L))
        assertEquals(1_001L, LocationPageOpening.remainingMs(4_499L))
        assertEquals(1_000L, LocationPageOpening.remainingMs(4_500L))
        assertEquals(1L, LocationPageOpening.remainingMs(5_499L))
        assertEquals(0L, LocationPageOpening.remainingMs(5_500L))
        assertEquals(PageLoad.DONE, LocationPageOpening.load(5_500L))
    }

    // Ahmed, 1 Jan: real-phone visits need the opening time, with no page name in the line.
    // Mutants: log more than once per tap, log a class name, or log Settings arriving on their own.
    @Test fun `each button tap reports its first page name once as a number`() {
        ShadowLog.clear()
        LocationPageOpening.opened(1_000L)
        event(right, 4_000L)
        event(home, 4_100L)
        assertEquals(listOf("named_after_ms=3000"), ShadowLog.getLogs().filter { it.tag == "LocationPageOpening" }.map { it.msg })

        LocationPageOpening.opened(10_000L)
        event(right, 12_000L)
        assertEquals(
            listOf("named_after_ms=3000", "named_after_ms=2000"),
            ShadowLog.getLogs().filter { it.tag == "LocationPageOpening" }.map { it.msg },
        )

        LocationPageOpening.cancel()
        ShadowLog.clear()
        LocationPageOpening.entered(settings, right, 4_000L, 4_000L)
        assertTrue(ShadowLog.getLogs().none { it.tag == "LocationPageOpening" })
    }

    private val picture = "android.widget.FrameLayout"
    private val stopover = "com.android.settings.homepage.DeepLinkHomepageActivity"

    private val samsung = "com.samsung.android.settings"

    /** The last class of each package, as the service keeps it. Every row below goes through the events, as on a phone. */
    private val last = mutableMapOf<String, String>()

    private fun event(windowClass: String?, atMs: Long, pkg: String = settings) {
        windowClass?.let { last[pkg] = it }
        LocationPageOpening.named(pkg, windowClass, atMs)
    }

    private val name = "Localisation"

    /** [title] and [texts] are those of the window in front, which the phone tells rightly also when an event is lost. */
    private fun shownAt(nowMs: Long, title: String?, texts: List<String> = listOf("Désactivé"), pkg: String = settings) =
        LocationPageOpening.load(nowMs).let { load ->
            shown(pkg, last[pkg].takeIf { load != PageLoad.CLASS_UNKNOWN }, load, texts, title)
        }

    // The A33, 31 Dec: the start picture came 0.2 s before the page, and our page came back over it.
    // Mutants: a start picture names the page; a name from before the tap counts.
    @Test fun `the start picture of Settings doesn't name the page`() {
        event(home, 900L)
        LocationPageOpening.opened(1_000L)
        event(home, 999L)
        for ((step, windowClass) in listOf(null, picture).withIndex()) {
            event(windowClass, 1_100L + step)
            assertEquals("$windowClass", PageLoad.CLASS_UNKNOWN, LocationPageOpening.load(1_200L))
            assertEquals("$windowClass", null, shownAt(1_200L, null, emptyList()))
        }
        event(right, 1_300L)
        assertEquals(PageLoad.CONTENT_UNKNOWN, LocationPageOpening.load(1_320L))
        for (now in listOf(1_320L, 3_000L, 60_000L)) assertEquals("$now", null, shownAt(now, name))
    }

    // The simulated phone, Android 14, 31 Dec: in 6 of 12 tries the page itself was never told, in others too early.
    // Mutants: the stopover closes the page; the stopover names the page; the same moment counts as later.
    @Test fun `the page stays open when Android tells the way to it last, or nothing else`() {
        for (way in listOf(picture, stopover)) {
            for (told in listOf(listOf(right to 1_300L, way to 1_200L), listOf(right to 1_300L, way to 1_300L), listOf(way to 1_200L), listOf(way to 1_200L, right to 1_300L))) {
                last.clear()
                LocationPageOpening.opened(1_000L)
                told.forEach { (type, at) -> event(type, at) }
                for (now in listOf(1_400L, 3_000L, 60_000L)) assertEquals("$told $now", null, shownAt(now, name))
                if (told.any { it.first == right }) assertEquals(right, LocationPageOpening.page?.windowClass)
            }
        }
    }

    // Mutants: a class that names no page is open for good; its rows count; an empty or missing title is enough.
    @Test fun `a class that names no page stays open only with the Location page's own title`() {
        for (way in listOf(picture, stopover)) for (rows in listOf(emptyList(), listOf(name, "Use location", "On"))) {
            event(way, 100L)
            for (title in listOf("Paramètres", "Son", "$name du son", "", null)) {
                assertEquals("$way $title $rows", RaiseReason.SETTINGS_OTHER_CLASS, shownAt(60_000L, title, rows))
            }
            assertEquals("no answer from the phone", RaiseReason.SETTINGS_OTHER_CLASS, shown(settings, way, PageLoad.DONE, rows, name, LocationSettingsPage(emptySet())))
            assertEquals(RaiseReason.SETTINGS_OTHER_WORDS, shownAt(60_000L, name, listOf("Force stop")))
        }
        assertEquals("during the time", RaiseReason.SETTINGS_OTHER_CLASS, shown(settings, stopover, PageLoad.CONTENT_UNKNOWN, emptyList(), "Paramètres"))
        assertEquals("nothing there yet", null, shown(settings, stopover, PageLoad.CONTENT_UNKNOWN))
    }

    // Mutants: views never count; an older event is dropped.
    @Test fun `after the page every other window of Settings closes, as before`() {
        val menus = listOf("android.widget.PopupWindow\$PopupDecorView", "androidx.appcompat.widget.MenuPopupWindow\$MenuDropDownListView", "android.widget.ListPopupWindow\$DropDownListView", "android.view.View")
        val dialogs = listOf("android.app.AlertDialog", "android.app.Dialog", "androidx.appcompat.app.AlertDialog")
        for (window in menus + dialogs + home + "com.android.settings.applications.InstalledAppDetails") for (at in listOf(0L, 500L, 1_250L, 1_600L, 30_000L)) {
            LocationPageOpening.opened(1_000L)
            event(right, 1_300L)
            event(window, at)
            for (now in listOf(1_700L, 60_000L)) assertEquals("$window at $at, $now", RaiseReason.SETTINGS_OTHER_CLASS, shownAt(now, name))
        }
    }

    // Mutant: a tap keeps the page of the tap before.
    @Test fun `a second tap knows nothing of the first`() {
        LocationPageOpening.opened(1_000L)
        event(right, 1_300L)
        for (first in listOf(picture, stopover)) {
            LocationPageOpening.opened(10_000L)
            event(first, 10_100L)
            assertEquals(first, PageLoad.CLASS_UNKNOWN, LocationPageOpening.load(10_200L))
            assertEquals("$first, the page never came", RaiseReason.SETTINGS_OTHER_CLASS, shownAt(10_000L + LocationPageOpening.LOAD_MS, "Paramètres"))
        }
    }

    // Mutant: ignore the stopover for good.
    @Test fun `going back to the main page closes it, during the time and after it`() {
        for (main in listOf(home, stopover)) for (back in listOf(1_900L, 30_000L)) {
            LocationPageOpening.opened(1_000L)
            event(right, 1_300L)
            event(main, back)
            for (now in listOf(back + 1L, 60_000L)) assertEquals("$main $now", RaiseReason.SETTINGS_OTHER_CLASS, shownAt(now, "Paramètres"))
            assertEquals(main, LocationPageOpening.page?.windowClass)
        }
    }

    // Mutant: the page of one package stands for the other one.
    @Test fun `the two packages of Settings don't share a page`() {
        LocationPageOpening.opened(1_000L)
        event(right, 1_300L)
        assertEquals(RaiseReason.SECOND_WINDOW, shown(own, ourPage, PageLoad.CONTENT_UNKNOWN, others = listOf(window(samsung)), named = right))
        event(stopover, 1_200L, samsung)
        assertEquals("an older one of the other package counts", samsung, LocationPageOpening.page?.packageName)
    }

    // Between two pages Android names no window at all. Mutants: that is another app; it stays open for good.
    @Test fun `no window in front is excused only until the page is named`() {
        fun nothing(load: PageLoad) = shown("", null, load, others = emptyList())
        assertEquals(null, nothing(PageLoad.CLASS_UNKNOWN))
        for (load in listOf(PageLoad.CONTENT_UNKNOWN, PageLoad.DONE)) assertEquals("$load", RaiseReason.OTHER_APP, nothing(load))
    }

    // Mutant: no wait left means never.
    @Test fun `the block that comes too soon after the last one waits for the rest of the time`() {
        assertEquals(0L, LocationOffPolicy.reraiseInMs(100L, null))
        assertEquals(200L, LocationOffPolicy.reraiseInMs(2_000L, 1_500L))
        assertEquals(0L, LocationOffPolicy.reraiseInMs(2_200L, 1_500L))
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
            "if (inSettings && load == com.familyshield.agent.location.LocationOffPolicy.PageLoad.CLASS_UNKNOWN) {",
            "main.postDelayed(locationPageRecheck, waitMs)",
            "LocationOffPolicy.reraiseInMs(uptime, lastLocationOffReraiseMs)",
            "main.postDelayed(locationPageRecheck, pageLoadsForMs)",
            "windowTitle = runCatching { root.window?.title }.getOrNull()",
            "LocationSettingsPage.of(this)",
            "load = load,",
            "namedPage = com.familyshield.agent.location.LocationPageOpening.page,",
        )) assertTrue(line, line in look)
        assertTrue("LocationPageOpening.named(eventPkg, event.className?.toString(), event.eventTime)" in service)
        assertTrue("main.removeCallbacks(locationPageRecheck)" in service.substringAfter("override fun onDestroy()"))
        val button = File(main, "location/LocationOffBlockActivity.kt").readText()
            .substringAfter("private fun openLocationSettings()").substringBefore("private fun openEmergencyDialer()")
        assertTrue(button.indexOf("LocationPageOpening.opened(") in 0 until button.indexOf("startActivity(locationIntent)"))
        assertEquals("only the button starts it", 1, main.walk().filter { it.extension == "kt" }.sumOf { it.readText().split("LocationPageOpening.opened(").size - 1 })
    }
}
