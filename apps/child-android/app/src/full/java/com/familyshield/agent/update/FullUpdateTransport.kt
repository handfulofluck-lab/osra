package com.familyshield.agent.update

import java.io.IOException
import java.io.InputStream
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.Response
import java.util.concurrent.TimeUnit

internal class FullUpdateTransport(private val endpoints: FullUpdateEndpoints) {
    private val client = OkHttpClient.Builder()
        .followRedirects(false)
        .followSslRedirects(false)
        .connectTimeout(10, TimeUnit.SECONDS)
        .readTimeout(30, TimeUnit.SECONDS)
        .callTimeout(5, TimeUnit.MINUTES)
        .build()

    fun <T> read(url: String, bytesLimit: Long, consume: (InputStream) -> T): T? {
        val initial = request(url)
        if (initial.code in REDIRECT_CODES) {
            val destination = initial.use { it.header("Location") }
            if (destination == null || !endpoints.acceptsRedirect(destination)) {
                throw UpdateTransportRefusal(UpdateRefusal.BAD_URL)
            }
            // Rebuild the request from scratch. Follow the allowlisted asset location once.
            return request(destination).use { readBody(it, bytesLimit, consume) }
        }
        return initial.use { readBody(it, bytesLimit, consume) }
    }

    private fun request(url: String): Response =
        client.newCall(Request.Builder().url(url).header("Accept-Encoding", "identity").build()).execute()

    private fun <T> readBody(response: Response, bytesLimit: Long, consume: (InputStream) -> T): T? {
        if (response.code in REDIRECT_CODES) throw UpdateTransportRefusal(UpdateRefusal.BAD_URL)
        if (response.code == 404) return null
        if (!response.isSuccessful) throw IOException("Update fetch failed: HTTP ${response.code}")
        val body = response.body ?: throw UpdateTransportRefusal(UpdateRefusal.BAD_MANIFEST)
        if (body.contentLength() > bytesLimit) throw UpdateTransportRefusal(UpdateRefusal.BAD_HASH)
        return body.byteStream().use(consume)
    }

    companion object {
        private val REDIRECT_CODES = setOf(301, 302, 303, 307, 308)
    }
}

internal class UpdateTransportRefusal(val reason: UpdateRefusal) : IOException()
