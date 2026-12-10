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
     * What one call to the platform change feed returned.
     *
     * The distinction that matters is **failed** versus **empty**: a read that threw says nothing
     * about what changed, while a successful null result says nothing changed. Collapsing the two
     * advances the watermark past installs that happened during the failure and loses them silently.
     */
    sealed interface FeedRead {
        /** The read threw. The window between the last scan and now is unknown. */
        data object Failed : FeedRead

        /** The read succeeded and reported no changes; [sequence] is the feed's new position, if any. */
        data class Empty(val sequence: Long? = null) : FeedRead

        /** The read succeeded and listed at least one changed package. */
        data class Changed(val sequence: Long) : FeedRead
    }

    /** What a finished tick is allowed to persist. */
    enum class TickOutcome { ADVANCE, HOLD }

    /**
     * #1638 / osra-security#136 (Codex): what the package-metadata read told us about a candidate.
     *
     * The feed and the package table are two different reads, and [PRESENT] is the only one that can
     * raise an alert. The distinction between the other two decides whether the tick may finish:
     * a package that is genuinely gone is **done** — the feed's report is stale and there is nothing
     * to alert — while a read that failed for any other reason is **retryable**, because the package
     * may well be installed and the cursor must not pass it.
     */
    enum class FactsRead { PRESENT, ABSENT, RETRYABLE }

    /** Whether a candidate whose metadata read was [read] counts as handled for the tick. */
    fun countsAsDelivered(read: FactsRead): Boolean = read != FactsRead.RETRYABLE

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
     * #1638 (Codex, retry and read-failure cases): the watermark may move only when the read
     * succeeded **and** every alert this tick needed was delivered.
     *
     * A failed read leaves the window unknown, so holding is the only safe answer — advancing would
     * make `lastScanAt` a lie and the next tick would skip everything installed in the gap. A failed
     * POST holds too: the feed would otherwise never report that package again.
     */
    fun tickOutcome(read: FeedRead, delivered: List<Boolean>): TickOutcome {
        if (read is FeedRead.Failed) return TickOutcome.HOLD
        return if (delivered.all { it }) TickOutcome.ADVANCE else TickOutcome.HOLD
    }

    /**
     * The sequence to hand to `getChangedPackages` for this tick.
     *
     * The platform's counter is **boot-scoped**: it resets on every boot, and a query with a stored
     * high cursor after a reboot returns null, which is indistinguishable from "nothing changed" —
     * every install would then go unalerted until the counter caught up. So when the boot identity is
     * unknown or has changed, query from 0, which returns everything changed since boot; the seed rule
     * in [shouldAlert] keeps the apps that predate the last scan quiet.
     */
    fun cursorForQuery(previousSequence: Long?, previousBoot: Int?, currentBoot: Int?): Int {
        if (previousSequence == null) return 0
        if (previousBoot == null || currentBoot == null) return 0
        if (previousBoot != currentBoot) return 0
        return previousSequence.coerceIn(0L, Int.MAX_VALUE.toLong()).toInt()
    }

    /**
     * Whether the stored sequence belongs to a different boot and must be discarded, not carried.
     *
     * This is the half of the reboot case that [cursorForQuery] cannot fix on its own: after a reboot
     * the feed legitimately answers null ("nothing changed since boot"), and keeping the stale
     * sequence next to the new boot would make every later tick query the old counter and receive
     * null again — permanently. A reset writes the feed's own answer instead.
     */
    fun sequenceIsStale(previousSequence: Long?, previousBoot: Int?, currentBoot: Int?): Boolean {
        if (previousSequence == null) return false
        if (previousBoot == null || currentBoot == null) return true
        return previousBoot != currentBoot
    }

    /**
     * The sequence to persist after consuming the feed.
     *
     * Keeps [previous] when the feed reported nothing, so a quiet tick cannot rewind the cursor and
     * re-scan old events. A **lower** reported sequence is adopted rather than ignored, because a
     * counter reset inside the same boot is still a reset. When [reset] is set the old sequence is
     * dropped entirely: the feed's answer, or 0, replaces it.
     */
    fun nextSequence(previous: Long?, reported: Long?, reset: Boolean = false): Long? {
        if (reset) return reported ?: 0L
        if (reported == null) return previous
        val prev = previous ?: return reported
        return if (reported < prev) reported else maxOf(reported, prev)
    }
}
