package com.familyshield.agent.setup

/**
 * What the phone remembers about the "battery not held" episode in progress.
 *
 * @param noticeShown whether the child-phone notice was already shown for this episode.
 * @param startedAtMs the instant that names the episode and keys the parent alert, or `null` when the notice was
 * shown by a build that did not record one (#1673 and #1723).
 * @param alertDelivered whether the server has accepted the parent alert for this episode.
 */
data class BatteryEpisode(
    val noticeShown: Boolean = false,
    val startedAtMs: Long? = null,
    val alertDelivered: Boolean = false,
)

/**
 * Everything [BatteryEpisodeRunner] reads or changes. Any read may throw or return `null`: both mean "unknown",
 * except [postedAlertInstant], where `null` means "none remembered" and only an exception means "unknown".
 * Kept free of Android types so the whole flow, not only the decision, runs in a JVM test.
 */
interface BatteryEpisodeIo {
    fun exemptNow(): Boolean?
    fun powerKeeperAttested(): Boolean?

    /** #1636: Xiaomi's Autostart could be read and is allowed. Denied and unreadable are both `false`. */
    fun autostartAllowed(): Boolean

    /** When the app was last updated, or `null` if it never was. Throws when that cannot be read. */
    fun lastUpdateAtMs(): Long?
    suspend fun paired(): Boolean?
    suspend fun setupComplete(): Boolean?

    suspend fun observedExemptBefore(): Boolean?
    suspend fun dropLogged(): Boolean?
    suspend fun recordHeld()
    suspend fun markDropLogged()

    suspend fun episode(): BatteryEpisode?

    /** Saves "shown", the instant and "not delivered" in one write. */
    suspend fun beginEpisode(startedAtMs: Long)

    /** Gives an instant to an episode whose notice an older build showed without recording one. */
    suspend fun adoptEpisode(startedAtMs: Long, alertDelivered: Boolean)
    suspend fun clearEpisode()

    /** The instant of a battery alert this pairing already posted, if the phone still remembers one. */
    suspend fun postedAlertInstant(): Long?

    fun showNotice()
    fun cancelNotice()

    /** Queues the parent alert keyed by [startedAtMs]. Safe to repeat: one instant is one alert. */
    fun sendParentAlert(startedAtMs: Long)
    fun log(line: String)
}

/**
 * Whether the phone is paired, or `null` while that can't be told: the stores can't be read right now, or a pairing
 * is being saved. "Not paired" here would let a sample with an unreadable input change what the phone remembers.
 */
internal fun PairingDecision.pairedOrUnknown(): Boolean? = when (state) {
    PairingLifecycleState.PAIRED -> canSignAndUpload
    PairingLifecycleState.UNPAIRED, PairingLifecycleState.PAIRING_REQUIRED -> false
    PairingLifecycleState.UNCLASSIFIED,
    PairingLifecycleState.TEMPORARILY_UNAVAILABLE,
    PairingLifecycleState.TRANSITION_IN_PROGRESS,
    -> null
}

/**
 * #1636: one evaluation of the battery exemption, from the reads to the child notice and the parent alert.
 *
 * The notice is shown once per episode. The parent alert is *delivered* once per episode: it is queued with the
 * notice, and every later sample of the same episode queues it again under the same key until the server has
 * accepted it. Queuing it only once lost it for the whole episode when the process was killed between the saved
 * flag and the queue, or when the worker gave up on repeated server errors. An unexempted Xiaomi phone is where a
 * kill at that moment is most likely.
 */
class BatteryEpisodeRunner(private val io: BatteryEpisodeIo, private val nowMs: () -> Long) {

    suspend fun run(reason: String): BatteryExemptionVerdict {
        // Every read is nullable on purpose: an unreadable input is unknown, never `false` (Codex, #1639).
        val exemptRead = runCatching { io.exemptNow() }.getOrNull()
        // An "exempt" read that cannot be believed yet is unknown: it records, withdraws and re-arms nothing.
        val unsettled = exemptRead == true && !runCatching {
            BatteryExemptionWatch.heldReadCounts(
                regularHealthSample = reason == BatteryExemptionWatchdog.REASON_HEALTH_SAMPLE,
                lastUpdateAtMs = io.lastUpdateAtMs(),
                nowMs = nowMs(),
            )
        }.getOrDefault(false)
        val exemptNow = if (unsettled) null else exemptRead
        val observedBefore = runCatching { io.observedExemptBefore() }.getOrNull()
        val logged = runCatching { io.dropLogged() }.getOrNull()
        val attested = runCatching { io.powerKeeperAttested() }.getOrNull()
        // Not "unknown": without a clear "allowed" the older rule applies and a drop is told.
        val autostartAllowed = runCatching { io.autostartAllowed() }.getOrDefault(false)

        val episode = runCatching { io.episode() }.getOrNull()
        val paired = runCatching { io.paired() }.getOrNull()
        val setupComplete = runCatching { io.setupComplete() }.getOrNull()

        // All reads come before the first change. With any one missing, this sample changes and says nothing at
        // all, and the next good sample continues from the same state, with the same alert key.
        if (exemptNow == null || observedBefore == null || logged == null || attested == null ||
            episode == null || paired == null || setupComplete == null
        ) {
            val note = if (unsettled) " exempt_read=unsettled" else ""
            io.log(BatteryExemptionWatch.logLine(BatteryExemptionVerdict.UNKNOWN, reason) + note)
            return BatteryExemptionVerdict.UNKNOWN
        }

        val alertOwed = BatteryExemptionWatch.parentAlertOutstanding(
            observedExemptBefore = observedBefore,
            androidExemptNow = exemptNow,
            episode = episode,
            paired = paired,
            setupComplete = setupComplete,
            powerKeeperAttested = attested,
            autostartAllowed = autostartAllowed,
        )
        // The last read, needed only for an owed alert without an instant. A failed lookup is unknown like any
        // other input; a lookup that finds nothing is a real answer.
        val postedByOlderBuild = if (alertOwed && episode.startedAtMs == null) {
            runCatching { io.postedAlertInstant() }.getOrElse {
                io.log(BatteryExemptionWatch.logLine(BatteryExemptionVerdict.UNKNOWN, reason))
                return BatteryExemptionVerdict.UNKNOWN
            }
        } else {
            null
        }

        val verdict = BatteryExemptionWatch.evaluate(observedBefore, exemptNow, logged, attested, autostartAllowed)
        if (BatteryExemptionWatch.authorizesWrites(verdict)) runCatching { io.recordHeld() }
        if (BatteryExemptionWatch.marksDropLogged(verdict)) runCatching { io.markDropLogged() }
        io.log(BatteryExemptionWatch.logLine(verdict, reason))

        val action = BatteryExemptionWatch.noticeAction(
            observedExemptBefore = observedBefore,
            androidExemptNow = exemptNow,
            noticeShown = episode.noticeShown,
            paired = paired,
            setupComplete = setupComplete,
            powerKeeperAttested = attested,
            autostartAllowed = autostartAllowed,
        )
        when (action) {
            BatteryNoticeAction.SHOW -> {
                val startedAtMs = nowMs()
                // Persist first, and show only if the write succeeded, so a failed write cannot show it twice.
                if (runCatching { io.beginEpisode(startedAtMs) }.isSuccess) {
                    runCatching { io.showNotice() }
                    runCatching { io.sendParentAlert(startedAtMs) }
                }
            }
            BatteryNoticeAction.WITHDRAW -> {
                runCatching { io.clearEpisode() }
                runCatching { io.cancelNotice() }
            }
            BatteryNoticeAction.NONE -> if (alertOwed) {
                runCatching { outstandingInstant(episode, postedByOlderBuild)?.let(io::sendParentAlert) }
            }
        }
        return verdict
    }

    /**
     * The key for an alert still owed to the parent, or `null` when nothing is owed after all.
     *
     * An episode without an instant came from an older build. #1723 builds did queue the alert, so an instant they
     * already posted is adopted as delivered; #1673 builds never did, so the episode gets an instant now. The
     * instant is saved before anything is queued, so later samples reuse the key.
     */
    private suspend fun outstandingInstant(episode: BatteryEpisode, posted: Long?): Long? {
        episode.startedAtMs?.let { return it }
        if (posted != null) {
            io.adoptEpisode(posted, alertDelivered = true)
            return null
        }
        return nowMs().also { io.adoptEpisode(it, alertDelivered = false) }
    }
}
