package com.familyshield.agent.network

import android.os.SystemClock
import java.nio.charset.StandardCharsets
import java.security.SecureRandom
import javax.crypto.Mac
import javax.crypto.spec.SecretKeySpec
import kotlin.math.abs
import okhttp3.Interceptor
import okhttp3.Request
import okhttp3.Response

/**
 * Signs internal/HMAC-authenticated API requests with the v2 signing contract (ADR-0014):
 *
 *   X-FamilyShield-Timestamp: unix seconds
 *   X-FamilyShield-Nonce:     32 hex chars, unique per request
 *   X-FamilyShield-Signature: HMAC-SHA256(secret, "<timestamp>.<nonce>.<body>")
 *
 * Endpoints requiring v2 HMAC (`authenticateInternalRequest` on the server):
 *  - `POST /v1/alerts/internal`
 *  - `POST /v1/social/scan`
 *  - `POST /v1/social/context` (#1479: was missing, so every context upload got 401 `missing_signature`)
 *  - `POST /v1/content/search-event`
 *  - `POST /v1/content/youtube-watch`
 *  - `POST /v1/devices/:id/suggestive-site-visit` (#1817)
 *
 * The server rejects a request whose timestamp is more than 5 minutes off its clock, and a nonce it
 * has already seen for this device — so a captured request cannot be replayed. The timestamp follows the server's time
 * ([serverTimeOf]). [secretProvider] returns the device HMAC secret, or null to send unsigned (e.g. not yet provisioned).
 */
class SignatureInterceptor(
    private val signUpdateChannelPolls: Boolean = false,
    private val onMissingSecret: (SignedRouteCode) -> Unit = {},
    private val secretProvider: () -> String?,
) : Interceptor {
    enum class SignedRouteCode(val wire: String) {
        ALERTS_INTERNAL("alerts_internal"),
        SOCIAL_SCAN("social_scan"),
        SOCIAL_CONTEXT("social_context"),
        CONTENT_SEARCH_EVENT("content_search_event"),
        CONTENT_YOUTUBE_WATCH("content_youtube_watch"),
        SUGGESTIVE_SITE_VISIT("suggestive_site_visit"),
        DEVICES_COMMANDS_UPDATE_PROOF("devices_commands_update_proof"),
        INTERNAL_OTHER("internal_other"),
    }

    // Overridable for tests only; the single-parameter constructor keeps the trailing-lambda call
    // sites (`SignatureInterceptor { settings.verifiedHmacSecretSync() }`) binding to `secretProvider`.
    internal var clock: () -> Long = { System.currentTimeMillis() / 1000 }
    internal var elapsedMs: () -> Long = { SystemClock.elapsedRealtime() }

    /** The server's time minus [elapsedMs], once the server has named it. Null: [clock] is used. */
    @Volatile private var serverAhead: Long? = null
    internal var nonceProvider: () -> String = { newNonce() }
    private val missingLogLock = Any()
    private val lastMissingLogSecByRoute = HashMap<SignedRouteCode, Long>()

    override fun intercept(chain: Interceptor.Chain): Response {
        val request = chain.request()
        val segments = request.url.pathSegments
        val updateProof = signUpdateChannelPolls && request.method == "GET" &&
            segments.size == 4 && segments[0] == "v1" && segments[1] == "devices" && segments[3] == "commands"
        val signedRoute = if (updateProof) {
            SignedRouteCode.DEVICES_COMMANDS_UPDATE_PROOF
        } else {
            classifySignedRoute(segments)
        }
        if (signedRoute == null) return chain.proceed(request)
        val secret = secretProvider()
        if (secret == null) {
            if (shouldEmitMissingLog(signedRoute, clock())) {
                onMissingSecret(signedRoute)
            }
            return chain.proceed(request)
        }
        val signedContent = if (updateProof) {
            "commands-update-channel:${segments[2]}".toByteArray(StandardCharsets.UTF_8)
        } else {
            val body = request.body ?: return chain.proceed(request)
            okio.Buffer().also(body::writeTo).readByteArray()
        }
        val first = serverAhead?.let { (it + elapsedMs()) / 1000 } ?: clock()
        val response = chain.proceed(signed(request, signedRoute, segments, secret, signedContent, first))
        val serverMs = serverTimeOf(response) ?: return response
        if (abs(serverMs / 1000 - first) < REPEAT_FROM_SECONDS) return response
        serverAhead = serverMs - elapsedMs()
        response.close()
        return chain.proceed(signed(request, signedRoute, segments, secret, signedContent, serverMs / 1000))
    }

    /** The server's time, when its answer names the timestamp as the reason, and only over HTTPS. */
    private fun serverTimeOf(response: Response): Long? {
        if (response.code != 401 || !response.request.url.isHttps) return null
        val reason = runCatching { STALE.containsMatchIn(response.peekBody(MAX_REFUSAL_BYTES).string()) }.getOrDefault(false)
        return if (reason) response.headers.getDate("Date")?.time else null
    }

    private fun signed(
        request: Request,
        signedRoute: SignedRouteCode,
        segments: List<String>,
        secret: String,
        content: ByteArray,
        unixSeconds: Long,
    ): Request {
        val timestamp = unixSeconds.toString()
        val nonce = nonceProvider()
        val signed = request.newBuilder()
            .header(HEADER, hmacSha256Hex(secret, signingBytes(timestamp, nonce, content)))
            .header(HEADER_TIMESTAMP, timestamp)
            .header(HEADER_NONCE, nonce)
        if (signedRoute == SignedRouteCode.SUGGESTIVE_SITE_VISIT) {
            val path = segments.filter { it.isNotEmpty() }
            signed.header(HEADER_DEVICE_ID, path[path.lastIndex - 1])
        }
        return signed.build()
    }

    private fun shouldEmitMissingLog(route: SignedRouteCode, nowSec: Long): Boolean = synchronized(missingLogLock) {
        val prev = lastMissingLogSecByRoute[route]
        if (prev != null && nowSec >= prev && nowSec - prev < MISSING_SECRET_LOG_INTERVAL_SECONDS) {
            return false
        }
        lastMissingLogSecByRoute[route] = nowSec
        true
    }

    companion object {
        const val MISSING_SECRET_LOG_INTERVAL_SECONDS: Long = 60L

        /** A little under the server's five minutes: the answer itself took time. */
        private const val REPEAT_FROM_SECONDS: Long = 240

        /** `{"error":"invalid_signature","reason":"stale_timestamp"}`: the only 401 that is about the timestamp. */
        private val STALE = Regex("\"reason\"\\s*:\\s*\"stale_timestamp\"")
        private const val MAX_REFUSAL_BYTES: Long = 1_024
        const val HEADER: String = "X-FamilyShield-Signature"
        const val HEADER_TIMESTAMP: String = "X-FamilyShield-Timestamp"
        const val HEADER_NONCE: String = "X-FamilyShield-Nonce"
        const val HEADER_DEVICE_ID: String = "X-Device-Id"

        private val random = SecureRandom()

        private val SIGNED_ENDPOINT_TAILS: Set<List<String>> = setOf(
            listOf("v1", "social", "scan"),
            listOf("v1", "social", "context"),
            listOf("v1", "content", "search-event"),
            listOf("v1", "content", "youtube-watch"),
        )

        /** Classifies a signed endpoint to a fixed [SignedRouteCode] (never emits dynamic path segments). */
        fun classifySignedRoute(pathSegments: List<String>): SignedRouteCode? {
            val clean = pathSegments.filter { it.isNotEmpty() }
            if (clean.size >= 3) {
                when (clean.takeLast(3)) {
                    listOf("v1", "alerts", "internal") -> return SignedRouteCode.ALERTS_INTERNAL
                    listOf("v1", "social", "scan") -> return SignedRouteCode.SOCIAL_SCAN
                    listOf("v1", "social", "context") -> return SignedRouteCode.SOCIAL_CONTEXT
                    listOf("v1", "content", "search-event") -> return SignedRouteCode.CONTENT_SEARCH_EVENT
                    listOf("v1", "content", "youtube-watch") -> return SignedRouteCode.CONTENT_YOUTUBE_WATCH
                }
            }
            val deviceVisit = clean.takeLast(4)
            if (deviceVisit.size == 4 && deviceVisit[0] == "v1" &&
                deviceVisit[1] == "devices" && deviceVisit[3] == "suggestive-site-visit"
            ) return SignedRouteCode.SUGGESTIVE_SITE_VISIT
            if ("internal" in clean) return SignedRouteCode.INTERNAL_OTHER
            return null
        }

        /** True for any route whose server handler enforces `authenticateInternalRequest`. */
        fun shouldSign(pathSegments: List<String>): Boolean = classifySignedRoute(pathSegments) != null

        /** The v2 signing string: `timestamp.nonce.` followed by the exact body bytes. */
        fun signingBytes(timestamp: String, nonce: String, body: ByteArray): ByteArray {
            val prefix = "$timestamp.$nonce.".toByteArray(StandardCharsets.UTF_8)
            return prefix + body
        }

        /** 16 random bytes as 32 lowercase hex chars. */
        fun newNonce(): String {
            val bytes = ByteArray(16)
            random.nextBytes(bytes)
            return bytes.joinToString("") { String.format("%02x", it) }
        }

        /** Returns the hex-encoded HMAC-SHA256 of [data] under [secret]. */
        fun hmacSha256Hex(secret: String, data: ByteArray): String {
            val mac = Mac.getInstance("HmacSHA256")
            mac.init(SecretKeySpec(secret.toByteArray(StandardCharsets.UTF_8), "HmacSHA256"))
            val digest = mac.doFinal(data)
            val sb = StringBuilder(digest.size * 2)
            for (b in digest) sb.append(String.format("%02x", b))
            return sb.toString()
        }
    }
}
