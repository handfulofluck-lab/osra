package com.familyshield.agent.enforcement

/**
 * osra#2248: after the right parent PIN on the closed screen the parent chooses how long the phone stays open. When
 * the time is up, what the PIN ended comes back, if it would still apply then.
 *
 * Only the rule, free of Android types. The closed screen, the timer and the two reports to the server use it later.
 *
 * **Time.** Only the running clock counts (`SystemClock.elapsedRealtime()`), never the date, so changing the date gains
 * nothing. That clock starts again with every restart: a restart, a boot that can't be told, and a record that can't be
 * read all count as "time is over", and the phone locks. A parent can enter the PIN again; a phone that stays open by
 * mistake is noticed by nobody.
 */
object PinOpenTime {

    /** The three buttons, in the order they are shown. None is chosen beforehand. [minutes] null: no end. */
    enum class Choice(val minutes: Int?) { MINUTES_15(15), HOUR_1(60), UNTIL_LOCKED(null) }

    /** What the PIN ended. [bedtimeWindow] is the id from [BedtimeLockPolicy.activeWindowId], null outside bedtime. */
    data class Ended(val lock: Boolean, val internetPause: Boolean, val bedtimeWindow: String?)

    /**
     * One opening with an end. [id] is the one of its report to the server. [bootCount] null: unknown.
     * Without an end ([Choice.UNTIL_LOCKED]) there is no record, because nothing comes back by itself.
     */
    data class Opening(val id: String, val minutes: Int, val openedAtElapsedMs: Long, val bootCount: Int?, val ended: Ended)

    /** What is stored: nothing, an opening, or something that can't be read. */
    sealed interface Stored {
        object Nothing : Stored
        object Unreadable : Stored
        data class Running(val opening: Opening) : Stored
    }

    /** The record to store before the phone opens, or null when the choice has no end. */
    fun opening(choice: Choice, id: String, ended: Ended, nowElapsedMs: Long, bootCount: Int?): Opening? =
        choice.minutes?.let { Opening(id, it, nowElapsedMs, bootCount, ended) }

    /** Milliseconds until the time is up; 0 when it is over, also after a restart. */
    fun remainingMs(opening: Opening, nowElapsedMs: Long, bootCount: Int?): Long {
        val passed = passedMs(opening.openedAtElapsedMs, opening.bootCount, nowElapsedMs, bootCount) ?: return 0L
        return (opening.minutes * 60_000L - passed).coerceAtLeast(0L)
    }

    /** True when the phone must go back to what the PIN ended. */
    fun isOver(stored: Stored, nowElapsedMs: Long, bootCount: Int?): Boolean = when (stored) {
        Stored.Nothing -> false
        Stored.Unreadable -> true
        is Stored.Running -> remainingMs(stored.opening, nowElapsedMs, bootCount) == 0L
    }

    /**
     * What to put back when the time is over. A bedtime comes back only while that same night still runs: over stays
     * over, and a bedtime the parent changed meanwhile has another id and applies without this. A record that can't be
     * read doesn't say what it ended, so the Lock comes back.
     */
    fun comesBack(stored: Stored, activeBedtimeWindow: String?): Ended = when (stored) {
        Stored.Nothing -> NOTHING
        Stored.Unreadable -> Ended(lock = true, internetPause = false, bedtimeWindow = null)
        is Stored.Running -> stored.opening.ended.let { ended ->
            ended.copy(bedtimeWindow = ended.bedtimeWindow?.takeIf { it == activeBedtimeWindow })
        }
    }

    /** `locked` in the report to the server: false when nothing was left to come back. */
    fun isAnythingBack(back: Ended): Boolean = back != NOTHING

    /** [stored] after a command, and the bedtime that a new Lock brings back at once. */
    data class AfterCommand(val stored: Stored, val bedtimeBack: String? = null)

    /**
     * The parent's last word counts. Unlock and Resume: the phone stays open, the rest of that night too. Lock: locks at
     * once, and a bedtime that the PIN ended counts again. The internet commands decide only about the internet; the
     * time goes on for the rest. Every other command leaves the time alone.
     */
    fun afterCommand(type: String, stored: Stored): AfterCommand = when (type) {
        "unlock", "resume" -> AfterCommand(Stored.Nothing)
        "lock" -> AfterCommand(Stored.Nothing, (stored as? Stored.Running)?.opening?.ended?.bedtimeWindow)
        "pause_internet", "resume_internet" -> AfterCommand(
            if (stored is Stored.Running) {
                Stored.Running(stored.opening.copy(ended = stored.opening.ended.copy(internetPause = false)))
            } else {
                stored
            },
        )
        else -> AfterCommand(stored)
    }

    /**
     * `waitedMs` of a report: how long ago something happened, or null when the running clock can't tell because the
     * phone restarted since. Null is left out of the report, never sent as 0.
     */
    fun passedMs(thenElapsedMs: Long, thenBootCount: Int?, nowElapsedMs: Long, nowBootCount: Int?): Long? {
        if (thenBootCount == null || thenBootCount != nowBootCount) return null
        return (nowElapsedMs - thenElapsedMs).takeIf { it >= 0 }
    }

    /** One text, so that it is stored whole or not at all. The bedtime id holds a `|` itself and therefore stands last. */
    fun encode(opening: Opening): String = with(opening) {
        listOf(
            VERSION, id, minutes, openedAtElapsedMs, bootCount ?: "", flag(ended.lock), flag(ended.internetPause),
            ended.bedtimeWindow ?: "",
        ).joinToString("|")
    }

    fun decode(raw: String?): Stored {
        if (raw == null) return Stored.Nothing
        val parts = raw.split("|", limit = 8)
        if (parts.size != 8 || parts[0] != VERSION || parts[1].isBlank()) return Stored.Unreadable
        val minutes = parts[2].toIntOrNull()?.takeIf { m -> Choice.values().any { it.minutes == m } }
        val openedAt = parts[3].toLongOrNull()?.takeIf { it >= 0 }
        val lock = parts[5].toFlag()
        val internet = parts[6].toFlag()
        if (minutes == null || openedAt == null || lock == null || internet == null) return Stored.Unreadable
        val ended = Ended(lock, internet, parts[7].ifEmpty { null })
        return Stored.Running(Opening(parts[1], minutes, openedAt, parts[4].toIntOrNull(), ended))
    }

    private val NOTHING = Ended(lock = false, internetPause = false, bedtimeWindow = null)
    private const val VERSION = "1"

    private fun flag(on: Boolean) = if (on) "1" else "0"
    private fun String.toFlag(): Boolean? = when (this) { "1" -> true; "0" -> false; else -> null }
}
