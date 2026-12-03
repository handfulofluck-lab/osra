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
 * Fallback: if the device hostname fails (network error, or a 404 that came from the load balancer and not
 * the API, which is told apart by the API's `X-OSRA-Update` header), the same request is retried once on
 * the main hostname and the device hostname is skipped for [BACKOFF_MS]. Without the header the phone
 * behaves exactly as before.
 *
 * Must run after [DynamicBaseUrlInterceptor], so the request already carries the main host.
 */
class DeviceHostInterceptor(
    private val clock: () -> Long = { System.currentTimeMillis() },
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

        val moved = request.newBuilder().url(request.url.newBuilder().host(target!!).build()).build()
        val response = try {
            chain.proceed(moved)
        } catch (e: IOException) {
            skipUntil = clock() + BACKOFF_MS
            return learn(chain.proceed(request), mainHost)
        }
        if (response.code == 404 && response.header(API_MARKER_HEADER) == null) {
            // The load balancer refused the route: our list and the server's disagree. Use the main host.
            response.close()
            skipUntil = clock() + BACKOFF_MS
            return learn(chain.proceed(request), mainHost)
        }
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
