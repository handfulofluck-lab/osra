package com.familyshield.agent

import com.familyshield.agent.network.SignatureInterceptor
import java.util.Date
import java.util.concurrent.TimeUnit
import kotlin.math.abs
import okhttp3.Call
import okhttp3.Connection
import okhttp3.Headers
import okhttp3.Interceptor
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.Protocol
import okhttp3.Request
import okhttp3.RequestBody.Companion.toRequestBody
import okhttp3.Response
import okhttp3.ResponseBody.Companion.toResponseBody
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

    /** A server that checks the signature and its time as the real one does, and says what time it is. */
    private class Server(var nowSec: Long, private val refuseWith: String? = null, private val withDate: Boolean = true) {
        val asked = mutableListOf<Request>()
        val bodies = mutableListOf<String>()

        fun answer(request: Request): Response {
            asked += request
            val ts = request.header(SignatureInterceptor.HEADER_TIMESTAMP)!!
            val body = okio.Buffer().also { request.body!!.writeTo(it) }.readByteArray()
            bodies += String(body)
            val right = SignatureInterceptor.hmacSha256Hex(
                "device-secret-1",
                SignatureInterceptor.signingBytes(ts, request.header(SignatureInterceptor.HEADER_NONCE)!!, body),
            )
            val body401 = when {
                refuseWith != null -> refuseWith
                abs(nowSec - ts.toLong()) > 300 -> STALE
                right != request.header(SignatureInterceptor.HEADER) -> WRONG_SIGNATURE
                else -> null
            }
            return Response.Builder().request(request).protocol(Protocol.HTTP_1_1).code(if (body401 == null) 201 else 401).message("")
                .body((body401 ?: "{}").toResponseBody())
                .apply { if (withDate) headers(Headers.Builder().set("Date", Date(nowSec * 1000)).build()) }.build()
        }
    }

    private fun send(interceptor: SignatureInterceptor, server: Server, url: String = "https://api.osratech.com/v1/alerts/internal"): Int =
        interceptor.intercept(chainOf(Request.Builder().url(url).post("{\"a\":1}".toRequestBody()).build(), server::answer)).code

    // Mutant: sign the repeat with the phone's clock, or don't keep the server's time for the next request.
    @Test
    fun `the timestamp follows the server's time, and the next message needs no repeat`() {
        for (off in listOf(-26 * 3600L, -301L, 301L, 26 * 3600L)) {
            val server = Server(1_800_000_000)
            var elapsed = 50_000L
            val interceptor = SignatureInterceptor { "device-secret-1" }.apply {
                clock = { server.nowSec + off }
                elapsedMs = { elapsed }
            }
            assertEquals("$off", 201, send(interceptor, server))
            assertEquals(2, server.asked.size)
            assertEquals(2, server.asked.map { it.header(SignatureInterceptor.HEADER_NONCE) }.toSet().size)
            assertEquals("the same message", 1, server.bodies.toSet().size)

            server.nowSec += 7_200
            elapsed += 7_200_000
            assertEquals(201, send(interceptor, server))
            assertEquals("$off", 3, server.asked.size)
        }
    }

    // Mutant: repeat after every 401 (K31), or trust an answer without HTTPS. The clocks differ in every case but one.
    @Test
    fun `any other refusal is not repeated, and reaches the caller whole`() {
        fun asked(server: Server, off: Long = 3_600, url: String = "https://api.osratech.com/v1/alerts/internal", says: String = STALE): Int {
            val interceptor = SignatureInterceptor { "device-secret-1" }.apply { clock = { server.nowSec + off }; elapsedMs = { 0 } }
            val answer = interceptor.intercept(chainOf(Request.Builder().url(url).post("{\"a\":1}".toRequestBody()).build(), server::answer))
            assertEquals(401, answer.code)
            assertEquals(says, answer.body!!.string())
            return server.asked.size
        }
        val others = listOf(
            WRONG_SIGNATURE,
            """{"error":"invalid_signature","reason":"replay"}""",
            """{"error":"invalid_signature"}""",
            """{"error":"unauthorized"}""",
            """{"error":"device_revoked"}""",
            """{"error":"stale_timestamp"}""",
            "",
        )
        for (says in others) assertEquals(says, 1, asked(Server(1_800_000_000, refuseWith = says), says = says))
        assertEquals("the clocks agree", 1, asked(Server(1_800_000_000, refuseWith = STALE), off = 0))
        assertEquals("no time in the answer", 1, asked(Server(1_800_000_000, withDate = false)))
        assertEquals("no HTTPS", 1, asked(Server(1_800_000_000), url = "http://api.osratech.com/v1/alerts/internal"))
        assertEquals("once, never in a circle", 2, asked(Server(1_800_000_000, refuseWith = STALE)))
    }

    private fun runIntercept(interceptor: SignatureInterceptor, url: String, json: String?): Request {
        var seen: Request? = null
        val req = Request.Builder()
            .url(url)
            .apply { if (json != null) post(json.toRequestBody("application/json".toMediaType())) }
            .build()
        interceptor.intercept(
            chainOf(req) { request ->
                seen = request
                Response.Builder()
                    .request(request)
                    .protocol(Protocol.HTTP_1_1)
                    .code(200)
                    .message("OK")
                    .build()
            },
        )
        return seen!!
    }

    private fun chainOf(req: Request, answer: (Request) -> Response): Interceptor.Chain =
        object : Interceptor.Chain {
            override fun request(): Request = req
            override fun proceed(request: Request): Response = answer(request)
            override fun connection(): Connection? = null
            override fun call(): Call = throw UnsupportedOperationException()
            override fun connectTimeoutMillis(): Int = 1000
            override fun withConnectTimeout(timeout: Int, unit: TimeUnit): Interceptor.Chain = this
            override fun readTimeoutMillis(): Int = 1000
            override fun withReadTimeout(timeout: Int, unit: TimeUnit): Interceptor.Chain = this
            override fun writeTimeoutMillis(): Int = 1000
            override fun withWriteTimeout(timeout: Int, unit: TimeUnit): Interceptor.Chain = this
        }

    private companion object {
        /** What `services/api/src/routes/alerts.ts` answers, see `lib/internalAuth.ts`. */
        const val STALE = """{"error":"invalid_signature","reason":"stale_timestamp"}"""
        const val WRONG_SIGNATURE = """{"error":"invalid_signature","reason":"invalid_signature"}"""
    }
}
