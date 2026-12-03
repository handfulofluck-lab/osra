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
}
