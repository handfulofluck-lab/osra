package com.familyshield.agent.setup

import android.app.Application
import android.content.Context
import android.content.Intent
import android.content.pm.ActivityInfo
import android.content.pm.ApplicationInfo
import android.content.pm.ResolveInfo
import android.os.LocaleList
import android.provider.Settings
import com.familyshield.agent.R
import com.familyshield.agent.security.TamperScreen
import com.familyshield.agent.security.TamperScreenPolicy
import java.time.Duration
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config
import org.robolectric.shadows.ShadowSystemClock

/** ADR-0098: the phone says which page is its battery list. */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34], application = Application::class)
class BatteryListPageTest {

    private val context: Context = RuntimeEnvironment.getApplication()
    private val upTo13 = "com.android.settings.Settings\$HighPowerApplicationsActivity"
    private val from14 = "com.android.settings.Settings\$AppBatteryUsageActivity"
    private val general = "com.android.settings.SubSettings"
    private val shared = "com.android.settings.spa.SpaActivity"
    private val page = BatteryListPage(
        from14,
        setOf("battery optimization", "app battery usage"),
        switches = setOf("allow background usage"),
        choices = setOf("unrestricted", "optimized"),
    )

    @Before fun setUp() = BatteryListPage.forget()

    private fun screen(
        windowClass: String?,
        title: String?,
        held: Boolean = true,
        pkg: String = "com.android.settings",
        list: BatteryListPage? = page,
        texts: List<String> = listOf("Battery optimization", "Clock"),
        afterPin: Boolean = false,
        admin: Boolean = true,
    ) = TamperScreenPolicy.classify(
        packageName = pkg,
        texts = texts,
        agentLabel = "OSRA Kids",
        adminLabel = "OSRA",
        agentPackage = context.packageName,
        ourAdminActive = admin,
        windowClass = windowClass,
        ourSpecialAccess = if (held) setOf(TamperScreenPolicy.SpecialAccess.BATTERY) else emptySet(),
        windowTitle = title,
        batteryList = list,
        batteryPagesOpen = afterPin,
    )

    private fun phoneAnswers(
        activityName: String,
        activityLabel: String?,
        appLabel: String = "Settings",
        label: Int = 0,
        pkg: String = "com.android.settings",
        action: String = Settings.ACTION_IGNORE_BATTERY_OPTIMIZATION_SETTINGS,
    ) {
        val info = ResolveInfo().apply {
            activityInfo = ActivityInfo().apply {
                packageName = pkg
                name = activityName
                nonLocalizedLabel = activityLabel
                labelRes = label
                applicationInfo = ApplicationInfo().apply { packageName = pkg; nonLocalizedLabel = appLabel }
            }
        }
        @Suppress("DEPRECATION")
        shadowOf(context.packageManager).setResolveInfosForIntent(Intent(action), listOf(info))
    }

    // Mutants: compare only the class; only the title.
    @Test fun `every way to the list asks for the PIN`() {
        for ((way, window) in mapOf(
            "Android 13 and lower, opened directly" to (upTo13 to null),
            "Android 13 and lower, through Special app access" to (general to "Battery optimization"),
            "Android 14 and newer, opened directly" to (from14 to null),
            "Android 14 and newer, from inside Settings" to (general to "App battery usage"),
            "Android 14 and newer, the page shared by many lists" to (shared to "App battery usage"),
            "split screen or a small window, OSRA's or another app's half is the active one" to (null to " App battery usage "),
            "split screen or a small window, the list's half is the active one" to (general to "App battery usage"),
        )) assertEquals(way, TamperScreen.SPECIAL_ACCESS, screen(window.first, window.second))
    }

    // Mutants: compare the texts on the page instead of its title; forget that OSRA has to hold the setting.
    @Test fun `no other page of Settings asks, and the list doesn't during setup`() {
        for (title in listOf("Special app access", "Apps", "Settings", "", null)) for (type in listOf(general, shared, null)) {
            assertEquals("$type $title", TamperScreen.NONE, screen(type, title))
        }
        for (type in listOf(upTo13, from14, general, null)) assertEquals("$type", TamperScreen.NONE, screen(type, "App battery usage", held = false))
    }

    // Mutants: only the list; any app's page; one of the two choices is enough (a battery page can say "Optimized").
    @Test fun `the page of OSRA's own battery use asks too, that of another app doesn't`() {
        for (way in listOf(listOf("Allow background usage"), listOf("Unrestricted", "Optimized", "Restricted"))) {
            for (type in listOf(general, null)) {
                assertEquals(TamperScreen.SPECIAL_ACCESS, screen(type, "Battery usage", texts = way + "OSRA Kids"))
                assertEquals(TamperScreen.NONE, screen(type, "Battery usage", texts = way + "Clock"))
                assertEquals("setup", TamperScreen.NONE, screen(type, "Battery usage", texts = way + "OSRA Kids", held = false))
            }
        }
        assertEquals("how much each app used", TamperScreen.NONE, screen(general, "Battery usage", texts = listOf("OSRA Kids", "Optimized", "3%")))
    }

    private val withForceStop = listOf("OSRA Kids", "Unrestricted", "Optimized", "Restricted", "Force stop", "Uninstall")

    // Mutants: ignore the PIN; open the pages of other apps' settings too; forget OSRA's name.
    @Test fun `in the way out, the battery pages don't ask a second time`() {
        for (held in listOf(false, true)) {
            assertNotEquals("without the PIN", TamperScreen.NONE, screen(general, "Battery", held, texts = withForceStop, admin = false))
            assertEquals(TamperScreen.NONE, screen(general, "Battery", held, texts = withForceStop, afterPin = true, admin = false))
            for ((type, title) in listOf(upTo13 to null, from14 to null, general to "App battery usage")) {
                assertEquals("$type", TamperScreen.NONE, screen(type, title, held, afterPin = true, admin = false))
            }
        }
    }

    /** Texts and classes read on a Galaxy A33 with Android 16 in English (UK), 31 Dec 2026. */
    @Test fun `in the way out, a Galaxy's battery page doesn't ask, right after the tap and later`() {
        val galaxy = page.copy(windowClass = from14, names = setOf("manage battery usage"), choices = setOf("unrestricted", "optimised"))
        val texts = listOf(
            "Navigate up", "Battery", "OSRA Kids", "Version 0.2.0",
            "Unrestricted", "Allow this app to use battery in the background without restrictions. This may reduce your battery life.",
            "Optimised", "Optimise based on your usage of this app. Recommended for most apps.",
            "Restricted", "Restrict battery usage while this app is running in the background.",
            "Uninstall", "Force stop",
        )
        for (type in listOf(null, general)) {
            assertEquals(TamperScreen.APP_INFO, screen(type, "Battery", held = false, list = galaxy, texts = texts, admin = false))
            assertEquals(TamperScreen.NONE, screen(type, "Battery", held = false, list = galaxy, texts = texts, afterPin = true, admin = false))
        }
    }

    // Mutants: any page that says "Unrestricted"; any page of Settings; a phone that can't answer opens everything.
    @Test fun `in the way out, everything next to the battery pages asks as always`() {
        val appInfo = listOf("OSRA Kids", "Battery", "Unrestricted", "Force stop", "Uninstall")
        assertEquals(TamperScreen.APP_INFO, screen(general, "App info", held = false, texts = appInfo, afterPin = true, admin = false))
        for (type in listOf("InstalledAppDetails", "AppInfoDashboardActivity", "UninstallerActivity", "SecAccessibilityDetailsActivity", "SecDeviceAdminAdd")) {
            for (title in listOf("Battery", "App battery usage")) {
                assertNotEquals(type, TamperScreen.NONE, screen("com.android.settings.$type", title, held = false, texts = withForceStop, afterPin = true))
            }
        }
        assertEquals(TamperScreen.UNINSTALL, screen(null, null, pkg = "com.google.android.packageinstaller", texts = listOf("OSRA Kids", "Do you want to uninstall this app?"), afterPin = true))
        assertEquals("the phone can't say", TamperScreen.APP_INFO, screen(general, "Battery", held = false, list = null, texts = withForceStop, afterPin = true, admin = false))
    }

    // Mutant: look at the title before the app.
    @Test fun `the guard's log names the reason, never the text`() {
        fun reason(title: String?, texts: List<String>) = TamperScreenPolicy.classifyWithReason(
            packageName = "com.android.settings", texts = texts, agentLabel = "OSRA Kids", adminLabel = "OSRA",
            agentPackage = context.packageName, ourAdminActive = true, windowClass = general,
            ourSpecialAccess = setOf(TamperScreenPolicy.SpecialAccess.BATTERY), windowTitle = title, batteryList = page,
        ).wordList
        assertEquals("BATTERY_LIST_PAGE", reason("Battery optimization", listOf("Clock")))
        assertEquals("BATTERY_PAGE_OF_ONE_APP", reason("Battery usage", listOf("OSRA Kids", "Allow background usage")))
    }

    @Test fun `emergency call, SOS and a ringing call are never the list`() {
        for (pkg in listOf("com.android.phone", "com.android.server.telecom", "com.google.android.dialer", "com.samsung.android.incallui", "com.android.systemui", context.packageName)) {
            assertEquals(pkg, TamperScreen.NONE, screen(from14, "App battery usage", pkg = pkg))
        }
    }

    // Mutant: a phone without an answer protects nothing, or everything.
    @Test fun `a phone that can't say which page it is behaves as before`() {
        val none = BatteryListPage.of(context)
        assertEquals(BatteryListPage(null, emptySet()), none)
        for (list in listOf(none, null)) {
            assertEquals(TamperScreen.SPECIAL_ACCESS, screen(upTo13, null, list = list))
            for (type in listOf(general, shared, from14, null)) for (title in listOf("App battery usage", "", null)) {
                assertEquals("$type $title", TamperScreen.NONE, screen(type, title, list = list))
            }
        }
    }

    @Test fun `the phone's own answer is used, in any language`() {
        val makersOwn = "com.android.settings.Settings\$MakersOwnActivity"
        phoneAnswers(makersOwn, "تحسين البطارية")
        assertEquals(BatteryListPage(makersOwn, setOf("تحسين البطارية")), BatteryListPage.of(context))
    }

    // Mutant: read the name in OSRA's own language. (OSRA's own texts stand in for those of Settings.)
    @Test fun `the name is read in the phone's language, whatever OSRA is set to`() {
        phoneAnswers(from14, null, label = R.string.battery_way_out_title, pkg = context.packageName)
        fun names(language: String) = BatteryListPage.read(context, LocaleList.forLanguageTags(language)).names
        assertEquals(setOf(context.getString(R.string.battery_way_out_title).lowercase()), names("en"))
        assertEquals(1, names("ar").size)
        assertNotEquals(names("en"), names("ar"))
    }

    // Mutant: take the class as it comes.
    @Test fun `a class that many pages share doesn't make them all the list`() {
        for (type in listOf(general, shared, "com.android.settings.Settings")) {
            phoneAnswers(type, "Battery optimization")
            assertEquals(type, BatteryListPage(null, setOf("battery optimization")), BatteryListPage.read(context, LocaleList.getDefault()))
        }
    }

    // Mutant: know the shared classes only by name.
    @Test fun `a class that also shows the list of apps isn't used`() {
        val makersOwn = "com.android.settings.Settings\$ManyListsActivity"
        phoneAnswers(makersOwn, "Battery optimization")
        phoneAnswers(makersOwn, "Apps", action = Settings.ACTION_APPLICATION_SETTINGS)
        assertEquals(BatteryListPage(null, setOf("battery optimization")), BatteryListPage.of(context))
    }

    // Mutants: keep "nothing" for good; ask again at every look.
    @Test fun `a phone that couldn't answer is asked again after a minute`() {
        assertFalse(BatteryListPage.of(context).isKnown)
        phoneAnswers(from14, "Battery optimization")
        ShadowSystemClock.advanceBy(Duration.ofMillis(BatteryListPage.ASK_AGAIN_MS - 1_000))
        assertFalse(BatteryListPage.of(context).isKnown)
        ShadowSystemClock.advanceBy(Duration.ofMillis(2_000))
        assertEquals(from14, BatteryListPage.of(context).windowClass)
    }

    // Mutant: take the page's name also when it is only the name of the app.
    @Test fun `a list that is only called Settings doesn't make every page the list`() {
        phoneAnswers(from14, "Settings")
        assertEquals(BatteryListPage(from14, emptySet()), BatteryListPage.of(context))
    }

    // Mutant: leave one of the two ways out of the service.
    @Test fun `the guard asks for the window in front and for each window that shares the screen`() {
        val service = java.io.File("src/main/java/com/familyshield/agent/services/AccessibilityMonitorService.kt").readText()
        val shared = service.substringAfter("private fun coverSharedProtectionScreens()").substringBefore("private fun removeGuardCover()")
        val asked = "batteryList = com.familyshield.agent.setup.BatteryListPage.of(this)"
        assertTrue(asked in shared && "windowTitle = runCatching { window.title }.getOrNull()" in shared)
        assertTrue(asked in service.replace(shared, "") && "windowTitle = windowTitle" in service)
        val afterPin = "batteryPagesOpen = com.familyshield.agent.setup.BatteryWayOut.pagesOpen(this)"
        assertTrue("only a window that has the whole screen", afterPin in service && afterPin !in shared)
    }
}
