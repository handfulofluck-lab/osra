package com.familyshield.agent.social

/**
 * The stored mark of one timestamped notification line, and the decision whether a line was queued before.
 *
 * A mark is `<notification key>:<time>:<text signature>:<direction>:o<ordinal>`. The first three parts are the
 * line's group. The ordinal counts only lines of the same group, so a notification that lost its older lines
 * gives every remaining line the mark it had before. No sender and no contact is part of a mark, also not hashed.
 *
 * Marks written by earlier builds are `<notification key>:<time>:<position>:<text signature>`. The position moved
 * whenever older lines disappeared, so such a mark does not prove how often a text was seen.
 */
object NotificationLineMarks {

    enum class Outcome {
        /** Not queued before: scan it, and use it as context. */
        NEW,

        /** One more line than the marks from before a restart explain: scan it, never use it as context. */
        NEW_WITHOUT_CONTEXT,

        /** Queued before. */
        SEEN,

        /** Only a mark of an earlier build matches: neither scanned again nor used as context. */
        HELD,
    }

    data class Mark(val direction: Direction, val ordinal: Long)

    /** A parsed line ID: [range] selects every mark of this notification and time, [signature] narrows it to the text. */
    data class LineId(val range: String, val signature: String, val mark: Mark) {
        val group: String get() = "$range:$signature"
    }

    data class Decision(val outcome: Outcome, val occurrenceId: String)

    fun id(group: String, mark: Mark): String = "$group:${code(mark.direction)}:o${mark.ordinal}"

    fun parse(occurrenceId: String): LineId? {
        val match = LINE_ID.matchEntire(occurrenceId) ?: return null
        val (range, signature, direction, ordinal) = match.destructured
        return LineId(range, signature, Mark(direction(direction), ordinal.toLongOrNull() ?: return null))
    }

    /**
     * Decides every line of one group at once, so that one stored mark never stands for two lines.
     *
     * [continues] is true when the live tracker already followed this group: it then knows that these lines are
     * new, and only an equal mark (the same line again after a restart) can say otherwise.
     */
    fun decide(storedIds: List<String>, lines: List<LineId>, continues: Boolean): List<Decision> {
        val first = lines.firstOrNull() ?: return emptyList()
        if (storedIds.any { isEarlierFormat(it, first) }) {
            return lines.map { Decision(Outcome.HELD, id(it.group, it.mark)) }
        }
        val stored = storedIds.mapNotNull(::parse).filter { it.group == first.group }.map { it.mark }.sortedBy { it.ordinal }
        if (continues) {
            return lines.map { line ->
                val seen = stored.any { it.ordinal == line.mark.ordinal && compatible(it.direction, line.mark.direction) }
                Decision(if (seen) Outcome.SEEN else Outcome.NEW, id(line.group, line.mark))
            }
        }
        val left = unmatched(stored.map { it.direction }, lines.map { it.mark.direction })
        val used = stored.mapTo(HashSet()) { it.ordinal }
        return lines.mapIndexed { index, line ->
            if (index !in left) return@mapIndexed Decision(Outcome.SEEN, id(line.group, line.mark))
            val ordinal = line.mark.ordinal.takeIf { it !in used } ?: ((used.maxOrNull() ?: -1L) + 1L)
            used += ordinal
            Decision(
                if (stored.isEmpty()) Outcome.NEW else Outcome.NEW_WITHOUT_CONTEXT,
                id(line.group, line.mark.copy(ordinal = ordinal)),
            )
        }
    }

    /**
     * The positions in [lines] that no stored mark explains, matching one to one. The order matters: a definite
     * line has to take a stored unknown before an unknown line can use it up, otherwise a replay looks new.
     */
    fun unmatched(stored: List<Direction>, lines: List<Direction>): Set<Int> {
        val free = stored.toMutableList()
        val left = lines.indices.toMutableSet()
        fun pass(accepts: (line: Direction, mark: Direction) -> Boolean) {
            for (index in left.toList()) {
                val hit = free.indexOfFirst { accepts(lines[index], it) }
                if (hit < 0) continue
                free.removeAt(hit)
                left -= index
            }
        }
        pass { line, mark -> line != Direction.UNKNOWN && line == mark }
        pass { line, mark -> line != Direction.UNKNOWN && mark == Direction.UNKNOWN }
        pass { line, _ -> line == Direction.UNKNOWN }
        return left
    }

    /** Exact on both ends, because a notification key may itself contain colons and digits. */
    private fun isEarlierFormat(storedId: String, line: LineId): Boolean {
        val start = "${line.range}:"
        val end = ":${line.signature}"
        if (storedId.length <= start.length + end.length || !storedId.startsWith(start) || !storedId.endsWith(end)) return false
        return storedId.substring(start.length, storedId.length - end.length).all { it in '0'..'9' }
    }

    private fun compatible(a: Direction, b: Direction): Boolean = a == b || a == Direction.UNKNOWN || b == Direction.UNKNOWN

    private fun code(direction: Direction): Char = when (direction) {
        Direction.INBOUND -> 'i'
        Direction.OUTBOUND -> 'o'
        Direction.UNKNOWN -> 'u'
    }

    private fun direction(code: String): Direction = when (code) {
        "i" -> Direction.INBOUND
        "o" -> Direction.OUTBOUND
        else -> Direction.UNKNOWN
    }

    private val LINE_ID = Regex("(.*:\\d+):([0-9a-f]{64}):([iou]):o(\\d+)", RegexOption.DOT_MATCHES_ALL)
}

/**
 * The lines one notification update produced. Each group is read from the store once, before its first line is
 * inserted, so the marks this update writes never explain its own later lines.
 */
class NotificationLineBatch(occurrenceIds: List<String>, private val continued: Set<String> = emptySet()) {
    private val groups = occurrenceIds.mapNotNull { id -> NotificationLineMarks.parse(id)?.let { id to it } }.groupBy { it.second.group }
    private val decided = HashMap<String, Map<String, NotificationLineMarks.Decision>>()

    /** [marksBetween] returns the stored scan marks from the first argument up to, not including, the second. */
    suspend fun decide(
        occurrenceId: String,
        marksBetween: suspend (String, String) -> List<String>,
    ): NotificationLineMarks.Decision? {
        val line = NotificationLineMarks.parse(occurrenceId) ?: return null
        val group = groups[line.group] ?: return null
        val decisions = decided[line.group] ?: run {
            // ';' is the character after ':', so this range holds exactly the marks of this notification and time.
            val stored = marksBetween("${line.range}:", "${line.range};")
            val lines = group.map { it.second }
            group.map { it.first }
                .zip(NotificationLineMarks.decide(stored, lines, continues = group.any { it.first in continued }))
                .toMap()
                .also { decided[line.group] = it }
        }
        return decisions[occurrenceId]
    }
}
