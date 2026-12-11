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
 * Pure, so the cases are JVM rows rather than a device run.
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

/**
 * Issue #1636 (MIUI child-phone notice): independent notice decision keyed to its own durable
 * enrolment-scoped `battery_drop_notice_delivered` flag rather than `#1639`'s diagnostic
 * `battery_drop_logged` flag (Codex, #1636 upgrade case).
 */
enum class BatteryExemptionNoticeAction {
    /** Paired, previously observed exempt, now false, and not yet notified for this drop episode. */
    NOTIFY,

    /** Android reports exempt now and all inputs are readable: clear suppression and cancel any active notice. */
    CLEAR,

    /** Unpaired, never observed exempt (MIUI PowerKeeper attestation stays quiet), or already notified. */
    SUPPRESS,

    /** One or more inputs could not be read: touch neither persisted flags nor notifications. */
    UNKNOWN,
}

object BatteryExemptionWatch {

    /**
     * @param observedExemptBefore whether Android has ever reported `true` for this install.
     * @param androidExemptNow the current `PowerManager.isIgnoringBatteryOptimizations` read, or `null` when the
     * read threw and the answer is unknown.
     * @param alreadyLogged whether this drop has already been logged since the last positive observation.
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
     * Decides whether to post or clear the child-phone battery-drop notice.
     *
     * Deliberately decoupled from `alreadyLogged` (`battery_drop_logged`) so a phone upgraded from
     * `#1639`'s diagnostic-only build — where `battery_drop_logged` is already `true` — still delivers
     * one notice for an ongoing drop, while retries/reboots after delivery stay suppressed until a
     * genuine `androidExemptNow == true` recovery clears the flag (Codex, #1636 comment 7569972374).
     */
    fun evaluateNotice(
        observedExemptBefore: Boolean?,
        androidExemptNow: Boolean?,
        noticeDelivered: Boolean?,
        isPaired: Boolean?,
    ): BatteryExemptionNoticeAction = when {
        observedExemptBefore == null || androidExemptNow == null || noticeDelivered == null || isPaired == null ->
            BatteryExemptionNoticeAction.UNKNOWN
        androidExemptNow -> BatteryExemptionNoticeAction.CLEAR
        !isPaired -> BatteryExemptionNoticeAction.SUPPRESS
        !observedExemptBefore -> BatteryExemptionNoticeAction.SUPPRESS
        noticeDelivered -> BatteryExemptionNoticeAction.SUPPRESS
        else -> BatteryExemptionNoticeAction.NOTIFY
    }

    /**
     * Whether this evaluation may write the stored diagnostic/baseline flags at all.
     *
     * Only a `HELD` verdict does: it is the one outcome where every input was readable and the OS answered
     * `true`. Anything else — including a genuine `true` read next to an unreadable reporting flag — leaves both
     * flags untouched, so `UNKNOWN` really means "nothing happened" (Codex, #1639 readback, fourth case).
     */
    fun authorizesWrites(verdict: BatteryExemptionVerdict): Boolean =
        verdict == BatteryExemptionVerdict.HELD

    /**
     * Whether a DROPPED verdict should stay suppressed on the next diagnostic evaluation. Cleared when Android
     * reports the exemption again, so a new drop after a fresh grant is reported afresh.
     */
    fun marksDropLogged(verdict: BatteryExemptionVerdict): Boolean =
        verdict == BatteryExemptionVerdict.DROPPED

    /** Only a fully known `CLEAR` decision may clear the delivered flag and cancel the notification. */
    fun authorizesNoticeClear(action: BatteryExemptionNoticeAction): Boolean =
        action == BatteryExemptionNoticeAction.CLEAR

    /** Only a `NOTIFY` decision persists the delivered claim and posts the child-phone notification. */
    fun marksNoticeDelivered(action: BatteryExemptionNoticeAction): Boolean =
        action == BatteryExemptionNoticeAction.NOTIFY

    /** The log line the receivers/workers write; every trigger shares it so captures can grep once. */
    fun logLine(verdict: BatteryExemptionVerdict, reason: String): String =
        "battery_exemption verdict=" + verdict.name.lowercase() + " reason=" + reason
}
