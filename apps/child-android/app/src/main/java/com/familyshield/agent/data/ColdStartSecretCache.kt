package com.familyshield.agent.data

/**
 * #1580: Thread-safe synchronous cold-start cache & decision helpers for Keystore-backed credentials
 * ([AgentSettings.hmacSecretSync], [AgentSettings.deviceTokenSync]).
 *
 * Pre-fix, a single transient null read at cold start set `hmacLoaded = true` (and `tokenLoaded = true`) permanently
 * for the life of the process. Because `hmacSecret()` has no callers in `src/main`, a poisoned null HMAC cache caused
 * every signed endpoint to go out unsigned and fail 401 until the process restarted.
 *
 * Contract:
 *  - A non-null, non-blank credential is cached and marks the cache loaded (zero repeat I/O).
 *  - When [retryNullOnlyWhenUnreadable] is `false` (HMAC secret on OkHttp I/O threads): a null/blank read NEVER marks
 *    the cache loaded; the next request retries (calling [reopenIfUnreadable] first when [isStoreUnreadable] is true).
 *  - When [retryNullOnlyWhenUnreadable] is `true` (device JWT on the hot `isPairedSync()` path): a null read while the
 *    store is readable caches `null` as loaded (genuinely unpaired phone — zero repeat blocking I/O on accessibility
 *    events). A null read while [isStoreUnreadable] is `true` leaves the cache retryable after
 *    [unreadableRetryCooldownMs] so it heals automatically once the Keystore recovers.
 *  - [setKnown] records an authoritative value from a suspend read, `savePairing`, or explicit `clearPairing`.
 */
internal class ColdStartSecretCache(
    private val retryNullOnlyWhenUnreadable: Boolean,
    private val unreadableRetryCooldownMs: Long = DEFAULT_UNREADABLE_RETRY_COOLDOWN_MS,
    private val clockMs: () -> Long = { System.currentTimeMillis() },
) {
    @Volatile private var cached: String? = null
    @Volatile private var loaded: Boolean = false
    @Volatile private var lastUnreadableAttemptMs: Long = Long.MIN_VALUE

    fun getOrLoad(
        isStoreUnreadable: () -> Boolean,
        reopenIfUnreadable: () -> Boolean,
        loader: () -> String?,
    ): String? {
        if (loaded) return cached
        synchronized(this) {
            if (loaded) return cached
            val now = clockMs()
            if (retryNullOnlyWhenUnreadable &&
                shouldSkipRetryInsideCooldown(lastUnreadableAttemptMs, now, unreadableRetryCooldownMs)
            ) {
                return cached
            }
            if (isStoreUnreadable()) {
                reopenIfUnreadable()
            }
            val value = loader()?.takeIf { it.isNotBlank() }
            cached = value
            val unreadableNow = isStoreUnreadable()
            loaded = shouldMarkLoaded(value, retryNullOnlyWhenUnreadable, unreadableNow)
            lastUnreadableAttemptMs = if (retryNullOnlyWhenUnreadable && value == null && unreadableNow) {
                now
            } else {
                Long.MIN_VALUE
            }
            return value
        }
    }

    /** Records an authoritative value from a suspend read, `savePairing`, or explicit `clearPairing`. */
    fun setKnown(value: String?, authoritativeNull: Boolean) {
        synchronized(this) {
            val clean = value?.takeIf { it.isNotBlank() }
            cached = clean
            loaded = clean != null || authoritativeNull
            lastUnreadableAttemptMs = Long.MIN_VALUE
        }
    }

    companion object {
        const val DEFAULT_UNREADABLE_RETRY_COOLDOWN_MS: Long = 5_000L

        /**
         * True when [value] should mark the cold-start cache loaded. A non-blank value always marks loaded; a null/blank
         * value marks loaded ONLY when [retryNullOnlyWhenUnreadable] is true and the secure store is readable (genuinely
         * unpaired phone, not a transient Keystore failure).
         */
        fun shouldMarkLoaded(
            value: String?,
            retryNullOnlyWhenUnreadable: Boolean,
            isStoreUnreadable: Boolean,
        ): Boolean {
            if (!value.isNullOrBlank()) return true
            return retryNullOnlyWhenUnreadable && !isStoreUnreadable
        }

        /** True while an unreadable-store retry is still inside its cooldown window (backwards clock never wedges). */
        fun shouldSkipRetryInsideCooldown(
            lastUnreadableAttemptMs: Long,
            nowMs: Long,
            cooldownMs: Long = DEFAULT_UNREADABLE_RETRY_COOLDOWN_MS,
        ): Boolean =
            lastUnreadableAttemptMs != Long.MIN_VALUE &&
                nowMs >= lastUnreadableAttemptMs &&
                nowMs - lastUnreadableAttemptMs < cooldownMs
    }
}
