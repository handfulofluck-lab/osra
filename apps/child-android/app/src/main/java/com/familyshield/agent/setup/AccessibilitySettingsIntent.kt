package com.familyshield.agent.setup

import android.os.Build
import android.provider.Settings

/**
 * #1287 finding 2: the Accessibility step opened Android's general Accessibility list, so the parent had to find
 * "Downloaded apps" and then OSRA on their own. On Android 13+ `ACTION_ACCESSIBILITY_DETAILS_SETTINGS` goes
 * straight to our own service's switch.
 *
 * Intent selection and fallback control flow live here as plain data, so the JVM suite needs no Android `Intent`.
 * [GrantChecks] builds the primary Intent and [PairingActivity] adapts that choice and its fallback for the device.
 */
object AccessibilitySettingsIntent {

    /**
     * `Settings.ACTION_ACCESSIBILITY_DETAILS_SETTINGS` by value: the constant is missing from the SDK stub this
     * app compiles against, while the activity itself has existed since API 26.
     */
    const val ACTION_DETAILS: String = "android.settings.ACCESSIBILITY_DETAILS_SETTINGS"

    /**
     * The extra Settings' details screen reads (AOSP `AccessibilityDetailsSettingsFragment`): a **flattened
     * string**, not a `ComponentName` parcelable — a parcelable extra is ignored and the screen falls back to the
     * general list, which is what Codex caught on the first version of this change.
     */
    fun componentExtra(packageName: String, serviceClassName: String): String =
        "$packageName/$serviceClassName"

    /** What to open, and whether the OSRA service component travels with it. */
    data class Choice(val action: String, val withComponent: Boolean)

    /**
     * The details screen when the platform has it (API 33+) *and* something on this device resolves it; the
     * general list otherwise. Resolvability does not prove that Android will permit the start, so [PairingActivity]
     * also uses [launchWithFallback] to catch a refused details launch and open the general list immediately.
     */
    fun chooseAction(sdkInt: Int = Build.VERSION.SDK_INT, resolvesDetails: Boolean): Choice =
        if (sdkInt >= Build.VERSION_CODES.TIRAMISU && resolvesDetails) {
            Choice(ACTION_DETAILS, withComponent = true)
        } else {
            Choice(Settings.ACTION_ACCESSIBILITY_SETTINGS, withComponent = false)
        }

    fun fallbackAction(action: String): String? =
        if (action == ACTION_DETAILS) Settings.ACTION_ACCESSIBILITY_SETTINGS else null

    data class LaunchOutcome(
        val launched: Boolean,
        val primaryFailure: Exception?,
        val fallbackFailure: Exception?,
    )

    fun <T> launchWithFallback(primary: T, fallback: T?, launch: (T) -> Unit): LaunchOutcome {
        try {
            launch(primary)
            return LaunchOutcome(launched = true, primaryFailure = null, fallbackFailure = null)
        } catch (primaryFailure: Exception) {
            if (fallback == null) {
                return LaunchOutcome(launched = false, primaryFailure = primaryFailure, fallbackFailure = null)
            }
            try {
                launch(fallback)
                return LaunchOutcome(launched = true, primaryFailure = primaryFailure, fallbackFailure = null)
            } catch (fallbackFailure: Exception) {
                return LaunchOutcome(launched = false, primaryFailure = primaryFailure, fallbackFailure = fallbackFailure)
            }
        }
    }
}
