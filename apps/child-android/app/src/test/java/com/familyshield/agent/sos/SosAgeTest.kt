package com.familyshield.agent.sos

import android.content.Context
import com.familyshield.agent.network.dto.AlertDto
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import org.mockito.Mockito

/**
 * #2027: a waiting SOS is thrown away 24 hours after the press, and a wrong date must not bring that forward.
 *
 * Mutants: take the age from the date only; ignore the start count; let the reconnect decide by the date.
 */
class SosAgeTest {

    private val day = SosDeliveryPolicy.PERSISTENT_GIVE_UP_AFTER_MS
    private val tenMinutes = 10 * 60_000L
    private val pressed = 1_798_000_000_000L
    private val tap = SosTap(elapsedMs = 5_000_000L, bootCount = 7)
    private val key = "sos:dev-1:age"
    private val progress = SosDeliveryProgress()

    private fun queued(tap: SosTap?) = SosAlertCodec.Queued(
        alert = AlertDto(
            childId = "child-1",
            deviceId = "dev-1",
            severity = "critical",
            category = "sos",
            title = "SOS from Pixel",
            body = "Your child pressed the SOS button",
            metadata = mapOf("deviceId" to "dev-1"),
            dedupeKey = key,
        ),
        tappedAtMs = pressed,
        retryIndex = 3,
        tap = tap,
    )

    /** What a later run of the worker finds: once through WorkManager's data, once through the copy on disk. */
    private fun readAgain(queued: SosAlertCodec.Queued): List<SosAlertCodec.Queued> {
        val flat = SosAlertCodec.encode(queued)
        return listOf(flat, SosPendingRecord.decode(SosPendingRecord.encode(flat))).map { SosAlertCodec.decode(it)!! }
    }

    @After
    fun clear() = SosReconnect.finish(key, delivered = false)

    @Test
    fun `worker - ten minutes old with the date two days ahead is kept, with the same key and pace`() {
        for (again in readAgain(queued(tap))) {
            val age = again.ageMs(pressed + tenMinutes + 2 * day, tap.elapsedMs + tenMinutes, 7)
            assertEquals(tenMinutes, age)
            assertTrue(SosDeliveryPolicy.shouldKeepRetrying(age))
            assertEquals(60_000L, SosDeliveryPolicy.persistentDelayMs(again.retryIndex, age, jitter = 0.0))
            assertEquals(key, again.alert.dedupeKey)
        }
    }

    @Test
    fun `reconnect - ten minutes old with the date two days ahead is sent, with the same key`() {
        for (again in readAgain(queued(tap))) {
            assertEquals(key, wake(again, pressed + tenMinutes + 2 * day, tap.elapsedMs + tenMinutes, 7))
            assertEquals(SosDeliveryProgress.Status.QUEUED, progress.status.value)
        }
    }

    @Test
    fun `reconnect - a day old by the clock since the start ends, whatever the date says`() {
        assertNull(wake(queued(tap), pressed + tenMinutes, tap.elapsedMs + day, 7))
        assertEquals(SosDeliveryProgress.Status.FAILED, progress.status.value)
    }

    @Test
    fun `just under 24 hours is kept and exactly 24 hours ends`() {
        fun keeps(elapsed: Long) =
            SosDeliveryPolicy.shouldKeepRetrying(queued(tap).ageMs(pressed, tap.elapsedMs + elapsed, 7))
        assertTrue(keeps(day - 1))
        assertFalse(keeps(day))
    }

    @Test
    fun `after a restart, without a start count, or for an older record the date decides`() {
        // The clock since the start would say ten minutes in every one of these.
        val elapsed = tap.elapsedMs + tenMinutes
        val cases = listOf(queued(tap) to 8, queued(tap) to null, queued(null) to 7)
        for ((sos, bootCount) in cases) {
            assertTrue(SosDeliveryPolicy.shouldKeepRetrying(sos.ageMs(pressed + day - 1, elapsed, bootCount)))
            assertFalse(SosDeliveryPolicy.shouldKeepRetrying(sos.ageMs(pressed + day, elapsed, bootCount)))
            // "It arrived late" keeps its own rule: it is never said from the date.
            assertNull(sos.tap?.waitedMs(elapsed, bootCount))
        }
    }

    /** The key that went out when the internet came back, or null when the SOS was ended instead. */
    private fun wake(sos: SosAlertCodec.Queued, nowMs: Long, nowElapsedMs: Long, bootCount: Int?): String? {
        val context = Mockito.mock(Context::class.java)
        Mockito.`when`(context.applicationContext).thenReturn(context)
        SosReconnect.track(context, sos, progress)
        val sent = CountDownLatch(1)
        var sentKey: String? = null
        SosReconnect.wake(ageMs = { it.ageMs(nowMs, nowElapsedMs, bootCount) }) {
            sentKey = it.alert.dedupeKey
            sent.countDown()
        }
        if (progress.status.value == SosDeliveryProgress.Status.FAILED) return null
        assertTrue("sent on reconnect", sent.await(5, TimeUnit.SECONDS))
        return sentKey
    }
}
