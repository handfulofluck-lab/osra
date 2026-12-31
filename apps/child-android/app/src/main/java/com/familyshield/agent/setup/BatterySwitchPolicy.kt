package com.familyshield.agent.setup

import android.Manifest
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.os.PowerManager
import android.provider.Settings

/** The screen on which a parent can let OSRA run in the background. */
enum class BatterySwitchRoute {
    /** Android's own question with one Allow button. Only a build that holds the permission for it may ask. */
    ONE_TAP,

    /** The phone's list of apps in its battery settings. */
    LIST,

    /** This phone has no switch that a parent could use. Setup goes on without it. */
    NONE,
}

/**
 * ADR-0098: the battery setting is a required step on every phone, so a phone without the switch must be
 * recognised, or its setup could never end.
 *
 * What Android does (Settings and SettingsLib sources, Android 9 to 15):
 * - The one-tap question closes at once, without a word, for an app without REQUEST_IGNORE_BATTERY_OPTIMIZATIONS.
 *   The Play build doesn't hold it, so it must open the list.
 * - The list shows an active device administrator as unrestricted and greys it out, while
 *   `PowerManager.isIgnoringBatteryOptimizations` stays false. The step therefore comes before Device admin
 *   ([OnboardingPolicy.Grant]). A phone on which Device admin came first has no switch left on the list.
 */
object BatterySwitchPolicy {

    fun route(
        mayAskOneTap: Boolean,
        oneTapScreenExists: Boolean,
        listScreenExists: Boolean,
        activeDeviceAdmin: Boolean,
        sdk: Int,
    ): BatterySwitchRoute = when {
        mayAskOneTap && oneTapScreenExists -> BatterySwitchRoute.ONE_TAP
        listScreenExists && !(activeDeviceAdmin && sdk >= Build.VERSION_CODES.P) -> BatterySwitchRoute.LIST
        else -> BatterySwitchRoute.NONE
    }

    fun routeFor(context: Context, activeDeviceAdmin: Boolean): BatterySwitchRoute = route(
        mayAskOneTap = mayAskOneTap(context),
        oneTapScreenExists = exists(context, oneTapIntent(context)),
        listScreenExists = exists(context, listIntent()),
        activeDeviceAdmin = activeDeviceAdmin,
        sdk = Build.VERSION.SDK_INT,
    )

    fun mayAskOneTap(context: Context): Boolean =
        context.checkSelfPermission(Manifest.permission.REQUEST_IGNORE_BATTERY_OPTIMIZATIONS) ==
            PackageManager.PERMISSION_GRANTED

    fun oneTapIntent(context: Context): Intent =
        Intent(Settings.ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS, Uri.parse("package:" + context.packageName))

    /** The setting itself, or null when the phone can't answer. */
    private fun setting(context: Context): Boolean? = runCatching {
        context.getSystemService(PowerManager::class.java)?.isIgnoringBatteryOptimizations(context.packageName)
    }.getOrNull()

    /** For asking a parent: without an answer nothing is asked for. */
    fun settingHeld(context: Context): Boolean = setting(context) ?: true

    /** For the guard over the list: without an answer the list stays open, as for the other permissions. */
    fun settingGiven(context: Context): Boolean = setting(context) == true

    fun listIntent(): Intent = Intent(Settings.ACTION_IGNORE_BATTERY_OPTIMIZATION_SETTINGS)

    /** A failed look counts as "there is a screen": an error must never let a phone skip the step. */
    private fun exists(context: Context, intent: Intent): Boolean =
        runCatching { context.packageManager.resolveActivity(intent, 0) != null }.getOrDefault(true)
}
