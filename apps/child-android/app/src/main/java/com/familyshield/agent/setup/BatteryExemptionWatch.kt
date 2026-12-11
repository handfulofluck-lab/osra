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
     * Android reports none now and we never observed one. This is the ordinary MIUI family whose battery step
     * is parent-attested in PowerKeeper, so the app stays quiet and leaves the existing health report alone
     * (Codex, #1636, case A).
     */
    UNCONFIRMED,
}

/** #1636 (notice row): see [BatteryExemptionWatch.noticeAction]. */
enum class BatteryNoticeAction { SHOW, WITHDRAW, NONE }

object BatteryExemptionWatch {

    /**
     * @param observedExemptBefore whether Android has ever reported `true` for this install.
     * @param androidExemptNow the current `PowerManager.isIgnoringBatteryOptimizations` read, or `null` when the
     * read threw and the answer is unknown.
     * @param alreadyLogged whether this drop has already been reported since the last positive observation.
     */
    fun evaluate(
        observedExemptBefore: Boolean?,
        androidExemptNow: Boolean?,
        alreadyLogged: Boolean?,
    ): BatteryExemptionVerdict = when {
        // Any unreadable input keeps the question open. Codex's #1639 readbacks found three ways this collapsed
        // to `false` — a thrown PowerManager call, a missing service, an unreadable stored flag — and each one
        // turned "we do not know" into "the exemption is gone".
        observedExemptBefore == null || androidExemptNow == null || alreadyLogged == null ->
            BatteryExemptionVerdict.UNKNOWN
        androidExemptNow -> BatteryExemptionVerdict.HELD
        !observedExemptBefore -> BatteryExemptionVerdict.UNCONFIRMED
        alreadyLogged -> BatteryExemptionVerdict.ALREADY_LOGGED
        else -> BatteryExemptionVerdict.DROPPED
    }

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
     * Whether a DROPPED verdict should stay suppressed on the next evaluation. Cleared when Android reports the
     * exemption again, so a new drop after a fresh grant is reported afresh.
     */
    fun marksDropLogged(verdict: BatteryExemptionVerdict): Boolean =
        verdict == BatteryExemptionVerdict.DROPPED

    /**
     * #1636 (notice row): what the child-phone "Battery setting changed" notice does for this read.
     *
     * Decided from its own `noticeShown` flag, not from the verdict: a phone upgraded from the diagnostic-only
     * build (#1639) can already have the drop logged (`ALREADY_LOGGED`) for a drop that is still going on, and it
     * must still get one notice (Codex, #1636, upgrade case).
     *
     * - any unreadable input: [BatteryNoticeAction.NONE]; an unknown state neither shows nor withdraws.
     * - Android reports the exemption: [BatteryNoticeAction.WITHDRAW], which also re-arms the next drop.
     * - unpaired, or Android never reported it (the PowerKeeper-attested MIUI family, case A): `NONE`.
     * - already shown for this episode: `NONE`, so boot, update and health sample together show one notice.
     */
    fun noticeAction(
        observedExemptBefore: Boolean?,
        androidExemptNow: Boolean?,
        noticeShown: Boolean?,
        paired: Boolean?,
    ): BatteryNoticeAction = when {
        observedExemptBefore == null || androidExemptNow == null || noticeShown == null || paired == null ->
            BatteryNoticeAction.NONE
        androidExemptNow -> BatteryNoticeAction.WITHDRAW
        !paired || !observedExemptBefore || noticeShown -> BatteryNoticeAction.NONE
        else -> BatteryNoticeAction.SHOW
    }

    /** The log line the two receivers write; both events share it so the capture can be grepped once. */
    fun logLine(verdict: BatteryExemptionVerdict, reason: String): String =
        "battery_exemption verdict=" + verdict.name.lowercase() + " reason=" + reason
}
