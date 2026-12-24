package com.familyshield.agent.social

/**
 * #1580: Pure-JVM browser root gating and release-safe, strictly query-free stage diagnostic formatting for
 * [SearchCapture].
 *
 * No raw search text, URL, child ID, or device ID is ever accepted or emitted here (osra-security#123 / #1580).
 */
object SearchCaptureDiagPolicy {

    enum class CaptureSource(val wire: String) {
        BROWSER_LISTED("browser_listed"),
        BROWSER_LOOKALIKE("browser_lookalike"),
        BROWSER_HOST_ONLY("browser_host_only"),
        BROWSER_OMNIBOX_TERMS("browser_omnibox_terms"),
        YOUTUBE_APP("youtube_app"),
        GOOGLE_APP_DRAFT("google_app_draft"),
        GOOGLE_APP_RESULTS("google_app_results"),
        MONITORED_APP("monitored_app"),
        GENERIC_IN_APP("generic_in_app"),
    }

    enum class ElidedShape(val wire: String) {
        HOST_ONLY("host_only"),
        OMNIBOX("omnibox"),
        NONE("none"),
    }

    enum class SkipReason(val wire: String) {
        THROTTLED("throttled"),
        CONSENT_PAUSED("consent_paused"),
        ROOT_NULL("root_null"),
        ROOT_FOREIGN("root_foreign"),
        BAR_MISSING("no_bar"),
        BAR_FOCUSED("bar_focused"),
        NO_QUERY("no_query"),
        NO_DRAFT("no_draft"),
        NOT_CONFIRMED("not_confirmed"),
        SWITCH_OFF("switch_off"),
        DEDUPED("dedupe"),
        MISSING_IDS("ids_missing"),
    }

    enum class UploadDisposition(val wire: String) {
        COLLECTION_OFF("collection_off"),
        SAFE("safe"),
        ALERT("alert"),
        ALERT_THROTTLED("alert_throttled"),
        OK("ok"),
    }

    /** True only when [rootPkg] exactly matches [expectedPkg]; prevents foreign windows (IME/SystemUI) from eating reads. */
    fun isMatchingRootPackage(expectedPkg: String, rootPkg: String?): Boolean = rootPkg == expectedPkg

    /**
     * True while a previous matching browser read is still inside [intervalMs]. A backwards clock jump never wedges
     * the throttle.
     */
    fun shouldThrottleBrowserRead(lastReadAtMs: Long, nowMs: Long, intervalMs: Long): Boolean =
        nowMs >= lastReadAtMs && nowMs - lastReadAtMs < intervalMs

    /**
     * Classifies a successful `POST /v1/content/search-event` response into a fixed privacy-safe disposition code
     * (never logs any raw response text, query, or IDs).
     */
    fun classifyUploadDisposition(httpCode: Int, responseBody: String?): UploadDisposition {
        val body = responseBody.orEmpty()
        val compact = body.replace(Regex("\\s+"), "")
        if ("\"collected\":false" in compact) return UploadDisposition.COLLECTION_OFF
        if ("\"flagged\":true" in compact) {
            return if ("\"throttled\":true" in compact) {
                UploadDisposition.ALERT_THROTTLED
            } else {
                UploadDisposition.ALERT
            }
        }
        if ("\"flagged\":false" in compact) return UploadDisposition.SAFE
        return if (httpCode == 201) UploadDisposition.ALERT else UploadDisposition.OK
    }

    fun formatCaptured(
        engine: String,
        source: CaptureSource,
        rootTier: String? = null,
        fgOverride: Boolean = false,
    ): String {
        val sb = StringBuilder()
            .append("search_stage=captured engine=").append(sanitizeToken(engine))
            .append(" source=").append(source.wire)
        if (!rootTier.isNullOrBlank()) sb.append(" tier=").append(sanitizeToken(rootTier))
        if (fgOverride) sb.append(" fg_override=true")
        return sb.toString()
    }

    fun formatUploaded(
        engine: String,
        attempt: Int,
        httpCode: Int = 200,
        disposition: UploadDisposition = UploadDisposition.OK,
    ): String =
        "search_stage=uploaded engine=${sanitizeToken(engine)} attempt=$attempt code=$httpCode disposition=${disposition.wire}"

    fun formatUploadRefused(engine: String, httpCode: Int): String =
        "search_stage=upload_refused engine=${sanitizeToken(engine)} code=$httpCode"

    fun formatReadError(errorType: String): String =
        "search_stage=read_error error=${sanitizeToken(errorType)}"

    /**
     * #1819: counts-only diagnostic for elided address-bar attempts (`titles=N fields=M shape=host_only|omnibox|none`).
     * Never accepts or emits query text, titles, URLs, or IDs.
     */
    fun formatElidedProbe(
        pkg: String,
        shape: ElidedShape,
        titles: Int,
        fields: Int,
    ): String =
        "search_stage=elided_probe pkg=${sanitizeToken(pkg)} titles=${titles.coerceAtLeast(0)} fields=${fields.coerceAtLeast(0)} shape=${shape.wire}"

    fun formatUploadFailed(
        engine: String,
        attempt: Int,
        httpCode: Int? = null,
        errorType: String? = null,
    ): String {
        val sb = StringBuilder()
            .append("search_stage=upload_failed engine=").append(sanitizeToken(engine))
            .append(" attempt=").append(attempt)
        if (httpCode != null) sb.append(" code=").append(httpCode)
        if (!errorType.isNullOrBlank()) sb.append(" error=").append(sanitizeToken(errorType))
        return sb.toString()
    }

    fun formatUploadExhausted(engine: String, attempts: Int): String =
        "search_stage=upload_exhausted engine=${sanitizeToken(engine)} attempts=$attempts"

    fun formatSkipped(
        pkg: String,
        reason: SkipReason,
        suppressed: Int = 0,
        foreignPkg: String? = null,
    ): String {
        val sb = StringBuilder()
            .append("search_stage=skipped reason=").append(reason.wire)
            .append(" pkg=").append(sanitizeToken(pkg))
        if (reason == SkipReason.ROOT_FOREIGN && !foreignPkg.isNullOrBlank()) {
            sb.append(" foreign_pkg=").append(sanitizeToken(foreignPkg))
        }
        if (suppressed > 0) {
            sb.append(" suppressed=").append(suppressed)
        }
        return sb.toString()
    }

    /**
     * Keeps only safe identifier/package characters before the first query/whitespace delimiter so malformed inputs
     * can never inject query terms or URLs into release logcat.
     */
    internal fun sanitizeToken(raw: String): String {
        val prefix = raw.takeWhile { it.isLetterOrDigit() || it == '.' || it == '_' || it == '-' }
            .take(MAX_TOKEN_CHARS)
        return prefix.ifEmpty { "unknown" }
    }

    /**
     * Bounded per-key rate limiter for noisy skip diagnostics (1 line per stage per minute by default, reporting the
     * suppressed count on the next emitted line — #1580 logging proposal item 1).
     */
    class SkipLogThrottle(
        private val intervalMs: Long = DEFAULT_SKIP_LOG_INTERVAL_MS,
        private val maxKeys: Int = MAX_SKIP_KEYS,
    ) {
        data class Decision(val emit: Boolean, val suppressedSinceLast: Int)

        private data class Entry(var lastLoggedAt: Long, var suppressed: Int)

        private val lock = Any()
        private val entries = HashMap<String, Entry>()

        fun evaluate(key: String, nowMs: Long): Decision = synchronized(lock) {
            val existing = entries[key]
            if (existing != null && nowMs >= existing.lastLoggedAt && nowMs - existing.lastLoggedAt < intervalMs) {
                existing.suppressed += 1
                return Decision(emit = false, suppressedSinceLast = existing.suppressed)
            }
            val suppressed = existing?.suppressed ?: 0
            if (entries.size >= maxKeys && key !in entries) {
                entries.clear()
            }
            entries[key] = Entry(lastLoggedAt = nowMs, suppressed = 0)
            Decision(emit = true, suppressedSinceLast = suppressed)
        }

        fun shouldLog(key: String, nowMs: Long): Boolean = evaluate(key, nowMs).emit
    }

    const val DEFAULT_SKIP_LOG_INTERVAL_MS: Long = 60_000L
    private const val MAX_SKIP_KEYS: Int = 32
    private const val MAX_TOKEN_CHARS: Int = 64
}
