package com.familyshield.agent.sos

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * #1405 (Codex/Ahmed): a load-shedding 503 must not lose the child's SOS.
 *
 * Faults these rows catch: a per-attempt key (the server would page twice), a key that changes with a
 * missing device id, retrying a terminal 4xx, or a retry budget with no end.
 */
class SosDeliveryPolicyTest {

    @Test
    fun `one tap keeps one identity across retries`() {
        val key = SosDeliveryPolicy.dedupeKey("dev-1", 1_798_000_000_000L)
        assertEquals("sos:dev-1:1798000000000", key)
        assertEquals(key, SosDeliveryPolicy.dedupeKey("dev-1", 1_798_000_000_000L))
    }

    @Test
    fun `a missing or blank device id still yields a stable key per tap`() {
        assertEquals("sos:unknown:42", SosDeliveryPolicy.dedupeKey(null, 42L))
        assertEquals("sos:unknown:42", SosDeliveryPolicy.dedupeKey("   ", 42L))
        assertEquals("sos:dev-1:42", SosDeliveryPolicy.dedupeKey("  dev-1 ", 42L))
    }

    @Test
    fun `only transient answers are retried`() {
        for (code in listOf(408, 429, 500, 502, 503, 504)) {
            assertTrue("$code is retryable", SosDeliveryPolicy.isRetryableStatus(code))
        }
        for (code in listOf(400, 401, 403, 404, 409, 422, 428)) {
            assertFalse("$code is terminal for this tap", SosDeliveryPolicy.isRetryableStatus(code))
        }
    }

    @Test
    fun `the retry budget is bounded and backs off`() {
        assertEquals(3, SosDeliveryPolicy.MAX_ATTEMPTS)
        assertEquals(2_000L, SosDeliveryPolicy.retryDelayMs(0))
        assertEquals(4_000L, SosDeliveryPolicy.retryDelayMs(1))
        assertNull(SosDeliveryPolicy.retryDelayMs(2))
    }
}
