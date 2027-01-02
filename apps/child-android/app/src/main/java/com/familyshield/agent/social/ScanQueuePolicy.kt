package com.familyshield.agent.social

import com.familyshield.agent.data.WaitingData

/**
 * Plan 2.6 — the pure rules of the durable scan queue: how many rows a flush takes, when a row is
 * given up on, and which notification fields make a capture. JVM-tested; [SocialScanQueue] and
 * [com.familyshield.agent.services.NotificationCaptureService] apply them.
 */
object ScanQueuePolicy {
    /** Rows per flush — bounded so a day's backlog drains in a few network bursts, not one huge one. */
    const val BATCH_SIZE: Int = 50

    /**
     * #490: captures per `POST /v1/social/scan`. A flush of [BATCH_SIZE] rows goes out in requests of
     * this many, not one request per row, so the radio wakes once per six captures. Must match the
     * server's `SCAN_BATCH_MAX`, which refuses a larger body as a whole.
     */
    const val ITEMS_PER_REQUEST: Int = 6

    /**
     * A row the server itself refused this many times is poison and is dropped. A try that failed on the way
     * (no connection, 5xx, 429, a reply that does not line up) never counts (#1900).
     */
    const val MAX_ATTEMPTS: Int = 8

    /** Whether a row with [attempts] refusals created at [createdAtMs] should still be sent at [nowMs], both on the waiting clock. */
    fun shouldKeep(attempts: Int, createdAtMs: Long, nowMs: Long): Boolean =
        attempts < MAX_ATTEMPTS && nowMs - createdAtMs < WaitingData.MAX_AGE_MS

    /** Flush is retried later when any row failed for a reason that can heal (network); 4xx counts against the row. */
    fun retryLater(anyNetworkFailure: Boolean, remaining: Int): Boolean = anyNetworkFailure && remaining > 0

    /** #1900: a full flush that got rows settled and left more behind goes on, so a backlog does not wait for the next line. */
    fun continueBacklog(taken: Int, settled: Int, anyNetworkFailure: Boolean, remaining: Int): Boolean =
        !anyNetworkFailure && taken >= BATCH_SIZE && settled > 0 && remaining > 0

    /**
     * The rows of the next flush. [waiting] is in the order of time, with the troubled rows ([isAside]) last. When more
     * wait than fit, the first request takes the newest ones, so a new line never waits behind a backlog, and the other
     * places go to the oldest.
     */
    fun <R> nextBatch(waiting: List<R>, isAside: (R) -> Boolean): List<R> {
        if (waiting.size <= BATCH_SIZE) return waiting
        val newest = waiting.filterNot(isAside).takeLast(ITEMS_PER_REQUEST)
        return newest + (waiting - newest.toSet()).take(BATCH_SIZE - newest.size)
    }

    /**
     * Whether an HTTP status means the server refused what the request carries. 408 and 429 only ask to come back
     * later, 401 is about the phone's signature (a clock that is more than five minutes off is enough), and 428 means
     * monitoring is paused. None of them says anything about the lines, so none may use a line up.
     */
    fun isRefusal(httpStatus: Int): Boolean = httpStatus in 400..499 && httpStatus !in NOT_ABOUT_THE_LINES

    private val NOT_ABOUT_THE_LINES = setOf(401, 408, 428, 429)

    /**
     * #1603: the server is there but could not finish one of the request's lines, and says so for the whole request. The
     * others were finished and get their stored answers next time. Any other 503 is about the server.
     */
    fun isUnfinished(httpStatus: Int, body: String?): Boolean = httpStatus == 503 && body != null && UNFINISHED.containsMatchIn(body)

    /** Must match the server's `UPLOAD_UNFINISHED`. */
    private val UNFINISHED = Regex(""""error"\s*:\s*"try_again"""")

    /** #1603: the server holds another line under this ID. The line gets a new ID, and the answer counts as a refusal. */
    const val EVENT_ID_REUSED = "event_id_reused"

    /**
     * An item's refusal reasons that only mean "paused": the server knows of a pause before the phone does. An upload
     * never learns whether protection ended for good, so the line waits for the next read of the rules to say so.
     * Must match the reasons of the server's `checkActiveConsent`.
     */
    val PAUSE_REASONS: Set<String> = setOf(
        "parental_consent_required", "consent_jurisdiction_mismatch",
        "not_yet_available", "monitoring_ended",
    )

    const val SOURCE_SCREEN = "screen"
    const val SOURCE_NOTIFICATION = "notification"
    const val SOURCE_SMS = "sms"

    /** Only provider-unique message IDs may suppress a queued scan permanently. */
    fun hasDurableOccurrenceIdentity(source: String, occurrenceId: String?): Boolean = when (source) {
        SOURCE_SMS -> !occurrenceId.isNullOrBlank()
        SOURCE_NOTIFICATION -> occurrenceId != null &&
            !occurrenceId.contains(":fallback:") &&
            NOTIFICATION_TIMESTAMP.find(occurrenceId)?.groupValues?.get(1)?.toLongOrNull()?.let { it > 0L } == true
        else -> false
    }

    private val NOTIFICATION_TIMESTAMP = Regex(":(\\d+)(?::\\d+:[0-9a-fA-F]{64}|:[0-9a-f]{64}:[iou]:o\\d+)?$")

    /**
     * Builds the capture from a notification's fields: [title] is the sender (or the group), the
     * message is the newest of [messages] (MessagingStyle) when present, else [bigText]/[text].
     * Returns null for notifications that carry no message (summaries, "checking for new messages",
     * calls, media controls), so they never reach the queue.
     */
    fun fromNotification(title: CharSequence?, text: CharSequence?, bigText: CharSequence?, messages: List<CharSequence?>): Pair<String?, String>? {
        val contact = contactOf(title)
        val body = cleanText(messages.lastOrNull()) ?: cleanText(bigText) ?: cleanText(text) ?: return null
        return contact to body
    }

    /** The sender (or the group) a notification names, or null when it names none. */
    fun contactOf(title: CharSequence?): String? = title?.toString()?.trim()?.takeIf { it.isNotEmpty() }

    /** Whether the notification title is a presence label rather than a sender. */
    fun isPresenceTitle(title: CharSequence?): Boolean {
        val lower = title?.toString()?.trim()?.lowercase() ?: return false
        return lower in PRESENCE_TITLES || PRESENCE_PREFIXES.any(lower::startsWith)
    }

    private val PRESENCE_TITLES = setOf("online", "متصل", "çevrimiçi", "dalam talian", "en ligne", "آن لائن")

    private val PRESENCE_PREFIXES = listOf(
        "typing", "recording audio",
        "يكتب", "يسجل",
        "yazıyor", "ses kaydediyor",
        "mengetik", "merekam audio",
        "menaip", "merakam audio",
        "écrit", "enregistre un audio",
        "لکھ رہا ہے", "آڈیو ریکارڈ کر رہا ہے",
    )

    /** Splits one captured block into trimmed, non-empty lines in their original on-screen order. */
    fun textLines(raw: CharSequence?): List<String> =
        raw?.toString()?.split(LINE_BREAKS)?.map { it.trim() }?.filter { it.isNotEmpty() }.orEmpty()

    /**
     * The line a message entry contributes, or null when it is not a message at all.
     *
     * Issue #1027: a WhatsApp burst updates ONE notification whose `EXTRA_MESSAGES` holds every line, so the
     * capture path has to ask this per entry rather than about the newest one only. The noise rules live here
     * so the single-line and the whole-burst callers cannot drift apart.
     */
    fun cleanText(raw: CharSequence?): String? {
        if (raw.isNullOrBlank()) return null
        val body = raw.toString().trim()
        if (body.isEmpty()) return null
        val lower = body.lowercase()
        if (NOISE.any { lower == it || lower.startsWith(it) }) return null
        // A collapsed group says "3 new messages" — a leading count defeats the literal NOISE list
        // above (none of those entries starts with a digit), so the placeholder has to be matched as
        // a shape. Without this, a summary becomes a scan row with the sender as the group and the
        // count as the message (plan 2.6).
        if (NOISE_PATTERN.matches(lower)) return null
        return body
    }

    private val LINE_BREAKS = Regex("\\r\\n|\\r|\\n")

    /** "3 new messages", "12 new messages from Work" — the collapsed-notification placeholders. */
    private val NOISE_PATTERN = Regex("^\\d+\\s+new messages?(\\s+from\\s+.+)?$")

    private val NOISE = listOf(
        "checking for new messages", "incoming voice call", "incoming video call", "ongoing voice call",
        "ongoing video call", "missed voice call", "missed video call", "you may have new messages",
        "new messages", "backup in progress", "restoring media", "finished backup",
    )
}
