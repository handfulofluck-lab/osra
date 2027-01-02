package com.familyshield.agent.setup

import android.accessibilityservice.AccessibilityServiceInfo
import android.content.Context
import android.os.Build
import android.provider.Settings
import android.view.accessibility.AccessibilityManager
import com.familyshield.agent.receivers.AccessibilityOffPolicy
import com.familyshield.agent.security.AccessibilityServiceListPolicy
import com.familyshield.agent.services.AccessibilityMonitorService

/**
 * #1359: Explicit three-state model separating an actually disabled accessibility service from
 * MIUI's "enabled in Settings, but not bound" state (`AutoStartManagerService: MIUILOG- Reject
 * RestartService ... AccessibilityMonitorService`).
 */
enum class AccessibilityBindingState {
    /** Listed as enabled in `Settings.Secure` AND actively bound (`getEnabledAccessibilityServiceList()` + running). */
    ENABLED_AND_BOUND,

    /**
     * Listed as enabled in `Settings.Secure`, but NOT bound (absent from `getEnabledAccessibilityServiceList()`, not
     * running, or the main accessibility switch reads "0" while the service starts again).
     */
    ENABLED_BUT_NOT_BOUND,

    /** Switched off in `Settings.Secure`: our component is no longer in the list of enabled services. */
    DISABLED,
}

/**
 * #1359: Next recovery screen for an accessibility grant/tamper recovery action.
 * On MIUI in [AccessibilityBindingState.ENABLED_BUT_NOT_BOUND] while Autostart is off, opening
 * Accessibility Settings cannot change the outcome until Autostart is enabled first.
 */
enum class AccessibilityRecoveryAction {
    OPEN_MIUI_AUTOSTART,
    OPEN_ACCESSIBILITY_SETTINGS,
}

/**
 * Pure JVM-testable policy + Android runtime façade for #1359:
 * 1. Detects [AccessibilityBindingState.ENABLED_BUT_NOT_BOUND] whenever the service is listed in
 *    `Settings.Secure.ENABLED_ACCESSIBILITY_SERVICES` (with global switch on) yet missing from
 *    `AccessibilityManager.getEnabledAccessibilityServiceList()` or not running in-process.
 * 2. Routes recovery actions to MIUI Autostart FIRST when Xiaomi + `ENABLED_BUT_NOT_BOUND` +
 *    Autostart not yet granted, then to Accessibility Settings once Autostart is allowed.
 * 3. Adds zero new user-facing copy (acceptance #4: waits on Bureau action label).
 */
object MiuiAccessibilityRecoveryPolicy {

    const val ACCESSIBILITY_STATE_ENABLED_BUT_NOT_BOUND: String = "enabled_but_not_bound"
    const val RECOVERY_ROUTE_AUTOSTART_THEN_ACCESSIBILITY: String = "autostart_then_accessibility"
    const val RECOVERY_ROUTE_ACCESSIBILITY: String = "accessibility"

    /** Pure classifier (JVM-tested). */
    fun classifyBindingState(
        accessibilityEnabled: String?,
        enabledServicesSetting: String?,
        boundServiceIds: Collection<String>?,
        packageName: String,
        serviceClassName: String,
        isServiceRunning: Boolean,
    ): AccessibilityBindingState {
        val component = "$packageName/$serviceClassName"
        if (!AccessibilityOffPolicy.isServiceEnabled(enabledServicesSetting, component)) {
            return AccessibilityBindingState.DISABLED
        }
        // Android sets the main switch itself: it reads "0" for the moment in which no accessibility service runs,
        // so also while ours is only starting again. Switching OSRA off takes it out of the list. Still listed with
        // the main switch at "0" therefore gets the short second look like any other unbound service, not an alert at once.
        if (accessibilityEnabled != "1") return AccessibilityBindingState.ENABLED_BUT_NOT_BOUND
        val inBoundList = isComponentInBoundList(boundServiceIds, packageName, serviceClassName)
        val bound = if (boundServiceIds != null) {
            inBoundList && isServiceRunning
        } else {
            isServiceRunning
        }
        return if (bound) {
            AccessibilityBindingState.ENABLED_AND_BOUND
        } else {
            AccessibilityBindingState.ENABLED_BUT_NOT_BOUND
        }
    }

    /** True when [boundServiceIds] contains our accessibility service (full or short `pkg/.Class` form). */
    fun isComponentInBoundList(
        boundServiceIds: Collection<String>?,
        packageName: String,
        serviceClassName: String,
    ): Boolean {
        if (boundServiceIds == null) return false
        return boundServiceIds.any { id ->
            AccessibilityServiceListPolicy.isEnabled(id, packageName, serviceClassName)
        }
    }

    /**
     * Pure recovery router (JVM-tested):
     * - Xiaomi/Redmi/POCO + [AccessibilityBindingState.ENABLED_BUT_NOT_BOUND] + `!autostartAllowed`
     *   -> [AccessibilityRecoveryAction.OPEN_MIUI_AUTOSTART] FIRST.
     * - Once Autostart is allowed (or non-Xiaomi, or simply [AccessibilityBindingState.DISABLED])
     *   -> [AccessibilityRecoveryAction.OPEN_ACCESSIBILITY_SETTINGS].
     */
    fun nextRecoveryAction(
        manufacturer: String?,
        bindingState: AccessibilityBindingState,
        autostartAllowed: Boolean,
    ): AccessibilityRecoveryAction =
        if (
            MiuiAutostartPolicy.isXiaomiFamily(manufacturer) &&
            bindingState == AccessibilityBindingState.ENABLED_BUT_NOT_BOUND &&
            !autostartAllowed
        ) {
            AccessibilityRecoveryAction.OPEN_MIUI_AUTOSTART
        } else {
            AccessibilityRecoveryAction.OPEN_ACCESSIBILITY_SETTINGS
        }

    /** Structured recovery-route metadata attached to the existing tamper alert. */
    fun recoveryRouteForAlert(
        manufacturer: String?,
        bindingState: AccessibilityBindingState,
        autostartAllowed: Boolean,
    ): String = when (nextRecoveryAction(manufacturer, bindingState, autostartAllowed)) {
        AccessibilityRecoveryAction.OPEN_MIUI_AUTOSTART -> RECOVERY_ROUTE_AUTOSTART_THEN_ACCESSIBILITY
        AccessibilityRecoveryAction.OPEN_ACCESSIBILITY_SETTINGS -> RECOVERY_ROUTE_ACCESSIBILITY
    }

    /** Pure edge check: fires the existing accessibility tamper alert on transition out of [AccessibilityBindingState.ENABLED_AND_BOUND]. */
    fun shouldAlertOnBindingState(
        wasEffectivelyEnabled: Boolean?,
        bindingState: AccessibilityBindingState,
    ): Boolean = AccessibilityOffPolicy.shouldAlertOnObservation(
        wasEnabled = wasEffectivelyEnabled,
        isEnabledNow = bindingState == AccessibilityBindingState.ENABLED_AND_BOUND,
    )

    /** Reads `AccessibilityManager.getEnabledAccessibilityServiceList(FEEDBACK_ALL_MASK)` ids, or `null` if unavailable. */
    fun boundServiceIds(context: Context): List<String>? = runCatching {
        val manager = context.getSystemService(AccessibilityManager::class.java) ?: return null
        manager.getEnabledAccessibilityServiceList(AccessibilityServiceInfo.FEEDBACK_ALL_MASK)
            .mapNotNull { info -> info.id?.takeIf { it.isNotBlank() } }
    }.getOrNull()

    /** True when `AccessibilityManager.getEnabledAccessibilityServiceList()` contains our service (or manager unavailable). */
    fun isListedInEnabledServiceList(context: Context): Boolean {
        val boundIds = boundServiceIds(context) ?: return true
        return isComponentInBoundList(
            boundServiceIds = boundIds,
            packageName = context.packageName,
            serviceClassName = AccessibilityMonitorService::class.java.name,
        )
    }

    /** True when our service is both running in-process AND present in `getEnabledAccessibilityServiceList()`. */
    fun isBound(context: Context): Boolean =
        AccessibilityMonitorService.isRunning && isListedInEnabledServiceList(context)

    fun readBindingState(context: Context): AccessibilityBindingState {
        val resolver = context.contentResolver
        return classifyBindingState(
            accessibilityEnabled = Settings.Secure.getString(resolver, Settings.Secure.ACCESSIBILITY_ENABLED),
            enabledServicesSetting = Settings.Secure.getString(resolver, Settings.Secure.ENABLED_ACCESSIBILITY_SERVICES),
            boundServiceIds = boundServiceIds(context),
            packageName = context.packageName,
            serviceClassName = AccessibilityMonitorService::class.java.name,
            isServiceRunning = AccessibilityMonitorService.isRunning,
        )
    }

    fun nextRecoveryActionForDevice(context: Context): AccessibilityRecoveryAction =
        nextRecoveryAction(
            manufacturer = Build.MANUFACTURER,
            bindingState = readBindingState(context),
            autostartAllowed = MiuiAutostartPolicy.isGranted(context),
        )

    fun recoveryRouteForDevice(context: Context, bindingState: AccessibilityBindingState): String =
        recoveryRouteForAlert(
            manufacturer = Build.MANUFACTURER,
            bindingState = bindingState,
            autostartAllowed = MiuiAutostartPolicy.isGranted(context),
        )

    /**
     * When a Xiaomi ROM cannot report `OP_AUTO_START` (`UNREADABLE`) while Accessibility is
     * `ENABLED_BUT_NOT_BOUND`, reuse the existing `miui_autostart_confirm_button` so the parent
     * can advance from Autostart to Accessibility without adding any new copy.
     */
    fun needsUnreadableAutostartConfirm(context: Context): Boolean {
        if (!MiuiAutostartPolicy.isXiaomiFamily(Build.MANUFACTURER)) return false
        if (readBindingState(context) != AccessibilityBindingState.ENABLED_BUT_NOT_BOUND) return false
        val op10008 = MiuiBackgroundPopupPolicy.checkOpMode(context, MiuiAutostartPolicy.OP_AUTO_START)
        return MiuiAutostartPolicy.classifyState(Build.MANUFACTURER, op10008) == MiuiAutostartState.UNREADABLE &&
            !MiuiAutostartPolicy.isParentConfirmed(context)
    }
}
