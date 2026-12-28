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
 * Mutants: watch on a paired phone; watch battery or a system sheet; keep watching after the parent came back;
 * open the direct usage page on Xiaomi, on Android 9, beside the animated guide, or a second time.
 */
class SettingsReturnPolicyTest {

    @Test
    fun `only the steps that open a Settings page are watched`() {
        val watched = Grant.values().filter { SettingsReturnPolicy.shouldWatch(it, paired = false, alreadyGranted = false) }
        assertEquals(
            setOf(Grant.ACCESSIBILITY, Grant.USAGE_ACCESS, Grant.OVERLAY, Grant.LOCATION, Grant.NOTIFICATION_LISTENER),
            watched.toSet(),
        )
    }

    @Test
    fun `a paired phone or a permission that is already on is never watched`() {
        Grant.values().forEach {
            assertFalse(it.name, SettingsReturnPolicy.shouldWatch(it, paired = true, alreadyGranted = false))
            assertFalse(it.name, SettingsReturnPolicy.shouldWatch(it, paired = false, alreadyGranted = true))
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
