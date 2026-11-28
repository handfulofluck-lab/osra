package com.familyshield.agent.setup

import android.app.AppOpsManager
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.os.PowerManager
import android.provider.Settings

/** Classification of Xiaomi/MIUI Autostart AppOp (`10008`). */
enum class MiuiAutostartState {
    /** Non-Xiaomi device, or `OP_AUTO_START` (`10008`) explicitly reports `MODE_ALLOWED`. */
    ALLOWED,

    /** `OP_AUTO_START` (`10008`) explicitly reports a non-allowed mode (never overridable by confirmation). */
    DENIED,

    /** Xiaomi-family device where `OP_AUTO_START` could not be read via AppOps reflection. */
    UNREADABLE,
}

/**
 * Which Settings screen Xiaomi's `Grant.BATTERY` onboarding step should open next (osra-security#78).
 *
 * Live Redmi capture (`osra-security#78#7242473626`) showed two MIUI-specific facts:
 * 1. `MIUIOP(10008)` (`OP_AUTO_START`) **is** readable (`ignore` -> `allow`), so Autostart must be
 *    requested and verified **first** via [NextBatteryStep.OPEN_MIUI_AUTOSTART] rather than gated
 *    behind `PowerManager.isIgnoringBatteryOptimizations`.
 * 2. MIUI redirects `Settings.ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS` to PowerKeeper's
 *    `HiddenAppsConfigActivity` ("Battery saver -> No restrictions"), which updates PowerKeeper's
 *    private DB without adding the app to Android's `deviceidle whitelist`
 *    (`isIgnoringBatteryOptimizations` stays `false`). Once Autostart is granted and the parent has
 *    opened MIUI's battery-saver screen, [shouldOfferConfirmation] exposes the explicit parent
 *    confirmation button (same pattern as `#1235` for unreadable `MIUIOP 10021`) so setup neither
 *    fails open nor loops endlessly.
 */
enum class NextBatteryStep {
    OPEN_MIUI_AUTOSTART,
    OPEN_BATTERY_SAVER,
    COMPLETE,
}

/** Unified OEM-aware evaluation driving completion, step routing, and confirmation UI together. */
data class BatteryStepEvaluation(
    val isGranted: Boolean,
    val nextStep: NextBatteryStep,
    val shouldOfferConfirmation: Boolean,
)

object MiuiAutostartPolicy {

    /** MIUI AppOp for Autostart (`OP_AUTO_START`). */
    const val OP_AUTO_START: Int = 10008

    const val MODE_ALLOWED: Int = AppOpsManager.MODE_ALLOWED

    private const val PREFS = "osra_miui_autostart_confirm_v1"
    private const val KEY_PARENT_CONFIRMED = "parent_confirmed"
    private const val KEY_BATTERY_SAVER_OPENED = "battery_saver_opened"
    private const val KEY_BATTERY_SAVER_CONFIRMED = "battery_saver_confirmed"

    fun isXiaomiFamily(manufacturer: String?): Boolean =
        MiuiBackgroundPopupPolicy.isXiaomiFamily(manufacturer)

    /** Pure classifier (JVM-tested): readable denial always takes precedence over unreadable. */
    fun classifyState(manufacturer: String?, op10008Mode: Int?): MiuiAutostartState {
        if (!isXiaomiFamily(manufacturer)) return MiuiAutostartState.ALLOWED
        if (op10008Mode == null) return MiuiAutostartState.UNREADABLE
        return if (op10008Mode == MODE_ALLOWED) MiuiAutostartState.ALLOWED else MiuiAutostartState.DENIED
    }

    /**
     * Pure decision for the Autostart half (JVM-tested):
     * - [MiuiAutostartState.ALLOWED] -> `true`.
     * - [MiuiAutostartState.DENIED] -> always `false` (parent confirmation cannot override a readable denial).
     * - [MiuiAutostartState.UNREADABLE] -> `parentConfirmed` (`false` by default).
     */
    fun isAutostartAllowed(
        manufacturer: String?,
        op10008Mode: Int?,
        parentConfirmed: Boolean = false,
    ): Boolean = when (classifyState(manufacturer, op10008Mode)) {
        MiuiAutostartState.ALLOWED -> true
        MiuiAutostartState.DENIED -> false
        MiuiAutostartState.UNREADABLE -> parentConfirmed
    }

    /**
     * Single source of truth for `Grant.BATTERY` completion, next Settings screen, and confirmation UI:
     * - Non-Xiaomi: `ignoringBatteryOptimizations` alone (`OPEN_BATTERY_SAVER` -> `COMPLETE`, never offers confirmation).
     * - Xiaomi/Redmi/POCO:
     *   1. Resolves Autostart (`OP_AUTO_START` = `10008`) **first** (`OPEN_MIUI_AUTOSTART`); readable `DENIED`
     *      is never overridable by confirmation.
     *   2. Once Autostart is satisfied, requires either AOSP `ignoringBatteryOptimizations` or explicit
     *      parent confirmation after opening MIUI PowerKeeper's battery-saver screen
     *      (`batterySaverOpened && batterySaverConfirmed`).
     */
    fun evaluateBatteryStep(
        manufacturer: String?,
        ignoringBatteryOptimizations: Boolean,
        op10008Mode: Int?,
        autostartConfirmed: Boolean = false,
        batterySaverOpened: Boolean = false,
        batterySaverConfirmed: Boolean = false,
    ): BatteryStepEvaluation {
        if (!isXiaomiFamily(manufacturer)) {
            return BatteryStepEvaluation(
                isGranted = ignoringBatteryOptimizations,
                nextStep = if (ignoringBatteryOptimizations) NextBatteryStep.COMPLETE else NextBatteryStep.OPEN_BATTERY_SAVER,
                shouldOfferConfirmation = false,
            )
        }
        val autostartState = classifyState(manufacturer, op10008Mode)
        val autostartOk = when (autostartState) {
            MiuiAutostartState.ALLOWED -> true
            MiuiAutostartState.DENIED -> false
            MiuiAutostartState.UNREADABLE -> autostartConfirmed
        }
        if (!autostartOk) {
            return BatteryStepEvaluation(
                isGranted = false,
                nextStep = NextBatteryStep.OPEN_MIUI_AUTOSTART,
                shouldOfferConfirmation = autostartState == MiuiAutostartState.UNREADABLE && !autostartConfirmed,
            )
        }
        val batteryOk = ignoringBatteryOptimizations || (batterySaverOpened && batterySaverConfirmed)
        return BatteryStepEvaluation(
            isGranted = batteryOk,
            nextStep = if (batteryOk) NextBatteryStep.COMPLETE else NextBatteryStep.OPEN_BATTERY_SAVER,
            shouldOfferConfirmation = !batteryOk && batterySaverOpened && !batterySaverConfirmed,
        )
    }

    fun isBatteryStepGranted(
        manufacturer: String?,
        ignoringBatteryOptimizations: Boolean,
        op10008Mode: Int?,
        autostartConfirmed: Boolean = false,
        batterySaverOpened: Boolean = false,
        batterySaverConfirmed: Boolean = false,
    ): Boolean = evaluateBatteryStep(
        manufacturer = manufacturer,
        ignoringBatteryOptimizations = ignoringBatteryOptimizations,
        op10008Mode = op10008Mode,
        autostartConfirmed = autostartConfirmed,
        batterySaverOpened = batterySaverOpened,
        batterySaverConfirmed = batterySaverConfirmed,
    ).isGranted

    fun nextStep(
        manufacturer: String?,
        ignoringBatteryOptimizations: Boolean,
        op10008Mode: Int?,
        autostartConfirmed: Boolean = false,
        batterySaverOpened: Boolean = false,
        batterySaverConfirmed: Boolean = false,
    ): NextBatteryStep = evaluateBatteryStep(
        manufacturer = manufacturer,
        ignoringBatteryOptimizations = ignoringBatteryOptimizations,
        op10008Mode = op10008Mode,
        autostartConfirmed = autostartConfirmed,
        batterySaverOpened = batterySaverOpened,
        batterySaverConfirmed = batterySaverConfirmed,
    ).nextStep

    fun shouldOfferConfirmation(
        manufacturer: String?,
        ignoringBatteryOptimizations: Boolean,
        op10008Mode: Int?,
        autostartConfirmed: Boolean,
        batterySaverOpened: Boolean,
        batterySaverConfirmed: Boolean,
    ): Boolean = evaluateBatteryStep(
        manufacturer = manufacturer,
        ignoringBatteryOptimizations = ignoringBatteryOptimizations,
        op10008Mode = op10008Mode,
        autostartConfirmed = autostartConfirmed,
        batterySaverOpened = batterySaverOpened,
        batterySaverConfirmed = batterySaverConfirmed,
    ).shouldOfferConfirmation

    fun isParentConfirmed(context: Context): Boolean =
        prefs(context).getBoolean(KEY_PARENT_CONFIRMED, false)

    fun hasBatterySaverBeenOpened(context: Context): Boolean =
        prefs(context).getBoolean(KEY_BATTERY_SAVER_OPENED, false)

    fun isBatterySaverConfirmed(context: Context): Boolean =
        prefs(context).getBoolean(KEY_BATTERY_SAVER_CONFIRMED, false)

    fun recordBatterySaverOpened(context: Context) {
        prefs(context).edit().putBoolean(KEY_BATTERY_SAVER_OPENED, true).apply()
    }

    /**
     * Records parent confirmation for whichever unreadable Xiaomi sub-step is currently pending:
     * - If `OP_AUTO_START` is `UNREADABLE` and unconfirmed, confirms Autostart first.
     * - Otherwise (Autostart already granted and `batterySaverOpened == true`), confirms MIUI's
     *   PowerKeeper "Battery saver -> No restrictions" sub-step.
     */
    fun confirmByParent(context: Context) {
        val op10008 = MiuiBackgroundPopupPolicy.checkOpMode(context, OP_AUTO_START)
        val state = classifyState(Build.MANUFACTURER, op10008)
        val editor = prefs(context).edit()
        if (state == MiuiAutostartState.UNREADABLE && !isParentConfirmed(context)) {
            editor.putBoolean(KEY_PARENT_CONFIRMED, true)
        } else if (isGranted(context) && hasBatterySaverBeenOpened(context)) {
            editor.putBoolean(KEY_BATTERY_SAVER_CONFIRMED, true)
        }
        editor.apply()
    }

    fun clearParentConfirmation(context: Context) {
        prefs(context).edit()
            .remove(KEY_PARENT_CONFIRMED)
            .remove(KEY_BATTERY_SAVER_OPENED)
            .remove(KEY_BATTERY_SAVER_CONFIRMED)
            .apply()
    }

    fun isGranted(context: Context): Boolean {
        if (!isXiaomiFamily(Build.MANUFACTURER)) return true
        val op10008 = MiuiBackgroundPopupPolicy.checkOpMode(context, OP_AUTO_START)
        return isAutostartAllowed(
            manufacturer = Build.MANUFACTURER,
            op10008Mode = op10008,
            parentConfirmed = isParentConfirmed(context),
        )
    }

    fun isFullBatteryStepGranted(context: Context, ignoringBatteryOptimizations: Boolean): Boolean {
        if (!isXiaomiFamily(Build.MANUFACTURER)) return ignoringBatteryOptimizations
        val op10008 = MiuiBackgroundPopupPolicy.checkOpMode(context, OP_AUTO_START)
        return isBatteryStepGranted(
            manufacturer = Build.MANUFACTURER,
            ignoringBatteryOptimizations = ignoringBatteryOptimizations,
            op10008Mode = op10008,
            autostartConfirmed = isParentConfirmed(context),
            batterySaverOpened = hasBatterySaverBeenOpened(context),
            batterySaverConfirmed = isBatterySaverConfirmed(context),
        )
    }

    fun nextStepForDevice(context: Context, ignoringBatteryOptimizations: Boolean): NextBatteryStep {
        val op10008 = if (isXiaomiFamily(Build.MANUFACTURER)) {
            MiuiBackgroundPopupPolicy.checkOpMode(context, OP_AUTO_START)
        } else {
            null
        }
        return nextStep(
            manufacturer = Build.MANUFACTURER,
            ignoringBatteryOptimizations = ignoringBatteryOptimizations,
            op10008Mode = op10008,
            autostartConfirmed = isParentConfirmed(context),
            batterySaverOpened = hasBatterySaverBeenOpened(context),
            batterySaverConfirmed = isBatterySaverConfirmed(context),
        )
    }

    fun needsParentConfirmation(context: Context): Boolean {
        if (!isXiaomiFamily(Build.MANUFACTURER)) return false
        val ignoringBattery = context.getSystemService(PowerManager::class.java)
            ?.isIgnoringBatteryOptimizations(context.packageName) ?: true
        val op10008 = MiuiBackgroundPopupPolicy.checkOpMode(context, OP_AUTO_START)
        return shouldOfferConfirmation(
            manufacturer = Build.MANUFACTURER,
            ignoringBatteryOptimizations = ignoringBattery,
            op10008Mode = op10008,
            autostartConfirmed = isParentConfirmed(context),
            batterySaverOpened = hasBatterySaverBeenOpened(context),
            batterySaverConfirmed = isBatterySaverConfirmed(context),
        )
    }

    /** Deep-link to MIUI's Autostart management screen, falling back to App info when absent. */
    fun autostartIntent(context: Context): Intent {
        val explicit = Intent().apply {
            setClassName(
                "com.miui.securitycenter",
                "com.miui.permcenter.autostart.AutoStartManagementActivity",
            )
            putExtra("extra_pkgname", context.packageName)
        }
        val canResolveExplicit = runCatching {
            context.packageManager.resolveActivity(explicit, 0) != null
        }.getOrDefault(false)
        if (canResolveExplicit) return explicit

        val actionIntent = Intent("miui.intent.action.OP_AUTO_START").apply {
            addCategory(Intent.CATEGORY_DEFAULT)
            putExtra("extra_pkgname", context.packageName)
        }
        val canResolveAction = runCatching {
            context.packageManager.resolveActivity(actionIntent, 0) != null
        }.getOrDefault(false)
        if (canResolveAction) return actionIntent

        val securityCenterLaunch = runCatching {
            context.packageManager.getLaunchIntentForPackage("com.miui.securitycenter")
        }.getOrNull()
        return securityCenterLaunch ?: RestrictedSettingsPolicy.appInfoIntent(context.packageName)
    }

    /**
     * Deep-link to MIUI PowerKeeper battery-saver configuration when resolvable on Xiaomi,
     * falling back to standard ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS.
     */
    fun batterySaverIntent(context: Context): Intent {
        val pkgUri = Uri.parse("package:" + context.packageName)
        if (isXiaomiFamily(Build.MANUFACTURER)) {
            val appLabel = runCatching {
                context.applicationInfo.loadLabel(context.packageManager).toString()
            }.getOrDefault(context.packageName)
            val powerKeeper = Intent(Settings.ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS, pkgUri).apply {
                setClassName("com.miui.powerkeeper", "com.miui.powerkeeper.ui.HiddenAppsConfigActivity")
                putExtra("package_name", context.packageName)
                putExtra("package_label", appLabel)
            }
            val canResolve = runCatching {
                context.packageManager.resolveActivity(powerKeeper, 0) != null
            }.getOrDefault(false)
            if (canResolve) return powerKeeper
        }
        return Intent(Settings.ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS, pkgUri)
    }

    private fun prefs(context: Context) =
        context.applicationContext.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
}
