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
 * move ([isRoutineCheckIn], kept in step with `infra/terraform/env/device_host.tf`); sign-in, pairing,
 * command acks and everything else stay on the main hostname.
 *
 * Fallback: if the device hostname fails (network error, or any response that lacks the API's
 * `X-OSRA-Update` header — such as an ALB/edge 404, 403, 502, 503 or captive-portal response), the same
 * request is retried once on the main hostname and the device hostname is skipped for [BACKOFF_MS].
 * Without the advertised header the phone behaves exactly as before.
 *
 * Must run after [DynamicBaseUrlInterceptor], so the request already carries the main host.
 */
class DeviceHostInterceptor(
    private val clock: () -> Long = { System.currentTimeMillis() },
    private val onRouteEvent: (String) -> Unit = {},
) : Interceptor {

    @Volatile private var deviceHost: String? = null
    @Volatile private var mainHostForDevice: String? = null
    @Volatile private var skipUntil: Long = 0

    override fun intercept(chain: Interceptor.Chain): Response {
        val request = chain.request()
        val mainHost = request.url.host
        val target = deviceHost
        val useDeviceHost = target != null &&
            mainHostForDevice == mainHost &&
            request.url.isHttps &&
            clock() >= skipUntil &&
            isRoutineCheckIn(request.method, request.url.pathSegments)

        if (!useDeviceHost) {
            return learn(chain.proceed(request), mainHost)
        }

        val routeTail = request.url.pathSegments.filter { it.isNotEmpty() }.takeLast(2).joinToString("/")
        val moved = request.newBuilder().url(request.url.newBuilder().host(target!!).build()).build()
        val response = try {
            chain.proceed(moved)
        } catch (e: IOException) {
            skipUntil = clock() + BACKOFF_MS
            onRouteEvent("device_host_fallback reason=io_error route=$routeTail")
            return learn(chain.proceed(request), mainHost)
        }
        if (response.header(API_MARKER_HEADER) == null) {
            // #1580: Any response without the API's marker header came from a load balancer, proxy, or edge
            // rather than our API (not only 404). Close it, back off, and retry once on the main host.
            val code = response.code
            response.close()
            skipUntil = clock() + BACKOFF_MS
            onRouteEvent("device_host_fallback reason=missing_api_marker code=$code route=$routeTail")
            return learn(chain.proceed(request), mainHost)
        }
        onRouteEvent("device_host_used code=${response.code} route=$routeTail")
        return response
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

        /** Only `devices.<main host>` is ever accepted. */
        fun acceptable(advertised: String, mainHost: String): Boolean =
            advertised == "devices.${mainHost.lowercase()}"

        /** The routine check-in routes the device hostname forwards. Pure, so the JVM tests pin it. */
        fun isRoutineCheckIn(method: String, pathSegments: List<String>): Boolean {
            val p = pathSegments.filter { it.isNotEmpty() }
            val m = method.uppercase()
            if (p.size < 2 || p[0] != "v1") return false
            return when {
                // /v1/devices/{id}/commands (GET), /v1/devices/{id}/{telemetry|activity|apps} (POST)
                p.size == 4 && p[1] == "devices" && p[3] == "commands" -> m == "GET"
                p.size == 4 && p[1] == "devices" && p[3] in setOf("telemetry", "activity", "apps") -> m == "POST"
                p.size == 3 && p[1] == "location" && p[2] == "ping" -> m == "POST"
                p.size == 3 && p[1] == "social" && p[2] in setOf("scan", "context") -> m == "POST"
                p.size == 3 && p[1] == "content" && p[2] in setOf("search-event", "youtube-watch") -> m == "POST"
                p.size == 3 && p[1] == "rules" -> m == "GET"
                p.size == 2 && p[1] == "blocklists" -> m == "GET"
                else -> false
            }
        }
    }
}
