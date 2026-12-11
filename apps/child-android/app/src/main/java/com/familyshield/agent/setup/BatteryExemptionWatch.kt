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
     * #1636 (notice row): whether the child phone shows the "Battery setting changed" notice for this verdict.
     *
     * Only a fresh `DROPPED` does. `ALREADY_LOGGED` stays quiet so a boot, an update and a health sample in the
     * same episode show one notice, and `UNCONFIRMED` stays quiet so a MIUI family whose battery step is
     * parent-attested in PowerKeeper (case A) is never nagged.
     */
    fun showsNotice(verdict: BatteryExemptionVerdict): Boolean =
        verdict == BatteryExemptionVerdict.DROPPED

    /** A positive Android read ends the episode, so a notice still on screen is withdrawn. */
    fun clearsNotice(verdict: BatteryExemptionVerdict): Boolean =
        verdict == BatteryExemptionVerdict.HELD

    /** The log line the two receivers write; both events share it so the capture can be grepped once. */
    fun logLine(verdict: BatteryExemptionVerdict, reason: String): String =
        "battery_exemption verdict=" + verdict.name.lowercase() + " reason=" + reason
}
