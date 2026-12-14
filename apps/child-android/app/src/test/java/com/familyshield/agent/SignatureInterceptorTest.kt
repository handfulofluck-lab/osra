package com.familyshield.agent

import com.familyshield.agent.network.SignatureInterceptor
import java.util.concurrent.TimeUnit
import okhttp3.Call
import okhttp3.Connection
import okhttp3.Interceptor
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.Protocol
import okhttp3.Request
import okhttp3.RequestBody.Companion.toRequestBody
import okhttp3.Response
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** Pure-JVM tests for the HMAC-SHA256 request signing helper (§12.3). */
class SignatureInterceptorTest {

    @Test
    fun `hmac matches the well-known test vector`() {
        // Reference vector: HMAC-SHA256(key="key") over the classic pangram.
        val hex = SignatureInterceptor.hmacSha256Hex(
            "key",
            "The quick brown fox jumps over the lazy dog".toByteArray(),
        )
        assertEquals(
            "f7bc83f430538424b13298e6aa6fb143ef4d59a14946175997479dbc2d1a3cd8",
            hex,
        )
    }

    @Test
    fun `signature is 64 lowercase hex chars even for an empty body`() {
        val hex = SignatureInterceptor.hmacSha256Hex("secret", ByteArray(0))
        assertEquals(64, hex.length)
        assertTrue(hex.matches(Regex("[0-9a-f]+")))
    }

    @Test
    fun `v2 signing string is timestamp dot nonce dot body, byte for byte`() {
        val bytes = SignatureInterceptor.signingBytes("1800000000", "0123456789abcdef0123456789abcdef", "{\"a\":1}".toByteArray())
        assertEquals("1800000000.0123456789abcdef0123456789abcdef.{\"a\":1}", String(bytes))
    }

    @Test
    fun `v2 signature matches the server's reference (HMAC over the signing string)`() {
        // Server reference: signV2("device-secret-1", body, {timestamp: 1800000000, nonce: "nonce-0123456789abcdef"})
        val body = "{\"childId\":\"child-1\",\"deviceId\":\"dev-1\",\"title\":\"x\"}".toByteArray()
        val hex = SignatureInterceptor.hmacSha256Hex(
            "device-secret-1",
            SignatureInterceptor.signingBytes("1800000000", "nonce-0123456789abcdef", body),
        )
        assertEquals("ce725cf93f36fb43a586bcae590b3faab54afa4976347b859c9ca9259c220508", hex)
    }

    @Test
    fun `nonces are 32 lowercase hex chars and unique`() {
        val a = SignatureInterceptor.newNonce()
        val b = SignatureInterceptor.newNonce()
        assertEquals(32, a.length)
        assertTrue(a.matches(Regex("[0-9a-f]+")))
        assertNotEquals(a, b)
    }

    @Test
    fun `different secrets produce different signatures`() {
        val body = "{}".toByteArray()
        assertNotEquals(
            SignatureInterceptor.hmacSha256Hex("secret-a", body),
            SignatureInterceptor.hmacSha256Hex("secret-b", body),
        )
    }

    @Test
    fun `intercept signs alerts internal, social scan, social context, and content search routes with v2 headers`() {
        val bodyJson = "{\"items\":[]}"
        val interceptor = SignatureInterceptor { "device-secret-1" }.apply {
            clock = { 1800000000L }
            nonceProvider = { "nonce-0123456789abcdef" }
        }
        for (path in listOf("v1/alerts/internal", "v1/social/scan", "v1/social/context", "v1/content/search-event", "v1/content/youtube-watch")) {
            val captured = runIntercept(interceptor, "https://api.staging.osratech.com/$path", bodyJson)
            assertEquals("1800000000", captured.header(SignatureInterceptor.HEADER_TIMESTAMP))
            assertEquals("nonce-0123456789abcdef", captured.header(SignatureInterceptor.HEADER_NONCE))
            val expectedSig = SignatureInterceptor.hmacSha256Hex(
                "device-secret-1",
                SignatureInterceptor.signingBytes("1800000000", "nonce-0123456789abcdef", bodyJson.toByteArray()),
            )
            assertEquals("must sign $path", expectedSig, captured.header(SignatureInterceptor.HEADER))
        }
    }

    @Test
    fun `suggestive site sends the path device and signs only the hostname body`() {
        // Mutant: omit the device header or derive it from the domain-only body.
        val body = """{"domain":"example.com"}"""
        val interceptor = SignatureInterceptor { "device-secret-1" }.apply {
            clock = { 1800000000L }
            nonceProvider = { "nonce-0123456789abcdef" }
        }
        val captured = runIntercept(
            interceptor, "https://api.staging.osratech.com/v1/devices/dev-1/suggestive-site-visit", body,
        )
        val expected = SignatureInterceptor.hmacSha256Hex(
            "device-secret-1",
            SignatureInterceptor.signingBytes("1800000000", "nonce-0123456789abcdef", body.toByteArray()),
        )
        assertEquals("dev-1", captured.header(SignatureInterceptor.HEADER_DEVICE_ID))
        assertEquals(expected, captured.header(SignatureInterceptor.HEADER))
    }

    @Test
    fun `intercept leaves non-internal device telemetry and rules unsigned`() {
        val interceptor = SignatureInterceptor { "device-secret-1" }
        for (path in listOf("v1/devices/dev-1/telemetry", "v1/devices/dev-1/activity", "v1/rules/child-1")) {
            val captured = runIntercept(interceptor, "https://api.staging.osratech.com/$path", "{}")
            assertNull("must not add HMAC header to $path", captured.header(SignatureInterceptor.HEADER))
            assertNull(captured.header(SignatureInterceptor.HEADER_TIMESTAMP))
            assertNull(captured.header(SignatureInterceptor.HEADER_NONCE))
        }
        assertFalse(SignatureInterceptor.shouldSign(listOf("v1", "devices", "dev-1", "telemetry")))
        assertNotNull(SignatureInterceptor.shouldSign(listOf("v1", "social", "scan")))
        // #1479: the context upload goes through the same authenticateInternalRequest as /scan.
        assertEquals(
            SignatureInterceptor.SignedRouteCode.SOCIAL_CONTEXT,
            SignatureInterceptor.classifySignedRoute(listOf("v1", "social", "context")),
        )
    }

    @Test
    fun `only staging update routing adds a device-bound proof to the command GET`() {
        // Mutants: sign the empty GET body or enable this signature for production.
        val poll = "https://api.staging.osratech.com/v1/devices/dev-1/commands?ack=1"
        val interceptor = SignatureInterceptor(signUpdateChannelPolls = true) { "local-test-secret" }.apply {
            clock = { 1800000000L }
            nonceProvider = { "nonce-0123456789abcdef" }
        }
        val captured = runIntercept(interceptor, poll, null)
        val expected = SignatureInterceptor.hmacSha256Hex(
            "local-test-secret",
            SignatureInterceptor.signingBytes(
                "1800000000", "nonce-0123456789abcdef", "commands-update-channel:dev-1".toByteArray(),
            ),
        )
        assertEquals(expected, captured.header(SignatureInterceptor.HEADER))
        assertNull(runIntercept(SignatureInterceptor { "local-test-secret" }, poll, null).header(SignatureInterceptor.HEADER))
        assertNull(runIntercept(interceptor, poll.replace("commands", "rules"), null).header(SignatureInterceptor.HEADER))
    }

    @Test
    fun `missing hmac secret notifies callback with fixed route code only and never leaks device identifiers`() {
        // Mutant 1: swallow null secret silently without calling onMissingSecret -> cold-start unsigned 401s stay invisible.
        // Mutant 2: pass raw URL segments into callback -> leaks deviceId on staging command polls (osra-security#128).
        val synthDeviceId = "dev-synth-9999"
        var nowSec = 1_800_000_000L
        val missingRoutes = mutableListOf<String>()
        val interceptor = SignatureInterceptor(
            signUpdateChannelPolls = true,
            onMissingSecret = { route -> missingRoutes.add(route.wire) },
        ) { null }.apply {
            clock = { nowSec }
        }

        val searchReq = runIntercept(interceptor, "https://api.staging.osratech.com/v1/content/search-event", "{}")
        assertNull(searchReq.header(SignatureInterceptor.HEADER))
        // Second call within 60 s on the same route must be rate-limited.
        nowSec += 10L
        runIntercept(interceptor, "https://api.staging.osratech.com/v1/content/search-event", "{}")
        val pollReq = runIntercept(interceptor, "https://api.staging.osratech.com/v1/devices/$synthDeviceId/commands?ack=1", null)
        assertNull(pollReq.header(SignatureInterceptor.HEADER))
        assertEquals(listOf("content_search_event", "devices_commands_update_proof"), missingRoutes)
        for (route in missingRoutes) {
            assertFalse("missing-secret route leaked device id: $route", route.contains(synthDeviceId))
        }
        // After 60 s window elapses, callback fires again.
        nowSec += SignatureInterceptor.MISSING_SECRET_LOG_INTERVAL_SECONDS
        runIntercept(interceptor, "https://api.staging.osratech.com/v1/content/search-event", "{}")
        assertEquals(listOf("content_search_event", "devices_commands_update_proof", "content_search_event"), missingRoutes)

        // Unsigned telemetry route must not trigger onMissingSecret (keeps the exact 3 entries above).
        runIntercept(interceptor, "https://api.staging.osratech.com/v1/devices/$synthDeviceId/telemetry", "{}")
        assertEquals(
            listOf("content_search_event", "devices_commands_update_proof", "content_search_event"),
            missingRoutes,
        )

        // Signed route with a valid secret must not trigger onMissingSecret.
        val presentMissing = mutableListOf<String>()
        val signedInterceptor = SignatureInterceptor(
            onMissingSecret = { route -> presentMissing.add(route.wire) },
        ) { "device-secret-1" }
        val signedReq = runIntercept(signedInterceptor, "https://api.staging.osratech.com/v1/content/search-event", "{}")
        assertNotNull(signedReq.header(SignatureInterceptor.HEADER))
        assertEquals(emptyList<String>(), presentMissing)
    }

    private fun runIntercept(interceptor: SignatureInterceptor, url: String, json: String?): Request {
        var seen: Request? = null
        val req = Request.Builder()
            .url(url)
            .apply { if (json != null) post(json.toRequestBody("application/json".toMediaType())) }
            .build()
        interceptor.intercept(object : Interceptor.Chain {
            override fun request(): Request = req
            override fun proceed(request: Request): Response {
                seen = request
                return Response.Builder()
                    .request(request)
                    .protocol(Protocol.HTTP_1_1)
                    .code(200)
                    .message("OK")
                    .build()
            }
            override fun connection(): Connection? = null
            override fun call(): Call = throw UnsupportedOperationException()
            override fun connectTimeoutMillis(): Int = 1000
            override fun withConnectTimeout(timeout: Int, unit: TimeUnit): Interceptor.Chain = this
            override fun readTimeoutMillis(): Int = 1000
            override fun withReadTimeout(timeout: Int, unit: TimeUnit): Interceptor.Chain = this
            override fun writeTimeoutMillis(): Int = 1000
            override fun withWriteTimeout(timeout: Int, unit: TimeUnit): Interceptor.Chain = this
        })
        return seen!!
    }
}
