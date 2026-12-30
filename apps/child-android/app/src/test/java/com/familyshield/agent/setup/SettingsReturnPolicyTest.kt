package com.familyshield.agent.setup

import com.familyshield.agent.setup.OnboardingPolicy.Grant
import java.io.File
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * First run: OSRA Kids returns by itself after a permission is switched on in Settings.
 *
 * Mutants: watch on a paired phone; watch battery on Xiaomi, or a system sheet; open a step on top of old Settings
 * pages; keep watching after the parent came back;
 * open the direct usage page on Xiaomi, on Android 9, beside the animated guide, or a second time.
 */
class SettingsReturnPolicyTest {

    @Test
    fun `only the steps that open a Settings page are watched`() {
        val everywhere = setOf(Grant.ACCESSIBILITY, Grant.USAGE_ACCESS, Grant.OVERLAY, Grant.LOCATION, Grant.NOTIFICATION_LISTENER)
        assertEquals(everywhere + Grant.BATTERY, Grant.values().filter { watch(it) }.toSet())
        // Xiaomi's battery step has two switches; coming back after the first one would skip the second.
        assertEquals(everywhere, Grant.values().filter { watch(it, maker = "Xiaomi", brand = "Redmi") }.toSet())
        assertEquals(everywhere, Grant.values().filter { watch(it, maker = "unknown", brand = "POCO") }.toSet())
    }

    private fun watch(
        grant: Grant,
        paired: Boolean = false,
        on: Boolean = false,
        maker: String? = "samsung",
        brand: String? = "samsung",
    ) = SettingsReturnPolicy.shouldWatch(grant, paired, on, maker, brand)

    @Test
    fun `the first setup starts Android's Settings afresh, a paired phone and a maker's app never`() {
        listOf(
            "android.settings.ACCESSIBILITY_DETAILS_SETTINGS",
            "android.settings.ACCESSIBILITY_SETTINGS",
            "android.settings.USAGE_ACCESS_SETTINGS",
            "android.settings.action.MANAGE_OVERLAY_PERMISSION",
            "android.settings.IGNORE_BATTERY_OPTIMIZATION_SETTINGS",
            "android.settings.REQUEST_IGNORE_BATTERY_OPTIMIZATIONS",
            "android.settings.APPLICATION_DETAILS_SETTINGS",
        ).forEach {
            assertTrue(it, SettingsReturnPolicy.startsSettingsAfresh(paired = false, action = it))
            assertFalse(it, SettingsReturnPolicy.startsSettingsAfresh(paired = true, action = it))
        }
        listOf(null, "miui.intent.action.OP_AUTO_START", "miui.intent.action.APP_PERM_EDITOR").forEach {
            assertFalse("$it", SettingsReturnPolicy.startsSettingsAfresh(paired = false, action = it))
        }
    }

    /** Without this the parent pressed Back eight times on a Galaxy A33. Mutant: open one step with startActivity. */
    @Test
    fun `every Settings page of the setup opens through the one place that starts Settings afresh`() {
        val source = locate("src/main/java/com/familyshield/agent/setup/PairingActivity.kt").readText()
        val open = source.substringAfter("private fun openSettingsPage(intent: Intent) {").substringBefore("\n    }\n")
        assertTrue(open.contains("SettingsReturnPolicy.startsSettingsAfresh(paired = settings.isManagedWhenAlreadyActiveSync()"))
        assertTrue(open.contains("Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TASK"))
        listOf("intent", "own", "list", "plan.primaryIntent", "plan.fallbackIntent", "grants.appInfoIntent()").forEach {
            assertTrue(it, source.contains("runCatching { openSettingsPage($it) }"))
            assertFalse(it, source.contains("runCatching { startActivity($it) }"))
        }
        assertTrue(source.contains("launch = ::openSettingsPage,"))
        val battery = source.substringAfter("OnboardingPolicy.Grant.BATTERY -> {\n").substringBefore("else -> grants.fixIntent(g)")
        assertTrue(battery.indexOf("watchForReturn(g)") in 0 until battery.indexOf("openSettingsPage(plan.primaryIntent)"))
    }

    @Test
    fun `a paired phone or a permission that is already on is never watched`() {
        Grant.values().forEach {
            assertFalse(it.name, watch(it, paired = true))
            assertFalse(it.name, watch(it, on = true))
        }
    }

    private fun direct(
        sdk: Int = 34,
        maker: String? = "samsung",
        brand: String? = "samsung",
        guide: Boolean = false,
        tried: Boolean = false,
    ) = SettingsReturnPolicy.opensUsageAccessDirectly(sdk, maker, brand, guide, tried)

    @Test
    fun `usage access opens at OSRA Kids from Android 10, once`() {
        assertTrue(direct())
        assertTrue(direct(sdk = 29))
        assertFalse(direct(sdk = 28))
        assertFalse(direct(tried = true))
    }

    @Test
    fun `Xiaomi phones and builds with the animated guide keep the list`() {
        assertFalse(direct(maker = "Xiaomi", brand = "Redmi"))
        assertFalse(direct(maker = "unknown", brand = "POCO"))
        assertFalse(direct(guide = true))
    }

    @Test
    fun `the watch ends when the parent is back and never starts a screen over a visible one`() {
        val source = locate("src/main/java/com/familyshield/agent/setup/PairingActivity.kt").readText()
        val resume = source.substringAfter("override fun onResume()").substringBefore("private fun onPermissionOrActionReturned")
        assertTrue(resume.contains("settingsReturnWatch?.cancel()"))
        val watch = source.substringAfter("private fun watchForReturn").substringBefore("private fun launchUsageAccessSettings")
        assertTrue(watch.contains("if (activityResumed || !isOn()) continue"))
        assertTrue(watch.contains("SettingsReturnPolicy.WATCH_MS"))
        assertTrue(watch.contains("return@launch"))
    }

    /** #442 moved Usage access behind its information page. Mutant: open the plain list there, or drop the watch. */
    @Test
    fun `usage access is watched and opened at OSRA Kids from its information page`() {
        val source = locate("src/main/java/com/familyshield/agent/setup/PairingActivity.kt").readText()
        val agreed = source.substringAfter("DisclosureTopic.APP_INFO -> {").substringBefore("DisclosureTopic.LOCATION -> {")
        assertTrue(agreed.contains("watchForReturn(OnboardingPolicy.Grant.USAGE_ACCESS)"))
        assertTrue(agreed.contains("launchUsageAccessSettings(intent)"))
    }

    private fun locate(relativeToModule: String): File {
        val working = File(System.getProperty("user.dir") ?: ".").absoluteFile
        return listOf(File(working, relativeToModule), File(working, "app/$relativeToModule"))
            .firstOrNull { it.isFile }
            ?: error("could not find $relativeToModule below ${working.path}")
    }
}
