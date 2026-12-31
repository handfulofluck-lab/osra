package com.familyshield.agent.setup

/**
 * Issue #1636: whether the Android battery exemption OSRA remembers holding is still held.
 *
 * The question is not "is the app exempt right now" — on MIUI a parent-completed battery step is *defined* as
 * `isIgnoringBatteryOptimizations == false`, because the OEM screen writes PowerKeeper's own database rather
 * than Android's deviceidle list (`MiuiAutostartPolicy`, osra-security#78). Asking only the OS therefore cannot
 * tell a family who never granted the step from one whose grant MIUI removed on the last update.
 *
 * The distinction the report needs is a **saved positive observation**: whether Android once said `true` for
 * this install. That is the one fact the app did not keep before this change.
 *
 * Pure, so the four cases are JVM rows rather than a device run.
 *
 * #1707: a confirmed "not held" on a paired phone whose setup is complete tells the child phone and the parent
 * once per episode, with one exception: a phone whose PowerKeeper step is parent-confirmed on record, and where
 * Android never reported the exemption on this install, is held by attestation. It stays quiet and is logged once
 * as `attested`.
 *
 * #1636 (Redmi log, 24 and 25 Dec 2026): with Autostart readable and allowed, that holds also when Android
 * reported the exemption before. PowerKeeper puts OSRA on Android's list and takes it off again by itself, while the
 * parent's "No restrictions" stays set: twelve times out of twelve about a second after OSRA's web filter
 * disconnected or connected, and after one restart OSRA stayed on the list with the filter running. So there a "no"
 * is no sign of the parent's choice, and not a loss. With Autostart denied or unreadable, a phone Android once
 * exempted is still told (Ahmed's condition 1).
 */
enum class BatteryExemptionVerdict {
    /** Android reports the exemption now. Nothing to say; the observation is recorded. */
    HELD,

    /** We saw a positive observation before and Android reports none now. Report the drop, once. */
    DROPPED,

    /** The drop was already logged. A second receiver firing must not report it again. */
    ALREADY_LOGGED,

    /**
     * The Android status could not be read at all (the `PowerManager` call threw). Nothing is known, so nothing
     * is recorded and nothing is reported: an unreadable state is not a lost exemption (Codex, #1639 readback).
     */
    UNKNOWN,

    /**
     * #1707: Android reports none now, this install never observed one, and there is no parent-confirmed
     * PowerKeeper step on record. This is the phone that lost the exemption on an older build which kept no
     * baseline (Ahmed's Redmi, 1688 then 1788). Reported once, like a drop. Together with [ATTESTED] it replaces
     * the old `UNCONFIRMED`, which stayed quiet for both.
     */
    MISSING,

    /**
     * Android reports none now and the phone is held by attestation ([heldByAttestation]). On MIUI that is what a
     * completed battery step looks like while the web filter runs: logged once, nobody is told.
     */
    ATTESTED,
}

/** #1636 (notice row): see [BatteryExemptionWatch.noticeAction]. */
enum class BatteryNoticeAction { SHOW, WITHDRAW, NONE }

object BatteryExemptionWatch {

    /** How long after an app update a "still exempt" read has to wait before it is believed. */
    const val SETTLE_AFTER_UPDATE_MS = 15L * 60L * 1_000L

    /**
     * #1636 (lead's rule on PR #2023): whether an "exempt" read may be believed yet.
     *
     * MIUI adds the exemption during an update and removes it seconds later (osra-security#78), so a read that
     * lands in between is neither a recovery nor the start of a new loss. Only a regular health sample counts, and
     * after an update only one taken at least [SETTLE_AFTER_UPDATE_MS] later. The boot and update events are the
     * moments the flicker happens, so they never count. A "not exempt" read is always believed.
     *
     * @param lastUpdateAtMs when the app was last updated, or `null` on a phone that has only the first install.
     */
    fun heldReadCounts(regularHealthSample: Boolean, lastUpdateAtMs: Long?, nowMs: Long): Boolean {
        if (!regularHealthSample) return false
        val sinceUpdateMs = nowMs - (lastUpdateAtMs ?: return true)
        // A clock set back since the update cannot measure the wait; do not hold the state open for days.
        return sinceUpdateMs < 0L || sinceUpdateMs >= SETTLE_AFTER_UPDATE_MS
    }

    /**
     * @param observedExemptBefore whether Android has ever reported `true` for this install.
     * @param androidExemptNow the current `PowerManager.isIgnoringBatteryOptimizations` read, or `null` when the
     * read threw and the answer is unknown.
     * @param alreadyLogged whether this drop has already been reported since the last positive observation.
     * @param powerKeeperAttested whether the validated parent confirmation of the MIUI PowerKeeper step is on
     * record (`MiuiAutostartPolicy.isBatterySaverConfirmed`), or `null` when that could not be read.
     * @param autostartAllowed whether Xiaomi's Autostart could be read and is allowed. `false` keeps the older rule.
     */
    fun evaluate(
        observedExemptBefore: Boolean?,
        androidExemptNow: Boolean?,
        alreadyLogged: Boolean?,
        powerKeeperAttested: Boolean?,
        autostartAllowed: Boolean = false,
    ): BatteryExemptionVerdict = when {
        // Any unreadable input keeps the question open. Codex's #1639 readbacks found three ways this collapsed
        // to `false` — a thrown PowerManager call, a missing service, an unreadable stored flag — and each one
        // turned "we do not know" into "the exemption is gone".
        observedExemptBefore == null || androidExemptNow == null || alreadyLogged == null ||
            powerKeeperAttested == null ->
            BatteryExemptionVerdict.UNKNOWN
        androidExemptNow -> BatteryExemptionVerdict.HELD
        alreadyLogged -> BatteryExemptionVerdict.ALREADY_LOGGED
        // Before the drop: there Android's list is no sign of the parent's choice (#1636).
        heldByAttestation(powerKeeperAttested, observedExemptBefore, autostartAllowed) -> BatteryExemptionVerdict.ATTESTED
        observedExemptBefore -> BatteryExemptionVerdict.DROPPED
        // #1707: never observed, no attestation, not held now. Reported once, like a drop.
        else -> BatteryExemptionVerdict.MISSING
    }

    /** The one quiet "not held": confirmed by the parent, and Android's "yes" was never seen or says nothing. */
    fun heldByAttestation(powerKeeperAttested: Boolean, observedExemptBefore: Boolean, autostartAllowed: Boolean): Boolean =
        listIsNoSignOfChoice(powerKeeperAttested, autostartAllowed) || (powerKeeperAttested && !observedExemptBefore)

    /**
     * #1636: Android's battery list changes by itself here, not with the parent's choice. The one decision for the
     * watch and for an alert that waits in the queue, so both always agree.
     */
    fun listIsNoSignOfChoice(powerKeeperAttested: Boolean, autostartAllowed: Boolean): Boolean =
        powerKeeperAttested && autostartAllowed

    /**
     * Whether this evaluation may write the stored flags at all.
     *
     * Only a `HELD` verdict does: it is the one outcome where every input was readable and the OS answered
     * `true`. Anything else — including a genuine `true` read next to an unreadable reporting flag — leaves both
     * flags untouched, so `UNKNOWN` really means "nothing happened" (Codex, #1639 readback, fourth case).
     */
    fun authorizesWrites(verdict: BatteryExemptionVerdict): Boolean =
        verdict == BatteryExemptionVerdict.HELD

    /**
     * Whether a DROPPED, MISSING or ATTESTED verdict should stay suppressed on the next evaluation, so each is
     * logged once. Cleared when Android reports the exemption again, so a new drop after a fresh grant is
     * reported afresh.
     */
    fun marksDropLogged(verdict: BatteryExemptionVerdict): Boolean =
        verdict == BatteryExemptionVerdict.DROPPED ||
            verdict == BatteryExemptionVerdict.MISSING ||
            verdict == BatteryExemptionVerdict.ATTESTED

    /**
     * #1636 (notice row): what the child-phone "Battery setting changed" notice does for this read.
     *
     * Decided from its own `noticeShown` flag, not from the verdict: a phone upgraded from the diagnostic-only
     * build (#1639) can already have the drop logged (`ALREADY_LOGGED`) for a drop that is still going on, and it
     * must still get one notice (Codex, #1636, upgrade case).
     *
     * #1707 (lead's ruling, as amended on PR #1723): a confirmed "not held" is reported, including on a phone
     * that updated from a build with no baseline. The one quiet "not held" is a phone [heldByAttestation].
     *
     * - any unreadable input: [BatteryNoticeAction.NONE]; an unknown state neither shows nor withdraws: the
     *   `PowerManager` read threw or the service is missing, or the stored shown flag, the pairing state, the
     *   setup-completion latch, the saved observation or the attestation could not be read.
     * - Android reports the exemption: [BatteryNoticeAction.WITHDRAW], which also re-arms the next episode.
     * - unpaired: `NONE`; there is no parent to tell.
     * - setup not complete yet: `NONE` and nothing is recorded. The battery step is still in front of the
     *   parent, and the first read after setup completes reports it if it is still not held.
     * - already shown for this episode: `NONE`, so boot, update and health sample together show one notice.
     * - held by attestation: `NONE`. With Autostart allowed a notice that is still up is withdrawn, so a warning an
     *   earlier build gave by mistake goes away (#1636).
     */
    fun noticeAction(
        observedExemptBefore: Boolean?,
        androidExemptNow: Boolean?,
        noticeShown: Boolean?,
        paired: Boolean?,
        setupComplete: Boolean?,
        powerKeeperAttested: Boolean?,
        autostartAllowed: Boolean = false,
    ): BatteryNoticeAction = when {
        observedExemptBefore == null || androidExemptNow == null || noticeShown == null || paired == null ||
            setupComplete == null || powerKeeperAttested == null ->
            BatteryNoticeAction.NONE
        androidExemptNow -> BatteryNoticeAction.WITHDRAW
        noticeShown && listIsNoSignOfChoice(powerKeeperAttested, autostartAllowed) -> BatteryNoticeAction.WITHDRAW
        !paired || !setupComplete || noticeShown -> BatteryNoticeAction.NONE
        heldByAttestation(powerKeeperAttested, observedExemptBefore, autostartAllowed) -> BatteryNoticeAction.NONE
        else -> BatteryNoticeAction.SHOW
    }

    /**
     * #1636: whether the parent is still owed the alert for an episode whose child notice was already shown.
     *
     * The same quiet cases as [noticeAction] apply: any unreadable input, an exempt, unpaired or not set-up phone,
     * and a phone held by attestation. A phone upgraded from the #1673 build is owed one here, because that build
     * showed the notice and had no parent alert.
     */
    fun parentAlertOutstanding(
        observedExemptBefore: Boolean?,
        androidExemptNow: Boolean?,
        episode: BatteryEpisode,
        paired: Boolean?,
        setupComplete: Boolean?,
        powerKeeperAttested: Boolean?,
        autostartAllowed: Boolean = false,
    ): Boolean = observedExemptBefore != null && powerKeeperAttested != null &&
        androidExemptNow == false && paired == true && setupComplete == true &&
        episode.noticeShown && !episode.alertDelivered &&
        !heldByAttestation(powerKeeperAttested, observedExemptBefore, autostartAllowed)

    /** The log line the two receivers write; both events share it so the capture can be grepped once. */
    fun logLine(verdict: BatteryExemptionVerdict, reason: String): String =
        "battery_exemption verdict=" + verdict.name.lowercase() + " reason=" + reason
}
