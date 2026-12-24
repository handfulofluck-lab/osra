package com.familyshield.agent.setup

/**
 * First run only: after the parent switches a permission on in Android's Settings, OSRA Kids comes back to the
 * front by itself, so nobody has to find the way back from another app's list. This is the pure half: which
 * permissions are watched and for how long. [PairingActivity] polls the live grant while its screen is hidden.
 *
 * Why the return is allowed: Android refuses activity starts from the background, except for an app that has a
 * service bound by the system (the accessibility service, which is the first step) or that may display over
 * other apps. Where a phone refuses anyway, nothing happens and Back works as it always did.
 */
object SettingsReturnPolicy {

    const val POLL_MS = 400L

    /** After this the parent is doing something else; pulling OSRA to the front would be a surprise. */
    const val WATCH_MS = 120_000L

    /**
     * Only the steps that send the parent to a Settings page. Device admin and the web filter are system
     * sheets that close themselves. Battery stays out: Xiaomi's step has two switches and needs the parent to
     * finish both.
     */
    private val watched = setOf(
        OnboardingPolicy.Grant.ACCESSIBILITY,
        OnboardingPolicy.Grant.USAGE_ACCESS,
        OnboardingPolicy.Grant.OVERLAY,
        OnboardingPolicy.Grant.LOCATION,
        OnboardingPolicy.Grant.NOTIFICATION_LISTENER,
    )

    /** Never once the phone is paired: a later visit to Settings starts from parent settings, behind the PIN. */
    fun shouldWatch(grant: OnboardingPolicy.Grant, paired: Boolean, alreadyGranted: Boolean): Boolean =
        !paired && !alreadyGranted && grant in watched

    /**
     * Android 10 and later can open "Usage access" at one app (`package:` address) instead of the list of all
     * apps. Not used on Xiaomi phones, which are known to close such pages at once (#1578), nor in builds that
     * play the animated guide, because that guide shows the list. After one visit without the grant the next
     * tap opens the list, so a phone that ignores the direct page never traps the parent.
     */
    fun opensUsageAccessDirectly(
        sdkInt: Int,
        manufacturer: String?,
        brand: String?,
        guideEnabled: Boolean,
        directTriedBefore: Boolean,
    ): Boolean =
        sdkInt >= 29 &&
            !guideEnabled &&
            !directTriedBefore &&
            !MiuiBackgroundPopupPolicy.isXiaomiFamily(manufacturer) &&
            !MiuiBackgroundPopupPolicy.isXiaomiFamily(brand)
}
