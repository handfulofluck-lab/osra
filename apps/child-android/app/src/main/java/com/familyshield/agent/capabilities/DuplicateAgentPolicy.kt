package com.familyshield.agent.capabilities

/**
 * ADR-0039 D1: detects when another OSRA Kids edition is installed on the same Android phone.
 *
 * Pure and Android-free: [DuplicateAgentDetector] wraps `PackageManager` and hands each lookup
 * result here, so every edge case (all six ordered sibling pairs, self-only, spoofed prefixes,
 * read failures, and the paired/PIN-only uninstall guard) is pinned in JVM unit tests.
 */
object DuplicateAgentPolicy {

    /** Closed exact-match set of OSRA Kids Android application IDs (never a prefix match). */
    val KNOWN_PACKAGES: List<String> = listOf(
        "com.osratech.child",
        "com.osratech.osrakids",
        "com.osratech.child.full",
    )

    enum class LookupResult {
        INSTALLED,
        NOT_FOUND,
        ERROR,
    }

    sealed class DetectionResult {
        data class Installed(val siblingPackage: String) : DetectionResult()
        object NotInstalled : DetectionResult()
        object Unknown : DetectionResult()
    }

    /** Sibling OSRA Kids package IDs that are not [ownPackage]. */
    fun siblingPackages(ownPackage: String): List<String> =
        KNOWN_PACKAGES.filter { it != ownPackage }

    /**
     * Evaluates whether another OSRA Kids package is installed alongside [ownPackage].
     *
     * - If any sibling lookup returns [LookupResult.INSTALLED], returns [DetectionResult.Installed]
     *   with the first installed sibling in [KNOWN_PACKAGES] order.
     * - If no sibling is confirmed installed and any lookup returned [LookupResult.ERROR], returns
     *   [DetectionResult.Unknown] so the caller omits `duplicateAgent` from the report and shows
     *   neither "all fine" nor a warning.
     * - Otherwise returns [DetectionResult.NotInstalled].
     */
    fun detect(ownPackage: String, lookup: (String) -> LookupResult): DetectionResult {
        var sawError = false
        for (candidate in siblingPackages(ownPackage)) {
            when (lookup(candidate)) {
                LookupResult.INSTALLED -> return DetectionResult.Installed(candidate)
                LookupResult.NOT_FOUND -> Unit
                LookupResult.ERROR -> sawError = true
            }
        }
        return if (sawError) DetectionResult.Unknown else DetectionResult.NotInstalled
    }

    /**
     * Value for `capabilities.duplicateAgent`.
     *
     * [DetectionResult.Unknown] maps to `null` so the key is omitted from the wire report instead
     * of claiming `false` ("all fine") or `true` (a false warning).
     */
    fun wireValue(result: DetectionResult): Boolean? = when (result) {
        is DetectionResult.Installed -> true
        DetectionResult.NotInstalled -> false
        DetectionResult.Unknown -> null
    }

    /**
     * Whether to show the calm, button-free notice during unpaired onboarding.
     * Never shown when paired, when no sibling is present, or when the check failed ([DetectionResult.Unknown]).
     */
    fun showUnpairedNotice(result: DetectionResult, selfPaired: Boolean): Boolean =
        !selfPaired && result is DetectionResult.Installed

    /**
     * How the PIN-gated Parent Settings button hands off to the other OSRA Kids app.
     *
     * Android disables Uninstall on App Info while an app holds active Device Admin, so the button
     * launches the other app directly (where the parent uses Parent settings → Remove protection →
     * Uninstall) and falls back to Android's App Info page only when the other app has no launch
     * intent. Never reads `DevicePolicyManager.activeAdmins`.
     */
    enum class SiblingOpenRoute {
        LAUNCH_OTHER_APP,
        APP_INFO_FALLBACK,
    }

    fun openRoute(hasLaunchIntent: Boolean): SiblingOpenRoute =
        if (hasLaunchIntent) SiblingOpenRoute.LAUNCH_OTHER_APP else SiblingOpenRoute.APP_INFO_FALLBACK

    /**
     * Package ID that the PIN-gated Parent Settings action may open, or `null` when no action may
     * be offered.
     *
     * Guards:
     * - Never offered while this app is unpaired (`!selfPaired`).
     * - Never targets [ownPackage] (self-uninstall stays behind Remove protection).
     * - Never targets any package outside [KNOWN_PACKAGES].
     * - Never offered on [DetectionResult.NotInstalled] or [DetectionResult.Unknown].
     */
    fun uninstallTarget(
        ownPackage: String,
        result: DetectionResult,
        selfPaired: Boolean,
    ): String? {
        if (!selfPaired) return null
        val installed = result as? DetectionResult.Installed ?: return null
        if (installed.siblingPackage == ownPackage) return null
        if (installed.siblingPackage !in KNOWN_PACKAGES) return null
        return installed.siblingPackage
    }
}
