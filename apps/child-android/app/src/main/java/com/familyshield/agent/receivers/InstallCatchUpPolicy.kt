package com.familyshield.agent.receivers

/**
 * #1066 part A — the catch-up half of the install alert. The broadcast receiver only hears an
 * install while the process is alive; MIUI and background-restricted devices drop it, so an app
 * installed while the agent was down never alerted. The API's own change feed closes that: every
 * telemetry tick asks `PackageManager.getChangedPackages(<last sequence>)` and decides from the
 * package facts, not from a broadcast that may never arrive.
 *
 * Kept Android-free (like [InstallAlertPolicy]) so the seed, the throttle and the "is this really
 * an install" decision are unit rows rather than a device test.
 */
object InstallCatchUpPolicy {

    /**
     * Whether a package from the change feed should raise an `install_request` alert.
     *
     * [lastScanAtMs] is when this agent last consumed the feed; **null means the first run after
     * pairing**, which seeds the feed and alerts for nothing — otherwise every app already on the
     * phone would page the parent on the first tick. [firstInstallMs] is the package's own
     * `firstInstallTime`, so an *update* of an app installed before the last scan is not an install,
     * and neither is a reinstall already covered by the 24 h throttle.
     */
    fun shouldAlert(
        packageId: String,
        firstInstallMs: Long,
        lastScanAtMs: Long?,
        selfPackage: String,
        lastAlertAtMs: Long?,
        nowMs: Long,
    ): Boolean {
        if (packageId.isBlank()) return false
        if (packageId == selfPackage) return false
        val lastScan = lastScanAtMs ?: return false // first run: seed only
        if (firstInstallMs < lastScan) return false // installed before we started watching
        if (!InstallAlertPolicy.shouldAlert(packageId, replacing = false, selfPackage = selfPackage, lastAlertAtMs = lastAlertAtMs, nowMs = nowMs)) {
            return false
        }
        return true
    }

    /**
     * #1638 (Codex, retry case): the cursor may advance only when every alert this tick needed was
     * delivered. Advancing past a failed POST means the feed never reports that package again.
     */
    fun cursorMayAdvance(delivered: List<Boolean>): Boolean = delivered.all { it }

    /**
     * The sequence to persist after consuming the feed.
     *
     * Keeps [previous] when the feed reported nothing, so a quiet tick cannot rewind the cursor and
     * re-scan old events. A **lower** reported sequence is adopted rather than ignored: the platform's
     * counter is not documented as boot-stable, and a stored high cursor would otherwise suppress every
     * install after a reboot until the counter caught up. The seed rule still protects the parent —
     * packages predating [lastScanAt] are never alerted, whatever the sequence does.
     */
    fun nextSequence(previous: Long?, reported: Long?): Long? {
        if (reported == null) return previous
        val prev = previous ?: return reported
        return if (reported < prev) reported else maxOf(reported, prev)
    }
}
