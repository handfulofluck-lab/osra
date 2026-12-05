package com.familyshield.agent.sos

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * #1507: the 3 Dec failover degraded the API for ~5 minutes; the fast tries (3 over ~6 s) never reached it.
 *
 * Faults these rows catch: a queue that gives up inside a multi-minute outage, gaps that grow past a few minutes
 * while the SOS is fresh, a queue with no end, retrying a terminal 4xx for a day, a second page for one tap, and
 * jitter that could push a gap below WorkManager's floor.
 */
class SosPersistentRetryTest {

    @Test
    fun `gaps double from 10 s and hold at 60 s while the SOS is fresh`() {
        val gaps = (0..7).map { SosDeliveryPolicy.persistentDelayMs(it, sinceTapMs = 60_000L, jitter = 0.0) }
        assertEquals(listOf(10_000L, 20_000L, 40_000L, 60_000L, 60_000L, 60_000L, 60_000L, 60_000L), gaps)
        assertEquals(60_000L, SosDeliveryPolicy.persistentDelayMs(10_000, sinceTapMs = 0L, jitter = 0.0))
    }

    @Test
    fun `after half an hour the gap widens to 5 minutes`() {
        val old = SosDeliveryPolicy.PERSISTENT_FRESH_WINDOW_MS
        assertEquals(300_000L, SosDeliveryPolicy.persistentDelayMs(3, sinceTapMs = old, jitter = 0.0))
        assertEquals(60_000L, SosDeliveryPolicy.persistentDelayMs(3, sinceTapMs = old - 1, jitter = 0.0))
    }

    @Test
    fun `jitter stays within 20 percent and never below the 10 s floor`() {
        for (i in 0..10) {
            for (j in listOf(-1.0, -0.5, 0.0, 0.5, 1.0, -7.0, 7.0)) {
                val base = SosDeliveryPolicy.persistentDelayMs(i, sinceTapMs = 0L, jitter = 0.0)
                val gap = SosDeliveryPolicy.persistentDelayMs(i, sinceTapMs = 0L, jitter = j)
                assertTrue("gap $gap >= floor", gap >= SosDeliveryPolicy.PERSISTENT_FIRST_DELAY_MS)
                assertTrue("gap $gap within +/-20% of $base", gap <= base * 1.2 + 1 && gap >= minOf(base * 0.8, 10_000.0) - 1)
            }
        }
    }

    @Test
    fun `the queue keeps going for a day and then ends`() {
        val tap = 1_798_000_000_000L
        assertTrue(SosDeliveryPolicy.shouldKeepRetrying(tap + 5 * 60_000L, tap))
        assertTrue(SosDeliveryPolicy.shouldKeepRetrying(tap + SosDeliveryPolicy.PERSISTENT_GIVE_UP_AFTER_MS - 1, tap))
        assertFalse(SosDeliveryPolicy.shouldKeepRetrying(tap + SosDeliveryPolicy.PERSISTENT_GIVE_UP_AFTER_MS, tap))
        assertTrue("a clock set backwards is fresh, not expired", SosDeliveryPolicy.shouldKeepRetrying(tap - 60_000L, tap))
    }

    @Test
    fun `outcomes - success delivers and no HTTP answer retries`() {
        assertEquals(SosDeliveryPolicy.Outcome.DELIVERED, SosDeliveryPolicy.outcome(null, delivered = true))
        assertEquals(SosDeliveryPolicy.Outcome.RETRY, SosDeliveryPolicy.outcome(null, delivered = false))
    }

    @Test
    fun `an expired or rotated device token (401) is retried, never dropped`() {
        assertEquals(SosDeliveryPolicy.Outcome.RETRY, SosDeliveryPolicy.outcome(401, delivered = false))
        assertTrue(SosDeliveryPolicy.isQueueRetryableStatus(401))
    }

    @Test
    fun `a forbidden answer (403) is retried, never dropped`() {
        assertEquals(SosDeliveryPolicy.Outcome.RETRY, SosDeliveryPolicy.outcome(403, delivered = false))
        assertTrue(SosDeliveryPolicy.isQueueRetryableStatus(403))
    }

    @Test
    fun `a timeout (408) and a rate limit (429) are retried like a 5xx`() {
        for (code in listOf(408, 429, 500, 502, 503, 504)) {
            assertEquals("$code", SosDeliveryPolicy.Outcome.RETRY, SosDeliveryPolicy.outcome(code, delivered = false))
        }
    }

    @Test
    fun `only a true validation 4xx stops the queue`() {
        for (code in listOf(400, 404, 409, 413, 422)) {
            assertEquals("$code", SosDeliveryPolicy.Outcome.REFUSED, SosDeliveryPolicy.outcome(code, delivered = false))
        }
    }

    @Test
    fun `a token that expires mid-outage still ends in exactly one alert`() {
        // 503 for 3 minutes, then 401 until the app holds a fresh token at 6 minutes, then 200.
        val tap = 0L
        var stored = 0
        var now = tap + SosDeliveryPolicy.PERSISTENT_FIRST_DELAY_MS
        var retryIndex = 0
        var runs = 0
        while (SosDeliveryPolicy.shouldKeepRetrying(now, tap)) {
            runs += 1
            assertTrue("bounded number of runs ($runs)", runs < 100)
            val code = when {
                now < 3 * 60_000L -> 503
                now < 6 * 60_000L -> 401
                else -> 200
            }
            if (code == 200) stored += 1
            val outcome = SosDeliveryPolicy.outcome(if (code == 200) null else code, delivered = code == 200)
            if (outcome != SosDeliveryPolicy.Outcome.RETRY) break
            now += SosDeliveryPolicy.persistentDelayMs(retryIndex, now - tap, jitter = 0.0)
            retryIndex += 1
        }
        assertEquals(1, stored)
        assertTrue(now in 6 * 60_000L..7 * 60_000L)
    }

    @Test
    fun `a 5-minute 503 storm then recovery delivers exactly one alert, soon after recovery`() {
        for (jitter in listOf(-1.0, 0.0, 1.0)) {
            val result = simulate(outageMs = 5 * 60_000L, jitter = jitter)
            assertEquals("jitter=$jitter: one alert stored", 1, result.storedAlerts)
            assertTrue("jitter=$jitter: delivered after the outage", result.deliveredAtMs!! >= 5 * 60_000L)
            assertTrue(
                "jitter=$jitter: delivered within one capped gap of recovery (${result.deliveredAtMs} ms)",
                result.deliveredAtMs <= 5 * 60_000L + (SosDeliveryPolicy.PERSISTENT_MAX_DELAY_MS * 1.2).toLong(),
            )
        }
    }

    @Test
    fun `a 2-hour outage still delivers, once`() {
        val result = simulate(outageMs = 2 * 60 * 60_000L, jitter = 1.0)
        assertEquals(1, result.storedAlerts)
        assertTrue(result.deliveredAtMs!! <= 2 * 60 * 60_000L + (SosDeliveryPolicy.PERSISTENT_SLOW_DELAY_MS * 1.2).toLong())
    }

    @Test
    fun `an outage longer than a day ends the queue without a delivery`() {
        val result = simulate(outageMs = SosDeliveryPolicy.PERSISTENT_GIVE_UP_AFTER_MS + 60_000L, jitter = 0.0)
        assertEquals(0, result.storedAlerts)
        assertTrue("the chain ended", result.ended)
    }

    @Test
    fun `the tap time travels as an ISO instant, so a late SOS shows its age even with no fix`() {
        assertEquals(
            mapOf("tappedAt" to "2026-12-03T18:00:00Z"),
            SosDeliveryPolicy.tappedAtMetadata(1_796_320_800_000L),
        )
        assertEquals(mapOf("tappedAt" to "1970-01-01T00:00:00.042Z"), SosDeliveryPolicy.tappedAtMetadata(42L))
    }

    private data class SimResult(val storedAlerts: Int, val deliveredAtMs: Long?, val ended: Boolean)

    /**
     * The activity's fast tries (t = 0, 2 s, 6 s) and then the worker chain (first link at 10 s), against a server
     * that answers 503 until [outageMs] and 200 after, deduping on the alert's key the way `raiseAlertOnce` does.
     */
    private fun simulate(outageMs: Long, jitter: Double): SimResult {
        val tap = 0L
        val key = SosDeliveryPolicy.dedupeKey("dev-1", tap)
        val stored = mutableSetOf<String>()
        var posts = 0
        fun post(now: Long): Int {
            posts += 1
            if (now < outageMs) return 503
            stored += key
            return 200
        }
        // Fast tries in the activity.
        var now = tap
        var attempt = 0
        while (true) {
            val code = post(now)
            if (code == 200) return SimResult(stored.size, now, ended = true)
            val wait = SosDeliveryPolicy.retryDelayMs(attempt) ?: break
            attempt += 1
            now += wait
        }
        // Persistent queue.
        now = tap + SosDeliveryPolicy.PERSISTENT_FIRST_DELAY_MS
        var retryIndex = 0
        while (SosDeliveryPolicy.shouldKeepRetrying(now, tap)) {
            val code = post(now)
            when (SosDeliveryPolicy.outcome(if (code == 200) null else code, delivered = code == 200)) {
                SosDeliveryPolicy.Outcome.DELIVERED -> return SimResult(stored.size, now, ended = true)
                SosDeliveryPolicy.Outcome.REFUSED -> return SimResult(stored.size, null, ended = true)
                SosDeliveryPolicy.Outcome.RETRY -> {
                    now += SosDeliveryPolicy.persistentDelayMs(retryIndex, now - tap, jitter)
                    retryIndex += 1
                }
            }
            assertTrue("bounded number of posts", posts < 2_000)
        }
        return SimResult(stored.size, null, ended = true)
    }
}
