package com.familyshield.agent.data

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

/**
 * Pure-JVM tests for [ColdStartSecretCache] (issue #1580).
 *
 * Every test states the mutant that would break it (AGENTS.md §3).
 */
class ColdStartSecretCache1580Test {

    @Test
    fun `hmac cache never caches null as loaded and heals after transient keystore failure`() {
        // Mutant: set `loaded = true` even when loader returns null -> second call returns null and never retries.
        var unreadable = true
        var reopens = 0
        var reads = 0
        val cache = ColdStartSecretCache(retryNullOnlyWhenUnreadable = false)

        val first = cache.getOrLoad(
            isStoreUnreadable = { unreadable },
            reopenIfUnreadable = {
                reopens++
                false
            },
            loader = {
                reads++
                null
            },
        )
        assertNull(first)
        assertEquals(1, reopens)
        assertEquals(1, reads)

        // Keystore recovers on the next signed request.
        val second = cache.getOrLoad(
            isStoreUnreadable = { unreadable },
            reopenIfUnreadable = {
                reopens++
                unreadable = false
                true
            },
            loader = {
                reads++
                "recovered-hmac-secret"
            },
        )
        assertEquals("recovered-hmac-secret", second)
        assertEquals(2, reopens)
        assertEquals(2, reads)

        // Once loaded with a real secret, subsequent calls hit the memory cache without extra I/O.
        val third = cache.getOrLoad(
            isStoreUnreadable = { unreadable },
            reopenIfUnreadable = {
                reopens++
                true
            },
            loader = {
                reads++
                "should-not-read"
            },
        )
        assertEquals("recovered-hmac-secret", third)
        assertEquals(2, reads)
    }

    @Test
    fun `hmac cache treats blank string as missing and retries`() {
        // Mutant: accept blank strings as loaded -> caches "" and skips retry.
        var reads = 0
        val cache = ColdStartSecretCache(retryNullOnlyWhenUnreadable = false)
        assertNull(cache.getOrLoad({ false }, { true }) { reads++; "   " })
        assertEquals("real-hmac", cache.getOrLoad({ false }, { true }) { reads++; "real-hmac" })
        assertEquals(2, reads)
    }

    @Test
    fun `device token cache caches null when store is readable so unpaired hot path does no repeat io`() {
        // Mutant: never cache null when store is readable -> reads increments on every accessibility check.
        var reads = 0
        val cache = ColdStartSecretCache(retryNullOnlyWhenUnreadable = true)

        assertNull(cache.getOrLoad({ false }, { true }) { reads++; null })
        assertNull(cache.getOrLoad({ false }, { true }) { reads++; "unexpected" })
        assertEquals(1, reads)
    }

    @Test
    fun `device token cache retries unreadable store after cooldown and heals without poisoning`() {
        // Mutant: set `loaded = true` when store is unreadable, or ignore cooldown on rapid hot-path calls.
        var now = 1_000L
        var unreadable = true
        var reopens = 0
        var reads = 0
        val cache = ColdStartSecretCache(
            retryNullOnlyWhenUnreadable = true,
            unreadableRetryCooldownMs = 5_000L,
            clockMs = { now },
        )

        // Cold-start failure while store is unreadable.
        assertNull(
            cache.getOrLoad(
                isStoreUnreadable = { unreadable },
                reopenIfUnreadable = { reopens++; false },
                loader = { reads++; null },
            ),
        )
        assertEquals(1, reopens)
        assertEquals(1, reads)

        // Inside the 5 s cooldown: fast return, no repeated blocking I/O on accessibility events.
        now = 4_000L
        assertNull(
            cache.getOrLoad(
                isStoreUnreadable = { unreadable },
                reopenIfUnreadable = { reopens++; false },
                loader = { reads++; null },
            ),
        )
        assertEquals(1, reopens)
        assertEquals(1, reads)

        // After the 5 s cooldown: retries, reopens the Keystore, and caches the recovered JWT.
        now = 6_000L
        val recovered = cache.getOrLoad(
            isStoreUnreadable = { unreadable },
            reopenIfUnreadable = { reopens++; unreadable = false; true },
            loader = { reads++; "recovered-jwt" },
        )
        assertEquals("recovered-jwt", recovered)
        assertEquals(2, reopens)
        assertEquals(2, reads)

        // Subsequent calls use the cached JWT with zero extra reads.
        now = 20_000L
        assertEquals(
            "recovered-jwt",
            cache.getOrLoad({ unreadable }, { reopens++; true }) { reads++; "ignored" },
        )
        assertEquals(2, reads)
    }

    @Test
    fun `setKnown records authoritative pairing save and explicit clearPairing`() {
        // Mutant: forget to mark loaded=true on savePairing or clearPairing -> triggers extra disk read.
        var reads = 0
        val cache = ColdStartSecretCache(retryNullOnlyWhenUnreadable = true)

        cache.setKnown("paired-jwt", authoritativeNull = false)
        assertEquals("paired-jwt", cache.getOrLoad({ false }, { true }) { reads++; "disk" })
        assertEquals(0, reads)

        cache.setKnown(null, authoritativeNull = true)
        assertNull(cache.getOrLoad({ false }, { true }) { reads++; "disk" })
        assertEquals(0, reads)
    }

    @Test
    fun `setKnown with non-authoritative null leaves hmac cache retryable`() {
        // Mutant: mark loaded=true when suspend hmacSecret() observes null -> cache stays poisoned.
        var reads = 0
        val cache = ColdStartSecretCache(retryNullOnlyWhenUnreadable = false)
        cache.setKnown(null, authoritativeNull = false)
        assertEquals("later-hmac", cache.getOrLoad({ false }, { true }) { reads++; "later-hmac" })
        assertEquals(1, reads)
    }
}
