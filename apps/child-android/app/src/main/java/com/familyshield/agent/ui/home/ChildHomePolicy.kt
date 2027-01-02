package com.familyshield.agent.ui.home

import com.familyshield.agent.data.RuleEngine
import com.familyshield.agent.network.dto.RuleSetDto
import com.familyshield.agent.ui.request.AskParentPolicy
import java.text.BreakIterator
import java.time.DayOfWeek
import java.time.Duration
import java.time.LocalDateTime
import java.time.LocalTime
import java.time.ZonedDateTime
import java.time.format.DateTimeFormatter
import java.util.Locale

/** Shared G5 time-left calculation for C-01 Child home (#1179). */
data class ChildTimeBudget(
    /** Effective limit for today (weekday/weekend base + local today bonus), or null if no daily limit is set. */
    val effectiveLimitMinutes: Int?,
    val usedMinutes: Int,
    /** Remaining minutes today (`>= 0`), or null when no daily limit is set. */
    val remainingMinutes: Int?,
    /** Fraction of daily budget remaining in `[0f, 1f]` for the C-01 ring. */
    val remainingFraction: Float,
)

/** Next upcoming routine today (or tomorrow if none left today). */
data class UpcomingRoutine(
    val name: String,
    val startHhMm: String,
    val startsInMinutes: Int,
)

/** Local record of a child's pending time/access request (G10). */
data class PendingChildRequest(
    val requestType: String, // "time" or "access"
    val minutes: Int?,
    val appLabel: String?,
    val sentAtMs: Long,
)

/** Lifecycle state of [PendingChildRequest] on C-01 (G10 age-out rule). */
enum class PendingRequestStatus {
    NONE,
    WAITING,
    NO_ANSWER_YET,
}

/** Send-button state for C-01 Requests tab (B2: never latch pending until POST succeeds). */
enum class TimeRequestSendState {
    IDLE,
    SENDING,
    FAILED,
}

/** Local record of a received parent decision for the C-01 Messages tab (G10). */
data class ChildDecisionRecord(
    val kind: String, // "bonus_time" | "rules_updated" | "pause_internet" | "resume_internet"
    val minutes: Int? = null,
    val byName: String? = null,
    val timestampMs: Long = 0L,
    val todayOnly: Boolean = false,
)

/**
 * Pure JVM policy for C-01 Child home + C-01-RTL (#1179):
 * - G5 shared ring formula: today's effective limit (weekend limit on Sat/Sun when > 0) + local today
 *   bonus minus today's minutes used.
 * - Upcoming routine discovery + bedtime display.
 * - G10 pending-request age-out (clears on incoming bonus/rule update, ages to "No answer yet" after 2 h).
 */
object ChildHomePolicy {

    /** G10: a pending request with no incoming grant/rule update ages out after 2 hours. */
    const val PENDING_AGE_OUT_MS: Long = 2L * 60L * 60L * 1000L

    /** U83 / Arabic Bureau 7207285631: hide the inside-ring unit caption above 1.3x text scale. */
    const val RING_CAPTION_MAX_FONT_SCALE: Float = 1.3f

    private const val RING_NUMBER_MAX_SP = 48f

    /** Room for the number inside the 172 dp ring, clear of its 16 dp stroke. */
    private const val RING_NUMBER_WIDTH_DP = 120f

    /** Width of one bold digit as a part of the text size, rounded up so other phone fonts fit too. */
    private const val WIDEST_DIGIT_EM = 0.7f

    private val HH_MM: DateTimeFormatter = DateTimeFormatter.ofPattern("HH:mm", Locale.US)

    /** Formats an integer with Western ASCII digits (`0-9`) regardless of the active device locale (#1191). */
    fun formatWesternInt(value: Int): String = String.format(Locale.US, "%d", value)

    /** True when the ring's unit caption fits inside the ring without colliding with the number or stroke. */
    fun shouldShowRingCaption(fontScale: Float): Boolean = fontScale <= RING_CAPTION_MAX_FONT_SCALE

    /** Room for the caption, which sits lower than the number, where the ring is narrower. */
    private const val RING_CAPTION_WIDTH_DP = 110f

    /**
     * [label] with its [name] shortened until it [fits]. The words around the name always stay whole, in every
     * language's order: a child must still read "SOS". When nothing fits, the shortest name, so the button grows as little as it can.
     */
    fun sosLabelThatFits(label: String, name: String, fits: (String) -> Boolean): String {
        if (name.isEmpty() || name !in label || fits(label)) return label
        var shortest = label
        // Whole characters only: an emoji can be several units long.
        val characters = BreakIterator.getCharacterInstance().apply { setText(name) }
        for (length in generateSequence(characters.preceding(name.length)) { characters.previous() }.takeWhile { it > 0 }) {
            val cut = name.take(length).trimEnd()
            // A direction mark alone is no name; a heart is one. An ellipsis never stands for the whole name.
            if (cut.none { it.category != CharCategory.FORMAT }) break
            if (!endsInAName(name, cut)) continue
            // AdultsNameFormatter isolates each name; a cut must not leave an isolate open.
            val open = cut.count { it in ISOLATE_STARTS } - cut.count { it == ISOLATE_END }
            val shorter = label.replace(name, cut + "…" + ISOLATE_END.toString().repeat(open.coerceAtLeast(0)))
            if (fits(shorter)) return shorter
            shortest = shorter
        }
        return shortest
    }

    /** With two or three adults a cut ends in a name, never in the "and" between them. */
    private fun endsInAName(names: String, cut: String): Boolean {
        if (names.none { it in ISOLATE_STARTS }) return true
        val open = cut.count { it in ISOLATE_STARTS } > cut.count { it == ISOLATE_END }
        return open && cut.substring(cut.indexOfLast { it in ISOLATE_STARTS }).any { it.category != CharCategory.FORMAT }
    }

    /**
     * The one text scale of all tabs under the home: the phone's own up to 1.3, then smaller until every word [fits]
     * on one line, but never below normal text size. A word that is still too long ends in an ellipsis.
     */
    fun tabLabelScale(fontScale: Float, fits: (Float) -> Boolean): Float {
        val largest = fontScale.coerceAtMost(MAX_TAB_LABEL_SCALE)
        val smallest = largest.coerceAtMost(1f)
        var scale = largest
        while (scale > smallest && !fits(scale)) scale = (scale - TAB_LABEL_STEP).coerceAtLeast(smallest)
        return scale
    }

    private const val MAX_TAB_LABEL_SCALE = 1.3f
    private const val TAB_LABEL_STEP = 0.02f

    /** [sosLabelThatFits] in two lines, or in as many as [lines] counts for the shortest name when two are too few. */
    fun sosLabelInFewestLines(label: String, name: String, lines: (String) -> Int): String =
        inFewestLines(label, name, SOS_LINES, lines)

    /**
     * A tile's title with an adult's name in it. The name stays whole while the title has at most four lines and no
     * line ends inside a word; [lineEnds] gives the place where each line ends.
     */
    fun tileTitleThatFits(title: String, name: String, lineEnds: (String) -> List<Int>): String =
        inFewestLines(title, name, TILE_LINES) { text ->
            val ends = lineEnds(text)
            val broken = ends.count { breaksAWord(text, it) }
            ends.size + broken * TILE_LINES
        }

    /** Also true when the ellipsis or a question mark would stand alone at the start of the next line. */
    private fun breaksAWord(text: String, at: Int): Boolean {
        val before = text.take(at).lastOrNull { it.category != CharCategory.FORMAT } ?: return false
        val after = text.drop(at).firstOrNull { it.category != CharCategory.FORMAT } ?: return false
        return (before.isLetterOrDigit() || before == '…') && (after.isLetterOrDigit() || after in "…?؟")
    }

    private fun inFewestLines(label: String, name: String, limit: Int, lines: (String) -> Int): String {
        val shown = sosLabelThatFits(label, name) { lines(it) <= limit }
        val needed = lines(shown)
        return if (needed <= limit) shown else sosLabelThatFits(label, name) { lines(it) <= needed }
    }

    private const val SOS_LINES = 2
    private const val TILE_LINES = 4
    private const val ISOLATE_STARTS = "\u2066\u2067\u2068"
    private const val ISOLATE_END = '\u2069'

    /** True when a caption this wide stays clear of the ring's stroke on one line. */
    fun ringCaptionFits(widthDp: Float): Boolean = widthDp <= RING_CAPTION_WIDTH_DP

    /**
     * The size of the number inside the ring. It is as big as the design allows (48 sp), and smaller when more
     * digits or larger text would run past the ring: a clipped "1380" reads "138", which is a wrong answer.
     */
    fun ringNumberSp(number: String, fontScale: Float): Float {
        val digits = number.count { it.isDigit() }.coerceAtLeast(1)
        return (RING_NUMBER_WIDTH_DP / (digits * WIDEST_DIGIT_EM * fontScale)).coerceAtMost(RING_NUMBER_MAX_SP)
    }

    fun timeBudget(
        ruleSet: RuleSetDto?,
        now: ZonedDateTime,
        minutesUsedToday: Map<String, Int>,
        localBonusMinutes: Int,
        totalMinutesOverride: Int? = null,
    ): ChildTimeBudget {
        val used = totalMinutesOverride
            ?: com.familyshield.agent.enforcement.EssentialPackages.sumDailyBudgetMinutes(minutesUsedToday)
        val st = ruleSet?.screenTime
        val effective = st?.let {
            RuleEngine.effectiveDailyLimitMinutes(it, now.toLocalDateTime(), localBonusMinutes)
        }
        if (effective == null) {
            return ChildTimeBudget(
                effectiveLimitMinutes = null,
                usedMinutes = used,
                remainingMinutes = null,
                remainingFraction = 1f,
            )
        }
        val safeEffective = effective.coerceAtLeast(1)
        val remaining = (safeEffective - used).coerceAtLeast(0)
        val fraction = (remaining.toFloat() / safeEffective.toFloat()).coerceIn(0f, 1f)
        return ChildTimeBudget(
            effectiveLimitMinutes = safeEffective,
            usedMinutes = used,
            remainingMinutes = remaining,
            remainingFraction = fraction,
        )
    }

    /** Finds the soonest routine starting after [now] today (returns null if none configured). */
    fun nextRoutine(ruleSet: RuleSetDto?, now: ZonedDateTime): UpcomingRoutine? {
        val routines = ruleSet?.routines ?: return null
        val local = now.toLocalDateTime()
        val today = local.toLocalDate()
        val todayDow = local.dayOfWeek.value
        var best: Pair<LocalDateTime, String>? = null

        for (routine in routines) {
            val name = routine.name.trim()
            if (name.isEmpty()) continue
            val start = parseHhMm(routine.startTime) ?: continue
            if (todayDow in routine.days) {
                val candidate = today.atTime(start)
                if (candidate.isAfter(local)) {
                    if (best == null || candidate.isBefore(best.first)) {
                        best = candidate to name
                    }
                }
            }
        }
        val found = best ?: return null
        val mins = Duration.between(local, found.first).toMinutes().toInt().coerceAtLeast(1)
        return UpcomingRoutine(
            name = found.second,
            startHhMm = found.first.format(HH_MM),
            startsInMinutes = mins,
        )
    }

    /** Returns bedtime start `"HH:mm"` when bedtime is enabled (`start != end`), else null. */
    fun bedtimeStart(ruleSet: RuleSetDto?): String? {
        val st = ruleSet?.screenTime ?: return null
        val s = parseHhMm(st.bedtimeStart) ?: return null
        val e = parseHhMm(st.bedtimeEnd) ?: return null
        if (s == e) return null
        return s.format(HH_MM)
    }

    /**
     * True when a "more time" answer received at [answerAtMs] belongs to the request sent at [requestSentAtMs].
     * Both are this phone's own clock. Extra time given before the request was sent, or with no request at all,
     * is not an answer to it.
     */
    fun isAnswerTo(requestSentAtMs: Long?, answerAtMs: Long): Boolean =
        requestSentAtMs != null && answerAtMs >= requestSentAtMs

    /** Classifies a local pending request under the G10 age-out rule. */
    fun pendingStatus(pending: PendingChildRequest?, nowMs: Long): PendingRequestStatus {
        if (pending == null) return PendingRequestStatus.NONE
        val elapsed = (nowMs - pending.sentAtMs).coerceAtLeast(0L)
        return if (elapsed >= PENDING_AGE_OUT_MS) {
            PendingRequestStatus.NO_ANSWER_YET
        } else {
            PendingRequestStatus.WAITING
        }
    }

    /**
     * G5 (#1179, B1): sum only today's accepted `bonus_time` decision records in `now.zone`.
     * Grants from earlier local days, non-bonus decisions, and any server `ruleSet.bonusMinutesToday`
     * aggregate are deliberately excluded.
     */
    fun bonusMinutesForToday(decisions: List<ChildDecisionRecord>, now: ZonedDateTime): Int {
        val today = now.toLocalDate()
        val zone = now.zone
        return decisions
            .asSequence()
            .filter { it.kind == "bonus_time" && (it.minutes ?: 0) > 0 && it.timestampMs > 0L }
            .filter { java.time.Instant.ofEpochMilli(it.timestampMs).atZone(zone).toLocalDate() == today }
            .sumOf { it.minutes ?: 0 }
    }

    /**
     * B2 (#1191): submits a C-01 time request and persists [PendingChildRequest] ONLY when
     * [postRequest] succeeds. A failed/offline POST returns `false` and leaves no false 2-hour
     * pending card behind.
     */
    suspend fun submitTimeRequest(
        minutes: Int,
        nowMs: Long,
        postRequest: suspend (Int) -> Result<Unit>,
        persistPending: (PendingChildRequest) -> Unit,
    ): Boolean {
        val allowed = AskParentPolicy.normalizeMinutes(minutes)
        val result = postRequest(allowed)
        if (result.isSuccess) {
            persistPending(
                PendingChildRequest(
                    requestType = "time",
                    minutes = allowed,
                    appLabel = null,
                    sentAtMs = nowMs,
                ),
            )
            return true
        }
        return false
    }

    /** Formats epoch-ms in 24-hour Western digits `"HH:mm"` for "Sent to {adults} · 15:10". */
    fun formatClockHhMm(epochMs: Long, zone: java.time.ZoneId = java.time.ZoneId.systemDefault()): String =
        java.time.Instant.ofEpochMilli(epochMs).atZone(zone).toLocalTime().format(HH_MM)

    private fun parseHhMm(value: String): LocalTime? =
        runCatching { LocalTime.parse(value.trim()) }.getOrNull()
}
