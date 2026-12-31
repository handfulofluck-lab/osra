package com.familyshield.agent.telemetry

/**
 * #1066 E — which app label may be shown to the parent.
 *
 * Both app alerts carry an app name that the Parent renders inside a sentence, and the Bureau's rule
 * (`#1066`, 10 Dec) is that `{app}` is the app's *label*, with the NoName sentence used when it is missing
 * — **never the package id**. Two real paths produce a package id in that position:
 *
 * - `PackageManager.getApplicationLabel` returns the package id for an APK that declares no `android:label`;
 * - a lookup that throws used to fall back to the package id on both producers.
 *
 * Neon's verification (`adcfca98`, finding 2) found both. Keeping the decision here, Android-free, means the
 * rule is unit-tested once and both producers cannot drift apart on it.
 */
object AppLabelPolicy {

    /** The label to send, or null when there is nothing worth showing (the NoName path). */
    fun labelOrNull(raw: String?, packageId: String): String? {
        val label = raw?.trim().orEmpty()
        if (label.isEmpty()) return null
        if (packageId.isNotBlank() && label.equals(packageId, ignoreCase = true)) return null
        return label
    }
}
