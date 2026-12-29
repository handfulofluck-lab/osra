package com.familyshield.agent.ui.request

/** Explicit delivery state for C-03 Ask a parent (K31 #1196 finding 3: never mark sent before POST succeeds). */
enum class AskSendState {
    IDLE,
    SENDING,
    SENT,
    FAILED,
}

/** Payload posted to `/v1/alerts/internal` from C-03 Ask a parent (#1179, G2/G3). */
data class AskTimeRequestPayload(
    val title: String,
    val body: String,
    val metadata: Map<String, String>,
    val dedupeKey: String,
)

/**
 * #1486 review (Codex): the identity of ONE child request. A retry of the same send (after a failed or
 * timed-out POST the server may already have stored) reuses all three fields, so the server's dedupe keeps
 * the first row and the child keeps matching the request id that row carries. A new request gets a fresh
 * attempt: new dedupe token, new request id, new snapshot of the replies already seen. The chosen duration
 * belongs to the attempt too: the server may already hold the first POST, so a retry must send (and the
 * child must wait for) that same duration, never a different tile picked after the failure.
 */
data class TimeRequestAttempt(
    val minutes: Int,
    val idempotencyToken: String,
    val requestId: String,
    val seenDecisionKeys: Set<String>,
)

/**
 * Pure JVM policy for C-03 Ask a parent (#1179, #1577):
 * - G3 (Karim 26 Nov 17:02): whole-day screen time only (no per-app scope switch in this cut).
 * - #1577 (Karim 6 Dec 22:30): 15, 30, or 60 minutes (+1 h) are offered and emitted.
 * - #1185 (Karim 26 Nov 17:04): no free-text child note field.
 * - One request at a time + stable idempotency dedupe key per request (kept across retries, rotated for a
 *   new request, #1486) so repeated taps and retries create one row.
 * - F7 adults formatter matching Arabic Language Bureau 7191839045.
 */
object AskParentPolicy {

    /** #1577 (Karim 6 Dec): 15, 30, and 60 minutes (+1 h) are valid time-request durations. */
    val ALLOWED_MINUTES: List<Int> = listOf(15, 30, 60)

    private const val FSI: Char = '\u2068'
    private const val LRI: Char = '\u2066'
    private const val PDI: Char = '\u2069'

    fun firstStrongIsolate(value: String): String = "$FSI${value.trim()}$PDI"

    fun ltrIsolate(value: String): String = "$LRI${value.trim()}$PDI"

    fun normalizeMinutes(minutes: Int): Int =
        if (minutes in ALLOWED_MINUTES) minutes else ALLOWED_MINUTES.first()

    /**
     * #1486 review (Codex): reuse [current] (including its duration) while the same send is being retried;
     * start a fresh attempt for [requestedMinutes] only when there is none (first send, or the previous
     * request was answered and cleared).
     */
    fun attemptForSend(
        current: TimeRequestAttempt?,
        requestedMinutes: Int,
        seenDecisionKeys: Set<String>,
        newId: () -> String,
    ): TimeRequestAttempt = current ?: TimeRequestAttempt(
        minutes = normalizeMinutes(requestedMinutes),
        idempotencyToken = newId(),
        requestId = newId(),
        seenDecisionKeys = seenDecisionKeys,
    )

    /** True only when a daily limit exists, no request is already waiting, and no send is in flight. */
    fun canSend(
        hasDailyLimit: Boolean,
        hasPendingWaiting: Boolean,
        isSending: Boolean,
    ): Boolean = hasDailyLimit && !hasPendingWaiting && !isSending

    /** Exact G2 wire contract (`requestType: "time"`, decimal string `minutes`, `reason: "daily_limit"`). */
    fun buildTimeRequest(
        requestedMinutes: Int,
        idempotencyToken: String,
        requestId: String? = null,
    ): AskTimeRequestPayload {
        val mins = normalizeMinutes(requestedMinutes)
        val token = idempotencyToken.trim().ifEmpty { "default" }
        return AskTimeRequestPayload(
            title = "Screen time requested",
            body = "Child asked for $mins more minutes of screen time",
            metadata = buildMap {
                put("requestType", "time")
                put("minutes", mins.toString())
                put("reason", "daily_limit")
                // #1486 review (Codex): the server projects metadata.requestId onto the decision, so C-03 can
                // tell the reply to THIS request apart from an earlier request's reply that syncs late.
                requestId?.trim()?.takeIf { it.isNotEmpty() }?.let { put("requestId", it) }
            },
            dedupeKey = "child_time_request:$token",
        )
    }

    /** Formats 0 / 1 / 2 / 3 adult names via localized join resources; 4+ uses generic fallback. */
    fun formatAdults(
        names: List<String>,
        fallback: String,
        joinTwo: (String, String) -> String,
        joinThree: (String, String, String) -> String,
    ): String {
        val clean = names
            .asSequence()
            .map { it.trim() }
            .filter { it.isNotEmpty() }
            .distinct()
            .map { firstStrongIsolate(it) }
            .toList()
        return when (clean.size) {
            0 -> fallback
            1 -> clean[0]
            2 -> joinTwo(clean[0], clean[1])
            3 -> joinThree(clean[0], clean[1], clean[2])
            else -> fallback
        }
    }

    /** Formats 0 / 1 / 2 / 3 adult names per F7 & Arabic Language Bureau 7191839045; 4+ uses generic fallback. */
    fun formatAdults(
        names: List<String>,
        fallback: String,
        isArabic: Boolean,
    ): String = formatAdults(
        names = names,
        fallback = fallback,
        joinTwo = { a, b -> if (isArabic) "$a و$b" else "$a and $b" },
        joinThree = { a, b, c -> if (isArabic) "$a و$b و$c" else "$a, $b and $c" },
    )
}
