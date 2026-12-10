package com.familyshield.agent.telemetry

/**
 * #1066 part B — "new app used for the first time".
 *
 * The agent already records every foreground transition ([UsageReporter.recordForeground]) and
 * already reads the package list, so first use needs no new permission and no new service. The
 * decision is which foreground transitions are *news*: the first time a package we have never seen
 * is in front raises one alert, and never again for that package.
 *
 * "Never seen" is seeded, not inferred. At pairing the agent reports the installed inventory, and
 * every package in it counts as seen — otherwise the first tick after setup would page the parent
 * about the launcher, Settings and every app the child already had.
 *
 * Kept Android-free so the seed, the "once, ever" rule and the self/blank guards are unit rows.
 */
object AppFirstUsedPolicy {

    /** What to do with one foreground transition. */
    enum class FirstUseAction { ALERT, REMEMBER_SILENTLY, IGNORE }

    /**
     * Decides one foreground transition.
     *
     * [seeded] is false until the install inventory has been recorded. Until then nothing alerts
     * **and nothing is remembered**: treating an app seen before the seed as already-known would
     * silence a genuinely new app for good, and alerting before the seed pages the parent about the
     * apps that came with the phone.
     *
     * [alreadySeen] is true for a package in the persisted seen set. The caller adds the package only
     * after the alert was accepted, so a failed POST is retried on the next foreground instead of
     * being lost — the server-side [dedupeKey] keeps a retried observation to one row.
     */
    fun decide(
        packageId: String,
        selfPackage: String,
        seeded: Boolean,
        alreadySeen: Boolean,
    ): FirstUseAction {
        if (packageId.isBlank()) return FirstUseAction.IGNORE
        if (packageId == selfPackage) return FirstUseAction.IGNORE
        if (!seeded) return FirstUseAction.IGNORE
        return if (alreadySeen) FirstUseAction.IGNORE else FirstUseAction.ALERT
    }

    /**
     * The packages a seed must mark as seen: everything installed at that moment.
     *
     * Blank ids and our own package are dropped for the same reason [decide] drops them — a stored
     * blank is a key nobody can ever match, and our own overlay is not the child's use of an app.
     */
    fun seedSet(installed: Collection<String>, selfPackage: String): Set<String> =
        installed.filter { it.isNotBlank() && it != selfPackage }.toSet()

    /**
     * One alert per package, ever — so the key is the package, not the moment.
     *
     * A retried POST and a reinstall both land on the same row: the issue asks for one alert per
     * app, and a reinstall is not a new app to the parent who already decided about it.
     */
    fun dedupeKey(packageId: String): String = "first-used:$packageId"
}
