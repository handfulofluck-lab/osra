package com.familyshield.agent.social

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

    /** A row that failed this many POSTs is poison (a 4xx that will never succeed) and is dropped. */
    const val MAX_ATTEMPTS: Int = 8

    /** A capture older than this is no longer worth a scan: the parent would get a stale alert. */
    const val MAX_AGE_MS: Long = 48 * 60 * 60 * 1000

    /**
     * Upper bound on queued durable captures during a prolonged outage so SQLite stays bounded and
     * newer captures are never starved behind an unbounded backlog; oldest rows evict first.
     */
    const val MAX_PENDING_ROWS: Int = 500

    /** First in-process backoff step after a transient upload failure. */
    const val TRANSIENT_BACKOFF_BASE_MS: Long = 2_000L

    /** Cap on in-process exponential backoff during sustained outages (WorkManager handles longer spans). */
    const val MAX_TRANSIENT_BACKOFF_MS: Long = 60_000L

    /** Whether a row with [attempts] failed tries created at [createdAtMs] should still be sent at [nowMs]. */
    fun shouldKeep(attempts: Int, createdAtMs: Long, nowMs: Long): Boolean =
        attempts < MAX_ATTEMPTS && nowMs - createdAtMs <= MAX_AGE_MS

    /** Flush is retried later when any row failed for a reason that can heal (network); 4xx counts against the row. */
    fun retryLater(anyNetworkFailure: Boolean, remaining: Int): Boolean = anyNetworkFailure && remaining > 0

    /**
     * Bounded exponential backoff for in-process flush scheduling after consecutive transient outage
     * failures. Returns [baseDelayMs] while healthy (`consecutiveFailures <= 0`), otherwise backs off
     * from [TRANSIENT_BACKOFF_BASE_MS] up to [MAX_TRANSIENT_BACKOFF_MS] (never shorter than [baseDelayMs]).
     */
    fun transientFlushDelayMs(baseDelayMs: Long, consecutiveFailures: Int): Long {
        if (consecutiveFailures <= 0) return baseDelayMs
        val shift = (consecutiveFailures - 1).coerceAtMost(10)
        val backoff = (TRANSIENT_BACKOFF_BASE_MS shl shift).coerceAtMost(MAX_TRANSIENT_BACKOFF_MS)
        return maxOf(baseDelayMs, backoff)
    }

    /**
     * Schedules a follow-up flush when rows remain and either a transient outage occurred (retry with
     * backoff) or the current batch delivered at least one row (drain remaining backlog slices without
     * waiting for the 15-minute periodic sweep). A queue containing only permanently-rejected rows
     * (`!anyNetworkFailure && sentCount == 0`) does not spin retries.
     */
    fun shouldScheduleFollowUp(anyNetworkFailure: Boolean, sentCount: Int, remaining: Int): Boolean =
        remaining > 0 && (anyNetworkFailure || sentCount > 0)

    /**
     * Rows with `createdAt` strictly before this timestamp are purged before sending: enforces the
     * 48-hour freshness window ([MAX_AGE_MS]) while ensuring rows captured before the latest consent
     * re-grant timestamp are discarded. Enrollment isolation is enforced separately by opaque local
     * scan scope and persisted consent epoch, not wall-clock ordering.
     */
    fun purgeCutoffMs(
        nowMs: Long,
        consentResumedAtMs: Long = 0L,
    ): Long = maxOf(nowMs - MAX_AGE_MS, consentResumedAtMs)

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

    private val NOTIFICATION_TIMESTAMP = Regex(":(\\d+)(?::\\d+:[0-9a-fA-F]{64})?$")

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
