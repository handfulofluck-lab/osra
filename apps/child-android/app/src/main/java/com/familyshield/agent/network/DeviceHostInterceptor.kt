package com.familyshield.agent.network

import java.io.IOException
import okhttp3.Interceptor
import okhttp3.Response

/**
 * Sends routine check-ins to the device hostname, which has no WAF in front of it (#1398).
 *
 * The server advertises it in `X-OSRA-Device-Host` on every response when it serves one. This interceptor
 * learns it from any response, but accepts it only when it is exactly `devices.<the host this request
 * went to>`, so a response can never steer the phone to another server. Only the routine check-in routes
 * move ([classifyRoutineRoute], kept in step with `infra/terraform/env/device_host.tf`); sign-in, pairing,
 * command acks and everything else stay on the main hostname.
 *
 * Fallback (#1580):
 *  - On [IOException]: back off [BACKOFF_MS] and retry once on the main host.
 *  - On any response missing the API's `X-OSRA-Update` marker:
 *    - Idempotent `GET` requests always close the response, back off [BACKOFF_MS], and retry once on the main host.
 *    - Non-idempotent `POST` requests retry immediately ONLY when the status is a pre-forwarding edge/LB refusal
 *      ([PRE_FORWARD_REFUSAL_CODES]: 403, 404, 405, 421, 503) where the request never reached our API. On ambiguous
 *      non-marker `POST` statuses (e.g. 502, 504, 500, or a header-stripped 2xx), the interceptor activates backoff
 *      for subsequent requests without replaying the in-flight `POST`, preserving the single-write contract.
 *
 * Route diagnostics emit only fixed [RouteCode] wire names, status codes, and reason codes — never URL segments or IDs.
 *
 * Must run after [DynamicBaseUrlInterceptor], so the request already carries the main host.
 */
class DeviceHostInterceptor(
    private val onRouteEvent: (String) -> Unit = {},
    private val clock: () -> Long = { System.currentTimeMillis() },
) : Interceptor {

    enum class RouteCode(val wire: String) {
        DEVICES_COMMANDS("devices_commands"),
        DEVICES_TELEMETRY("devices_telemetry"),
        DEVICES_ACTIVITY("devices_activity"),
        DEVICES_APPS("devices_apps"),
        LOCATION_PING("location_ping"),
        SOCIAL_SCAN("social_scan"),
        SOCIAL_CONTEXT("social_context"),
        CONTENT_SEARCH_EVENT("content_search_event"),
        CONTENT_YOUTUBE_WATCH("content_youtube_watch"),
        RULES("rules"),
        BLOCKLISTS("blocklists"),
    }

    @Volatile private var deviceHost: String? = null
    @Volatile private var mainHostForDevice: String? = null
    @Volatile private var skipUntil: Long = 0
    private val usedLogLock = Any()
    private val lastUsedLogByRoute = HashMap<RouteCode, Long>()

    override fun intercept(chain: Interceptor.Chain): Response {
        val request = chain.request()
        val mainHost = request.url.host
        val target = deviceHost
        val routeCode = classifyRoutineRoute(request.method, request.url.pathSegments)
        val useDeviceHost = target != null &&
            mainHostForDevice == mainHost &&
            request.url.isHttps &&
            clock() >= skipUntil &&
            routeCode != null

        if (!useDeviceHost) {
            return learn(chain.proceed(request), mainHost)
        }

        val routeWire = routeCode!!.wire
        val moved = request.newBuilder().url(request.url.newBuilder().host(target!!).build()).build()
        val response = try {
            chain.proceed(moved)
        } catch (e: IOException) {
            skipUntil = clock() + BACKOFF_MS
            onRouteEvent("device_host_fallback reason=io_error route=$routeWire")
            return learn(chain.proceed(request), mainHost)
        }
        if (response.header(API_MARKER_HEADER) == null) {
            val code = response.code
            val canReplay = request.method.equals("GET", ignoreCase = true) || code in PRE_FORWARD_REFUSAL_CODES
            skipUntil = clock() + BACKOFF_MS
            if (canReplay) {
                response.close()
                onRouteEvent("device_host_fallback reason=missing_api_marker code=$code route=$routeWire")
                return learn(chain.proceed(request), mainHost)
            }
            onRouteEvent("device_host_backoff reason=ambiguous_non_marker code=$code route=$routeWire")
            return response
        }
        val now = clock()
        if (shouldEmitUsedLog(routeCode, now)) {
            onRouteEvent("device_host_used code=${response.code} route=$routeWire")
        }
        return response
    }

    private fun shouldEmitUsedLog(route: RouteCode, nowMs: Long): Boolean = synchronized(usedLogLock) {
        val prev = lastUsedLogByRoute[route]
        if (prev != null && nowMs >= prev && nowMs - prev < ROUTE_USED_LOG_INTERVAL_MS) {
            return false
        }
        lastUsedLogByRoute[route] = nowMs
        true
    }

    private fun learn(response: Response, mainHost: String): Response {
        val advertised = response.header(HEADER)?.trim()?.lowercase()
        if (advertised.isNullOrEmpty()) return response
        if (acceptable(advertised, mainHost)) {
            deviceHost = advertised
            mainHostForDevice = mainHost
        }
        return response
    }

    companion object {
        const val HEADER: String = "X-OSRA-Device-Host"
        const val API_MARKER_HEADER: String = "X-OSRA-Update"
        const val BACKOFF_MS: Long = 10 * 60 * 1000L
        const val ROUTE_USED_LOG_INTERVAL_MS: Long = 60 * 1000L

        /**
         * HTTP statuses that, when returned without [API_MARKER_HEADER], come from an edge/LB refusal before the
         * request is forwarded to our API container (so immediate replay of a `POST` cannot duplicate writes).
         */
        val PRE_FORWARD_REFUSAL_CODES: Set<Int> = setOf(403, 404, 405, 421, 503)

        /** Only `devices.<main host>` is ever accepted. */
        fun acceptable(advertised: String, mainHost: String): Boolean =
            advertised == "devices.${mainHost.lowercase()}"

        /** Classifies a routine check-in route to a fixed [RouteCode], or null when the route stays on the main host. */
        fun classifyRoutineRoute(method: String, pathSegments: List<String>): RouteCode? {
            val p = pathSegments.filter { it.isNotEmpty() }
            val m = method.uppercase()
            if (p.size < 2 || p[0] != "v1") return null
            return when {
                p.size == 4 && p[1] == "devices" && p[3] == "commands" && m == "GET" -> RouteCode.DEVICES_COMMANDS
                p.size == 4 && p[1] == "devices" && p[3] == "telemetry" && m == "POST" -> RouteCode.DEVICES_TELEMETRY
                p.size == 4 && p[1] == "devices" && p[3] == "activity" && m == "POST" -> RouteCode.DEVICES_ACTIVITY
                p.size == 4 && p[1] == "devices" && p[3] == "apps" && m == "POST" -> RouteCode.DEVICES_APPS
                p.size == 3 && p[1] == "location" && p[2] == "ping" && m == "POST" -> RouteCode.LOCATION_PING
                p.size == 3 && p[1] == "social" && p[2] == "scan" && m == "POST" -> RouteCode.SOCIAL_SCAN
                p.size == 3 && p[1] == "social" && p[2] == "context" && m == "POST" -> RouteCode.SOCIAL_CONTEXT
                p.size == 3 && p[1] == "content" && p[2] == "search-event" && m == "POST" -> RouteCode.CONTENT_SEARCH_EVENT
                p.size == 3 && p[1] == "content" && p[2] == "youtube-watch" && m == "POST" -> RouteCode.CONTENT_YOUTUBE_WATCH
                p.size == 3 && p[1] == "rules" && m == "GET" -> RouteCode.RULES
                p.size == 2 && p[1] == "blocklists" && m == "GET" -> RouteCode.BLOCKLISTS
                else -> null
            }
        }

        /** The routine check-in routes the device hostname forwards. Pure, so the JVM tests pin it. */
        fun isRoutineCheckIn(method: String, pathSegments: List<String>): Boolean =
            classifyRoutineRoute(method, pathSegments) != null
    }
}
