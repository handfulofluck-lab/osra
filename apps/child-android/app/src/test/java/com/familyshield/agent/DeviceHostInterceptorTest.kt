package com.familyshield.agent

import com.familyshield.agent.network.DeviceHostInterceptor
import java.io.IOException
import java.util.concurrent.TimeUnit
import okhttp3.Call
import okhttp3.Connection
import okhttp3.HttpUrl.Companion.toHttpUrl
import okhttp3.Interceptor
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.Protocol
import okhttp3.Request
import okhttp3.RequestBody.Companion.toRequestBody
import okhttp3.Response
import okhttp3.ResponseBody.Companion.toResponseBody
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/** #1398 / #1580: routine check-ins move to devices.<host> only when advertised, and fall back safely to the main host. */
class DeviceHostInterceptorTest {

    private class FakeChain(
        private val request: Request,
        private val handler: (Request) -> Response,
        val seen: MutableList<Request> = mutableListOf(),
    ) : Interceptor.Chain {
        override fun request(): Request = request
        override fun proceed(request: Request): Response { seen += request; return handler(request) }
        override fun connection(): Connection? = null
        override fun call(): Call = throw UnsupportedOperationException()
        override fun connectTimeoutMillis(): Int = 0
        override fun withConnectTimeout(timeout: Int, unit: TimeUnit): Interceptor.Chain = this
        override fun readTimeoutMillis(): Int = 0
        override fun withReadTimeout(timeout: Int, unit: TimeUnit): Interceptor.Chain = this
        override fun writeTimeoutMillis(): Int = 0
        override fun withWriteTimeout(timeout: Int, unit: TimeUnit): Interceptor.Chain = this
    }

    private fun resp(req: Request, code: Int = 200, headers: Map<String, String> = mapOf("X-OSRA-Update" to "none")): Response =
        Response.Builder().request(req).protocol(Protocol.HTTP_1_1).code(code).message("x")
            .apply { headers.forEach { (k, v) -> header(k, v) } }
            .body("{}".toResponseBody()).build()

    private fun get(path: String) = Request.Builder().url("https://api.example.test$path").get().build()

    private fun post(path: String) = Request.Builder()
        .url("https://api.example.test$path")
        .post("{}".toRequestBody("application/json".toMediaType()))
        .build()

    @Test
    fun `routine routes are recognised, parent and auth routes are not`() {
        val r = { m: String, p: String -> DeviceHostInterceptor.isRoutineCheckIn(m, p.toHttpUrl().pathSegments) }
        assertTrue(r("GET", "https://x/v1/devices/d1/commands"))
        assertTrue(r("POST", "https://x/v1/devices/d1/telemetry"))
        assertTrue(r("POST", "https://x/v1/location/ping"))
        assertTrue(r("POST", "https://x/v1/social/scan"))
        assertTrue(r("POST", "https://x/v1/content/search-event"))
        assertTrue(r("POST", "https://x/v1/content/youtube-watch"))
        assertTrue(r("GET", "https://x/v1/rules/c1"))
        assertTrue(r("GET", "https://x/v1/blocklists"))
        assertFalse(r("POST", "https://x/v1/devices/d1/commands/k1/ack"))
        assertFalse(r("PUT", "https://x/v1/rules/c1"))
        assertFalse(r("POST", "https://x/v1/devices/pair/claim"))
        assertFalse(r("POST", "https://x/v1/auth/login"))
        assertFalse(r("GET", "https://x/v1/devices/d1/commands/history"))
    }

    @Test
    fun `only devices dot main host is accepted`() {
        assertTrue(DeviceHostInterceptor.acceptable("devices.api.example.test", "api.example.test"))
        assertFalse(DeviceHostInterceptor.acceptable("devices.evil.test", "api.example.test"))
        assertFalse(DeviceHostInterceptor.acceptable("api.example.test", "api.example.test"))
    }

    @Test
    fun `learns the advertised host, then moves only routine calls`() {
        val i = DeviceHostInterceptor()
        val advertise = mapOf("X-OSRA-Update" to "none", "X-OSRA-Device-Host" to "devices.api.example.test")
        val first = FakeChain(get("/v1/devices/d1/commands"), { resp(it, headers = advertise) })
        i.intercept(first)
        assertEquals("api.example.test", first.seen.single().url.host)

        val second = FakeChain(get("/v1/devices/d1/commands"), { resp(it, headers = advertise) })
        i.intercept(second)
        assertEquals("devices.api.example.test", second.seen.single().url.host)

        val parent = FakeChain(get("/v1/devices/d1/commands/history"), { resp(it) })
        i.intercept(parent)
        assertEquals("api.example.test", parent.seen.single().url.host)
    }

    @Test
    fun `a forged header from another host is ignored`() {
        val i = DeviceHostInterceptor()
        i.intercept(FakeChain(get("/v1/blocklists"), { resp(it, headers = mapOf("X-OSRA-Device-Host" to "devices.evil.test")) }))
        val next = FakeChain(get("/v1/blocklists"), { resp(it) })
        i.intercept(next)
        assertEquals("api.example.test", next.seen.single().url.host)
    }

    @Test
    fun `network error or load-balancer 404 on the device host falls back and backs off`() {
        var now = 0L
        val i = DeviceHostInterceptor(clock = { now })
        val advertise = mapOf("X-OSRA-Update" to "none", "X-OSRA-Device-Host" to "devices.api.example.test")
        i.intercept(FakeChain(get("/v1/blocklists"), { resp(it, headers = advertise) }))

        val failing = FakeChain(get("/v1/blocklists"), { req ->
            if (req.url.host.startsWith("devices.")) throw IOException("down") else resp(req)
        })
        assertEquals(200, i.intercept(failing).code)
        assertEquals(listOf("devices.api.example.test", "api.example.test"), failing.seen.map { it.url.host })

        val during = FakeChain(get("/v1/blocklists"), { resp(it) })
        i.intercept(during)
        assertEquals("api.example.test", during.seen.single().url.host)

        now += DeviceHostInterceptor.BACKOFF_MS
        val albRefusal = FakeChain(get("/v1/blocklists"), { req ->
            if (req.url.host.startsWith("devices.")) resp(req, 404, headers = emptyMap()) else resp(req)
        })
        assertEquals(200, i.intercept(albRefusal).code)
        assertEquals(2, albRefusal.seen.size)

        now += DeviceHostInterceptor.BACKOFF_MS
        val apiNotFound = FakeChain(get("/v1/rules/c1"), { resp(it, 404) })
        assertEquals(404, i.intercept(apiNotFound).code)
        assertEquals(1, apiNotFound.seen.size)
    }

    @Test
    fun `post pre-forwarding refusals fall back once with single stored event and alert decision and ambiguous non-marker posts back off without duplicate write`() {
        // Mutant 1: restrict POST fallback to 404 only -> 403/503 edge refusals drop search-event / social-scan.
        // Mutant 2: replay ambiguous 502/504/200 non-marker POSTs -> double-writes SocialEvent and alert decision.
        var now = 0L
        val routeEvents = mutableListOf<String>()
        val i = DeviceHostInterceptor(onRouteEvent = { routeEvents.add(it) }, clock = { now })
        val advertise = mapOf("X-OSRA-Update" to "none", "X-OSRA-Device-Host" to "devices.api.example.test")
        i.intercept(FakeChain(get("/v1/blocklists"), { resp(it, headers = advertise) }))

        // Case A: pre-forwarding edge refusals (403, 503) never reach backend storage -> fallback writes exactly once.
        for ((path, edgeStatus) in listOf(
            "/v1/content/search-event" to 403,
            "/v1/social/scan" to 503,
        )) {
            var storedEvents = 0
            var alertDecisions = 0
            val chain = FakeChain(post(path), { req ->
                if (req.url.host.startsWith("devices.")) {
                    // Edge refused before forwarding: zero backend writes.
                    resp(req, edgeStatus, headers = emptyMap())
                } else {
                    storedEvents += 1
                    alertDecisions += 1
                    resp(req, 201)
                }
            })
            val out = i.intercept(chain)
            assertEquals(201, out.code)
            assertEquals(listOf("devices.api.example.test", "api.example.test"), chain.seen.map { it.url.host })
            assertEquals("exact 1 stored event for $path status=$edgeStatus", 1, storedEvents)
            assertEquals("exact 1 alert decision for $path status=$edgeStatus", 1, alertDecisions)
            now += DeviceHostInterceptor.BACKOFF_MS
        }

        // Case B: ambiguous non-marker POST responses (504 timeout / header-stripped 200) where backend already wrote ->
        // must NOT replay the in-flight POST (keeps storedEvents == 1, alertDecisions == 1), but must activate backoff.
        for (ambiguousStatus in listOf(504, 502, 200)) {
            var storedEvents = 0
            var alertDecisions = 0
            val chain = FakeChain(post("/v1/content/search-event"), { req ->
                storedEvents += 1
                alertDecisions += 1
                if (req.url.host.startsWith("devices.")) {
                    resp(req, ambiguousStatus, headers = emptyMap())
                } else {
                    resp(req, 201)
                }
            })
            val out = i.intercept(chain)
            assertEquals(ambiguousStatus, out.code)
            assertEquals(listOf("devices.api.example.test"), chain.seen.map { it.url.host })
            assertEquals("must not duplicate stored event on ambiguous status=$ambiguousStatus", 1, storedEvents)
            assertEquals("must not duplicate alert decision on ambiguous status=$ambiguousStatus", 1, alertDecisions)

            // Subsequent POST during backoff routes directly to main host.
            val nextChain = FakeChain(post("/v1/content/search-event"), { resp(it, 201) })
            assertEquals(201, i.intercept(nextChain).code)
            assertEquals(listOf("api.example.test"), nextChain.seen.map { it.url.host })
            now += DeviceHostInterceptor.BACKOFF_MS
        }

        // Case C: idempotent GET missing X-OSRA-Update falls back on any status (including 502 / captive-portal 200).
        val getFallback = FakeChain(get("/v1/rules/child-synth-8888"), { req ->
            if (req.url.host.startsWith("devices.")) resp(req, 502, headers = emptyMap()) else resp(req, 200)
        })
        assertEquals(200, i.intercept(getFallback).code)
        assertEquals(listOf("devices.api.example.test", "api.example.test"), getFallback.seen.map { it.url.host })
        now += DeviceHostInterceptor.BACKOFF_MS

        // Case D: genuine API error carrying X-OSRA-Update (429) must NOT fall back.
        val api429 = FakeChain(post("/v1/content/search-event"), { resp(it, 429) })
        assertEquals(429, i.intercept(api429).code)
        assertEquals(listOf("devices.api.example.test"), api429.seen.map { it.url.host })

        assertTrue(routeEvents.any { it == "device_host_fallback reason=missing_api_marker code=403 route=content_search_event" })
        assertTrue(routeEvents.any { it == "device_host_fallback reason=missing_api_marker code=503 route=social_scan" })
        assertTrue(routeEvents.any { it == "device_host_backoff reason=ambiguous_non_marker code=504 route=content_search_event" })
        assertTrue(routeEvents.any { it == "device_host_fallback reason=missing_api_marker code=502 route=rules" })
        assertTrue(routeEvents.any { it == "device_host_used code=429 route=content_search_event" })
    }

    @Test
    fun `route diagnostics emit only fixed route codes and never interpolate device or child identifiers`() {
        // Mutant: slice raw pathSegments into route log -> leaks deviceId or childId into release logcat (osra-security#128).
        var now = 0L
        val routeEvents = mutableListOf<String>()
        val i = DeviceHostInterceptor(onRouteEvent = { routeEvents.add(it) }, clock = { now })
        val advertise = mapOf("X-OSRA-Update" to "none", "X-OSRA-Device-Host" to "devices.api.example.test")
        i.intercept(FakeChain(get("/v1/blocklists"), { resp(it, headers = advertise) }))

        val synthDeviceId = "dev-synth-9999"
        val synthChildId = "child-synth-8888"

        i.intercept(FakeChain(get("/v1/devices/$synthDeviceId/commands"), { resp(it, 200) }))
        // Repeat within 60 s: device_host_used must be rate-limited (no log spam on routine polls).
        now += 10_000L
        i.intercept(FakeChain(get("/v1/devices/$synthDeviceId/commands"), { resp(it, 200) }))
        i.intercept(FakeChain(post("/v1/devices/$synthDeviceId/telemetry"), { resp(it, 200) }))
        i.intercept(FakeChain(get("/v1/rules/$synthChildId"), { req ->
            if (req.url.host.startsWith("devices.")) resp(req, 503, headers = emptyMap()) else resp(req, 200)
        }))

        assertEquals(3, routeEvents.size)
        assertEquals("device_host_used code=200 route=devices_commands", routeEvents[0])
        assertEquals("device_host_used code=200 route=devices_telemetry", routeEvents[1])
        assertEquals("device_host_fallback reason=missing_api_marker code=503 route=rules", routeEvents[2])
        for (line in routeEvents) {
            assertFalse("route event leaked device id: $line", line.contains(synthDeviceId))
            assertFalse("route event leaked child id: $line", line.contains(synthChildId))
        }
        // After 60 s window elapses, device_host_used emits again.
        now += DeviceHostInterceptor.BACKOFF_MS + DeviceHostInterceptor.ROUTE_USED_LOG_INTERVAL_MS
        i.intercept(FakeChain(get("/v1/devices/$synthDeviceId/commands"), { resp(it, 200) }))
        assertEquals(4, routeEvents.size)
        assertEquals("device_host_used code=200 route=devices_commands", routeEvents[3])
    }
}
