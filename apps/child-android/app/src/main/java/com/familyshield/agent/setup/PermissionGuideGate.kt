package com.familyshield.agent.setup

import android.content.Context

/**
 * Animated permission guides (Full staging builds only, Karim 4 Dec 2026). Decides whether the short
 * "how to do it on this phone" animation plays before a permission screen opens.
 *
 * The guide is an extra, never a gate: whatever it returns, the caller opens the permission screen
 * exactly as before (#1208 order, checks and required/recommended logic are untouched).
 */
object PermissionGuideGate {
    /** Lives in the Full flavour only; the Play build has no such activity, so it never resolves there. */
    const val ACTIVITY_CLASS = "com.familyshield.agent.setup.PermissionGuideActivity"
    const val EXTRA_GRANT = "grant"
    const val EXTRA_SUBSTEP = "substep"
    const val SUBSTEP_OVERLAY_PART2 = "overlay_part2"

    /** Grants the guide page has an animation for in every pack. INSTALL_UPDATES has none. */
    val SUPPORTED: Set<String> = setOf(
        "ACCESSIBILITY", "USAGE_ACCESS", "OVERLAY", "DEVICE_ADMIN", "WEB_FILTER", "LOCATION",
        "PRIVATE_DNS", "BATTERY", "USB_DEBUGGING", "NOTIFICATION_LISTENER",
    )

    /** The page covers Android 13 (API 33) and newer; older phones keep today's text flow. */
    const val MIN_SDK = 33

    private const val PREFS = "permission_guide"

    /** Pure decision, unit-tested: plays automatically once per grant (or substep), only where a guide exists. */
    fun shouldShow(enabled: Boolean, sdk: Int, grant: String, alreadyShown: Boolean): Boolean =
        enabled && sdk >= MIN_SDK && grant in SUPPORTED && !alreadyShown

    /**
     * #1540: Resolves the optional guide substep when an OEM requires a second settings page after
     * part 1 is already granted (e.g. MIUI "Other permissions" after AOSP `canDrawOverlays`).
     */
    fun guideSubstep(grant: String, overlayPhase: OverlayStepPhase): String? =
        if (grant == OnboardingPolicy.Grant.OVERLAY.name && overlayPhase == OverlayStepPhase.OEM_BACKGROUND_POPUP_PART2) {
            SUBSTEP_OVERLAY_PART2
        } else {
            null
        }

    /** Stable SharedPreferences key suffix so part 1 and part 2 guides are tracked independently. */
    fun prefKey(grant: String, substep: String? = null): String =
        if (substep.isNullOrBlank()) grant else "${grant}_${substep.trim()}"

    /**
     * Which grant to open once the guide closes: the grant the guide echoed back, else the one the
     * caller saved before launching (Back press, recreation). Every guide outcome opens Settings once.
     */
    fun grantAfterGuide(resultGrant: String?, pendingGrant: String?): String? =
        resultGrant?.takeIf { it.isNotBlank() } ?: pendingGrant?.takeIf { it.isNotBlank() }

    fun alreadyShown(context: Context, grant: String, substep: String? = null): Boolean =
        context.getSharedPreferences(PREFS, Context.MODE_PRIVATE).getBoolean("shown_${prefKey(grant, substep)}", false)

    fun markShown(context: Context, grant: String, substep: String? = null) {
        context.getSharedPreferences(PREFS, Context.MODE_PRIVATE).edit().putBoolean("shown_${prefKey(grant, substep)}", true).apply()
    }
}
