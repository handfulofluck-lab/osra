package com.familyshield.agent

import com.familyshield.agent.network.DeviceHostInterceptor
import java.io.IOException
import java.util.concurrent.TimeUnit
import okhttp3.Call
import okhttp3.Connection
import okhttp3.HttpUrl.Companion.toHttpUrl
import okhttp3.Interceptor
import okhttp3.Protocol
import okhttp3.Request
import okhttp3.Response
import okhttp3.ResponseBody.Companion.toResponseBody
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/** #1398: routine check-ins move to devices.<host> only when advertised, and fall back to the main host. */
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

    @Test
    fun `routine routes are recognised, parent and auth routes are not`() {
        val r = { m: String, p: String -> DeviceHostInterceptor.isRoutineCheckIn(m, p.toHttpUrl().pathSegments) }
        assertTrue(r("GET", "https://x/v1/devices/d1/commands"))
        assertTrue(r("POST", "https://x/v1/devices/d1/telemetry"))
        assertTrue(r("POST", "https://x/v1/location/ping"))
        assertTrue(r("POST", "https://x/v1/social/scan"))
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
        val i = DeviceHostInterceptor { now }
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
}
