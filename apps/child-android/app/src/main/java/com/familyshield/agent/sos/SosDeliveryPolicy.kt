package com.familyshield.agent.sos

/**
 * #1405 (Codex/Ahmed safety finding): the child's SOS must survive a fast `503 overloaded` from the API.
 *
 * `SosActivity.sendSos` used to make one request and log a failure, so a shed response lost the alert
 * while the UI still said it was sent. The retry needs one stable identity so a duplicate delivery cannot
 * page the parent twice: the server dedupes `v1/alerts/internal` on `dedupeKey` (`raiseAlertOnce`).
 *
 * Pure and JVM-tested; the activity only supplies the attempt loop and the transport.
 */
object SosDeliveryPolicy {

    /** One tap, three tries: the shed response says `Retry-After: 2`, so the gaps cover ~6 s worst case. */
    const val MAX_ATTEMPTS: Int = 3

    /** Delay before retry N (0-based): 2 s, then 4 s. */
    internal val RETRY_DELAYS_MS: LongArray = longArrayOf(2_000L, 4_000L)

    /**
     * The same alert on every retry of one tap. `sentAtMs` is captured once, before the first attempt, and
     * the device id keeps two phones from colliding; a missing id still yields a stable key per tap.
     */
    fun dedupeKey(deviceId: String?, sentAtMs: Long): String {
        val id = deviceId?.trim()?.takeUnless { it.isEmpty() } ?: "unknown"
        return "sos:$id:$sentAtMs"
    }

    /** 408/429 and 5xx are worth another try; every other HTTP answer is a terminal refusal for this tap. */
    fun isRetryableStatus(code: Int): Boolean = code == 408 || code == 429 || code >= 500

    /** Delay before the next attempt, or null when [attempt] is already the last one. */
    fun retryDelayMs(attempt: Int): Long? = RETRY_DELAYS_MS.getOrNull(attempt)

    /** #1507 (Kimi-Mac review): metadata key carrying when the child tapped, as an ISO-8601 UTC instant. */
    const val KEY_TAPPED_AT: String = "tappedAt"

    /**
     * The tap time as alert metadata. A queued SOS can arrive minutes or hours after the tap, and when the phone
     * has no fix the location keys (which carry their own `takenAt`) are absent, so without this the parent would
     * have nothing saying how old the SOS is. Data only: what the parent screen shows is the Bureaus' call.
     */
    fun tappedAtMetadata(sentAtMs: Long): Map<String, String> =
        mapOf(KEY_TAPPED_AT to java.time.Instant.ofEpochMilli(sentAtMs).toString())

    // --- #1507: the persistent queue behind the fast tries -------------------------------------------------
    // The 3 Dec failover test degraded the API for ~5 minutes; 3 tries over ~6 s never reached it. Every tap
    // is now also handed to [SosRetryWorker] (WorkManager: survives the app closing and a reboot), which keeps
    // posting the same AlertDto, same dedupeKey, until the server answers or the give-up cap passes.

    /** First persistent attempt: after the fast tries above have had their ~6 s (WorkManager's floor is 10 s). */
    const val PERSISTENT_FIRST_DELAY_MS: Long = 10_000L

    /** Gaps double from [PERSISTENT_FIRST_DELAY_MS] up to this cap while the SOS is fresh. */
    const val PERSISTENT_MAX_DELAY_MS: Long = 60_000L

    /** After this long since the tap the gaps widen to [PERSISTENT_SLOW_DELAY_MS] to spare the battery. */
    const val PERSISTENT_FRESH_WINDOW_MS: Long = 30L * 60_000L

    /** Gap once the SOS is older than [PERSISTENT_FRESH_WINDOW_MS]: still several tries an hour. */
    const val PERSISTENT_SLOW_DELAY_MS: Long = 5L * 60_000L

    /** Give up only after a day: an SOS that old is no longer actionable, and the queue must end. */
    const val PERSISTENT_GIVE_UP_AFTER_MS: Long = 24L * 60L * 60_000L

    /** +/- share of each gap that is randomised, so phones that lost the same outage do not return in step. */
    const val PERSISTENT_JITTER_FRACTION: Double = 0.2

    /**
     * Gap before persistent retry [retryIndex] (0 = the first retry after a failed persistent attempt), given how
     * long ago the child tapped. [jitter] is a uniform value in [-1, 1]; the worker passes a random one, tests a
     * fixed one. Never below [PERSISTENT_FIRST_DELAY_MS].
     */
    fun persistentDelayMs(retryIndex: Int, sinceTapMs: Long, jitter: Double): Long {
        val base = if (sinceTapMs >= PERSISTENT_FRESH_WINDOW_MS) {
            PERSISTENT_SLOW_DELAY_MS
        } else {
            val shift = retryIndex.coerceIn(0, 16)
            (PERSISTENT_FIRST_DELAY_MS shl shift).coerceAtMost(PERSISTENT_MAX_DELAY_MS)
        }
        val spread = (base * PERSISTENT_JITTER_FRACTION * jitter.coerceIn(-1.0, 1.0)).toLong()
        return (base + spread).coerceAtLeast(PERSISTENT_FIRST_DELAY_MS)
    }

    /**
     * Gap to the next second wake-up after an attempt that was not a link of the timed chain. The stored retry index
     * stands still while the timed job is late, so the time since the tap makes these gaps grow to the same cap.
     */
    fun wakeGapMs(sinceTapMs: Long): Long =
        if (sinceTapMs < 0) PERSISTENT_MAX_DELAY_MS else sinceTapMs.coerceIn(PERSISTENT_FIRST_DELAY_MS, PERSISTENT_MAX_DELAY_MS)

    /**
     * True while the SOS is still worth sending. [ageMs] comes from [SosAlertCodec.Queued.ageMs], never from the date
     * alone. A clock set backwards gives a negative age: that is fresh, never expired.
     */
    fun shouldKeepRetrying(ageMs: Long): Boolean = ageMs < PERSISTENT_GIVE_UP_AFTER_MS

    /** What the persistent worker does with one attempt's outcome. */
    enum class Outcome { DELIVERED, RETRY, REFUSED }

    /**
     * Answers the persistent queue keeps retrying: everything [isRetryableStatus] retries (408, 429, 5xx) plus
     * 401 and 403. An expired or rotated device token answers 401/403, and every request re-reads the stored token
     * and re-signs (`DeviceAuthInterceptor`, `SignatureInterceptor`), so the next attempt carries whatever token the
     * app holds by then. Dropping the SOS on an auth answer would lose it exactly when a token lapsed overnight.
     */
    fun isQueueRetryableStatus(code: Int): Boolean = isRetryableStatus(code) || code == 401 || code == 403

    /**
     * One attempt's result: [httpCode] null means the request never got an HTTP answer (offline, timeout,
     * connection reset), which is always worth another try. Only a true validation answer (400, 404, 409, 422 and
     * the other 4xx outside [isQueueRetryableStatus]) stops the queue: the server read the alert and refused it,
     * and repeating the same body cannot change that, so the queue logs it rather than loop for a day.
     */
    fun outcome(httpCode: Int?, delivered: Boolean): Outcome = when {
        delivered -> Outcome.DELIVERED
        httpCode == null -> Outcome.RETRY
        isQueueRetryableStatus(httpCode) -> Outcome.RETRY
        else -> Outcome.REFUSED
    }
}
