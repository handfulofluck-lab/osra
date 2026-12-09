package com.familyshield.agent.setup

import android.os.Build
import android.provider.Settings
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * #1287 finding 2: the Accessibility step must choose OSRA's own switch where the platform supports it, and the
 * general list where the OEM skin does not. Mutants: always choose the details screen (a dead button on MIUI), or
 * never choose it (today's behaviour, the parent hunts through "Downloaded apps").
 */
class AccessibilitySettingsIntentTest {

    @Test
    fun `the component extra is a flattened string, which is what Settings reads`() {
        // Codex's review of #1301: AOSP's AccessibilityDetailsSettingsFragment unflattens a String; a
        // ComponentName parcelable extra is ignored and the screen falls back to the general list.
        assertEquals(
            "com.osratech.child.full/com.osratech.child.full.services.AccessibilityMonitorService",
            AccessibilitySettingsIntent.componentExtra(
                "com.osratech.child.full",
                "com.osratech.child.full.services.AccessibilityMonitorService",
            ),
        )
    }

    @Test
    fun `on API 33 and later with a resolvable details screen, it chooses our own switch`() {
        val choice = AccessibilitySettingsIntent.chooseAction(
            sdkInt = Build.VERSION_CODES.TIRAMISU,
            resolvesDetails = true,
        )
        assertEquals(AccessibilitySettingsIntent.ACTION_DETAILS, choice.action)
        assertTrue(choice.withComponent)
    }

    @Test
    fun `on API 33 and later without a details screen, it falls back to the general list`() {
        val choice = AccessibilitySettingsIntent.chooseAction(
            sdkInt = Build.VERSION_CODES.TIRAMISU,
            resolvesDetails = false,
        )
        assertEquals(Settings.ACTION_ACCESSIBILITY_SETTINGS, choice.action)
        assertFalse(choice.withComponent)
    }

    @Test
    fun `before API 33 it stays on the general list, resolvable or not`() {
        for (resolves in listOf(true, false)) {
            val choice = AccessibilitySettingsIntent.chooseAction(
                sdkInt = Build.VERSION_CODES.S_V2,
                resolvesDetails = resolves,
            )
            assertEquals("resolves=$resolves", Settings.ACTION_ACCESSIBILITY_SETTINGS, choice.action)
        }
    }

    @Test
    fun `a successful details launch never opens the general list`() {
        val attempts = mutableListOf<String>()
        val outcome = AccessibilitySettingsIntent.launchWithFallback(
            primary = "details",
            fallback = "general",
            launch = { attempts += it },
        )

        assertTrue(outcome.launched)
        assertEquals(listOf("details"), attempts)
        assertNull(outcome.primaryFailure)
        assertNull(outcome.fallbackFailure)
    }

    @Test
    fun `a refused details launch immediately opens the general list`() {
        val attempts = mutableListOf<String>()
        val outcome = AccessibilitySettingsIntent.launchWithFallback(
            primary = "details",
            fallback = "general",
            launch = {
                attempts += it
                if (it == "details") throw SecurityException("OPEN_ACCESSIBILITY_DETAILS_SETTINGS required")
            },
        )

        assertTrue(outcome.launched)
        assertEquals(listOf("details", "general"), attempts)
        assertTrue(outcome.primaryFailure is SecurityException)
        assertNull(outcome.fallbackFailure)
    }

    @Test
    fun `a failure of both screens is returned instead of swallowed`() {
        val outcome = AccessibilitySettingsIntent.launchWithFallback(
            primary = "details",
            fallback = "general",
            launch = { throw SecurityException("refused $it") },
        )

        assertFalse(outcome.launched)
        assertTrue(outcome.primaryFailure is SecurityException)
        assertTrue(outcome.fallbackFailure is SecurityException)
    }

    @Test
    fun `a general-list failure is not retried as a duplicate launch`() {
        val attempts = mutableListOf<String>()
        val outcome = AccessibilitySettingsIntent.launchWithFallback(
            primary = "general",
            fallback = null,
            launch = {
                attempts += it
                throw SecurityException("refused")
            },
        )

        assertFalse(outcome.launched)
        assertEquals(listOf("general"), attempts)
        assertNull(outcome.fallbackFailure)
    }

    @Test
    fun `only a details launch gets a general-list fallback`() {
        assertEquals(
            Settings.ACTION_ACCESSIBILITY_SETTINGS,
            AccessibilitySettingsIntent.fallbackAction(AccessibilitySettingsIntent.ACTION_DETAILS),
        )
        assertNull(AccessibilitySettingsIntent.fallbackAction(Settings.ACTION_ACCESSIBILITY_SETTINGS))
        assertNull(AccessibilitySettingsIntent.fallbackAction(""))
    }

    @Test
    fun `Xiaomi Redmi and POCO on API 33+ bypass details screen and open general list (#1578)`() {
        // #1578: MIUI/HyperOS resolves and accepts ACTION_ACCESSIBILITY_DETAILS_SETTINGS without
        // throwing, then immediately exits without showing OSRA's toggle.
        for (oem in listOf("Xiaomi", "xiaomi", "Redmi", "POCO", " POCO ")) {
            val byMfg = AccessibilitySettingsIntent.chooseAction(
                sdkInt = Build.VERSION_CODES.TIRAMISU,
                resolvesDetails = true,
                manufacturer = oem,
                brand = "Android",
            )
            assertEquals("manufacturer=$oem", Settings.ACTION_ACCESSIBILITY_SETTINGS, byMfg.action)
            assertFalse("manufacturer=$oem must not pass component extra", byMfg.withComponent)

            val byBrand = AccessibilitySettingsIntent.chooseAction(
                sdkInt = Build.VERSION_CODES.UPSIDE_DOWN_CAKE,
                resolvesDetails = true,
                manufacturer = "Qualcomm",
                brand = oem,
            )
            assertEquals("brand=$oem", Settings.ACTION_ACCESSIBILITY_SETTINGS, byBrand.action)
            assertFalse("brand=$oem must not pass component extra", byBrand.withComponent)
        }
    }

    @Test
    fun `non-Xiaomi OEMs on API 33+ still choose the direct details screen when resolvable (#1578)`() {
        for ((mfg, brand) in listOf("Google" to "google", "samsung" to "samsung", "motorola" to "motorola", null to null)) {
            val choice = AccessibilitySettingsIntent.chooseAction(
                sdkInt = Build.VERSION_CODES.TIRAMISU,
                resolvesDetails = true,
                manufacturer = mfg,
                brand = brand,
            )
            assertEquals("mfg=$mfg brand=$brand", AccessibilitySettingsIntent.ACTION_DETAILS, choice.action)
            assertTrue("mfg=$mfg brand=$brand", choice.withComponent)
        }
    }
}
