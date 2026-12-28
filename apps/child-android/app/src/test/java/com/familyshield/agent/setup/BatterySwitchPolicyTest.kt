package com.familyshield.agent.setup

import android.app.AppOpsManager
import android.app.Application
import android.app.admin.DevicePolicyManager
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.os.Build
import android.os.PowerManager
import android.os.Process
import android.provider.Settings
import com.familyshield.agent.R
import com.familyshield.agent.capabilities.CapabilitiesPolicy
import com.familyshield.agent.security.DeviceAdminManager
import com.familyshield.agent.setup.BatterySwitchRoute.LIST
import com.familyshield.agent.setup.BatterySwitchRoute.NONE
import com.familyshield.agent.setup.BatterySwitchRoute.ONE_TAP
import com.familyshield.agent.setup.OnboardingPolicy.Grant
import com.familyshield.agent.ui.pairing.hintText
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config
import org.robolectric.shadows.ShadowBuild

/** ADR-0098: which battery screen a phone has, and that one without any still gets through the setup. */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34], application = Application::class)
class BatterySwitchPolicyTest {

    private val context: Context = RuntimeEnvironment.getApplication()
    private val admin = DeviceAdminManager(context)
    private val grants = GrantChecks(context, admin)
    private val mayAskOneTap = BatterySwitchPolicy.mayAskOneTap(context)

    private fun route(oneTap: Boolean, oneTapScreen: Boolean, list: Boolean, activeAdmin: Boolean, sdk: Int = 34) =
        BatterySwitchPolicy.route(oneTap, oneTapScreen, list, activeAdmin, sdk)

    @Test
    fun `the one-tap question only for a build that may ask it, else the list`() {
        assertEquals(ONE_TAP, route(oneTap = true, oneTapScreen = true, list = true, activeAdmin = false))
        assertEquals(ONE_TAP, route(oneTap = true, oneTapScreen = true, list = true, activeAdmin = true))
        // The question screen exists on the phone, but Android closes it at once for the Play build.
        assertEquals(LIST, route(oneTap = false, oneTapScreen = true, list = true, activeAdmin = false))
        assertEquals(LIST, route(oneTap = true, oneTapScreen = false, list = true, activeAdmin = false))
    }

    @Test
    fun `no switch means no screen, or a list greyed out by device admin since Android 9`() {
        assertEquals(NONE, route(oneTap = true, oneTapScreen = false, list = false, activeAdmin = false))
        assertEquals(NONE, route(oneTap = false, oneTapScreen = true, list = false, activeAdmin = false))
        assertEquals(NONE, route(oneTap = false, oneTapScreen = true, list = true, activeAdmin = true))
        assertEquals(LIST, route(false, true, true, activeAdmin = true, sdk = Build.VERSION_CODES.O_MR1))
    }

    @Test
    fun `a phone with the screens must give the setting`() {
        installScreens()
        assertTrue(grants.batterySwitchAvailable())
        assertFalse(grants.isGranted(Grant.BATTERY))
        setExempt(true)
        assertTrue(grants.isGranted(Grant.BATTERY))
    }

    @Test
    fun `a phone without any battery screen gets through`() {
        assertFalse(grants.batterySwitchAvailable())
        assertTrue(grants.isGranted(Grant.BATTERY))
        assertFalse(rows().any { it.grant == Grant.BATTERY })
    }

    @Test
    fun `the button opens a screen that this build can use`() {
        installScreens()
        val plan = grants.planBatteryLaunch()
        val list = Settings.ACTION_IGNORE_BATTERY_OPTIMIZATION_SETTINGS
        if (mayAskOneTap) {
            assertEquals(Settings.ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS, plan.primaryIntent.action)
            assertEquals(list, plan.fallbackIntent?.action)
        } else {
            assertEquals(list, plan.primaryIntent.action)
            assertEquals(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, plan.fallbackIntent?.action)
        }
    }

    @Test
    fun `device admin first - the build without the one-tap question has no switch left, a given one stays`() {
        installScreens()
        val policy = context.getSystemService(DevicePolicyManager::class.java)
        shadowOf(policy).setActiveAdmin(admin.adminComponent)
        assertEquals(mayAskOneTap, grants.batterySwitchAvailable())
        setExempt(true)
        assertTrue(grants.batterySwitchAvailable())
        assertTrue(rows().first { it.grant == Grant.BATTERY }.granted)
    }

    @Test
    fun `the report says not applicable only for a phone without the switch`() {
        for (full in listOf(true, false)) {
            assertFalse("battery" in CapabilitiesPolicy.applicableGrants(full, batterySwitchAvailable = false))
            val usual = CapabilitiesPolicy.applicableGrants(full, batterySwitchAvailable = true)
            assertTrue("battery" in usual)
            assertEquals(full, "notification_listener" in usual)
        }
    }

    // Mutants: give the hint for the one-tap question too; leave Samsung out; keep both hints at large text.
    @Test
    fun `the way through the list is told only when the button opens the list`() {
        listOf("Google", "Xiaomi", null).forEach {
            assertEquals(R.string.battery_list_hint, OnboardingPolicy.batteryListHintRes(true, it))
        }
        assertEquals(R.string.battery_list_hint_samsung, OnboardingPolicy.batteryListHintRes(true, "samsung"))
        assertNull(OnboardingPolicy.batteryListHintRes(false, "samsung"))

        installScreens()
        assertEquals("only the build without the one-tap question", !mayAskOneTap, grants.batteryButtonOpensList())
        setExempt(true)
        assertFalse("the setting is given", grants.batteryButtonOpensList())

        assertEquals("list\n\nmaker", hintText("list", "maker", fontScale = 1f))
        assertEquals("list", hintText("list", "maker", fontScale = 2f))
        assertEquals("maker", hintText(null, "maker", fontScale = 2f))
        assertNull(hintText(null, null, fontScale = 1f))
    }

    // Mutants: tell it on the Autostart part, or where the maker's own battery screen opens.
    @Test
    fun `on a Xiaomi phone the way is told on the second part, and only without the maker's own screen`() {
        ShadowBuild.setManufacturer("Xiaomi")
        installScreens()
        setAutostart(AppOpsManager.MODE_IGNORED)
        assertEquals(NextBatteryStep.OPEN_MIUI_AUTOSTART, grants.planBatteryLaunch().evaluation.nextStep)
        assertFalse(grants.batteryButtonOpensList())

        setAutostart(AppOpsManager.MODE_ALLOWED)
        assertEquals(NextBatteryStep.OPEN_BATTERY_SAVER, grants.planBatteryLaunch().evaluation.nextStep)
        assertEquals(!mayAskOneTap, grants.batteryButtonOpensList())

        val own = ComponentName("com.miui.powerkeeper", "com.miui.powerkeeper.ui.HiddenAppsConfigActivity")
        install(own, Settings.ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS, "package")
        assertTrue(grants.planBatteryLaunch().isMiuiOemBatteryScreen)
        assertFalse(grants.batteryButtonOpensList())
    }

    private fun rows() = OnboardingPolicy.rows(batterySwitchAvailable = grants.batterySwitchAvailable()) { grants.isGranted(it) }

    private fun setAutostart(mode: Int) {
        AppOpsManager::class.java
            .getMethod("setMode", Int::class.java, Int::class.java, String::class.java, Int::class.java)
            .invoke(context.getSystemService(AppOpsManager::class.java), MiuiAutostartPolicy.OP_AUTO_START, Process.myUid(), context.packageName, mode)
    }

    private fun setExempt(exempt: Boolean) =
        shadowOf(context.getSystemService(PowerManager::class.java)).setIgnoringBatteryOptimizations(context.packageName, exempt)

    private fun installScreens() {
        val settings = "com.android.settings"
        install(ComponentName(settings, "$settings.List"), Settings.ACTION_IGNORE_BATTERY_OPTIMIZATION_SETTINGS, null)
        install(ComponentName(settings, "$settings.Question"), Settings.ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS, "package")
    }

    private fun install(screen: ComponentName, action: String, scheme: String?) {
        val packages = shadowOf(context.packageManager)
        packages.addActivityIfNotPresent(screen)
        packages.addIntentFilterForActivity(
            screen,
            IntentFilter(action).apply {
                addCategory(Intent.CATEGORY_DEFAULT)
                scheme?.let(::addDataScheme)
            },
        )
    }
}
