package com.familyshield.agent.sos

import android.app.AlarmManager
import android.app.Application
import android.content.Context
import android.os.SystemClock
import com.familyshield.agent.network.dto.AlertDto
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertSame
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config
import org.robolectric.shadows.ShadowAlarmManager.ScheduledAlarm

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34], application = Application::class)
class SosSecondWakeTest {

    private val context: Context get() = RuntimeEnvironment.getApplication()
    private val alarms: List<ScheduledAlarm>
        get() = shadowOf(context.getSystemService(AlarmManager::class.java)).scheduledAlarms

    private fun queued(key: String, retryIndex: Int = 0) = SosAlertCodec.Queued(
        AlertDto(
            childId = "child", deviceId = "device", severity = "critical", category = "sos",
            title = "SOS", body = "SOS", metadata = emptyMap(), dedupeKey = key,
        ),
        tappedAtMs = 1L,
        retryIndex = retryIndex,
    )

    private val sent = mutableListOf<SosAlertCodec.Queued>()
    private var withdrawn = 0

    private suspend fun wake(
        key: String,
        whileWaiting: () -> Unit = {},
        whileSending: () -> Unit = {},
    ) = SosSecondWake.wake(
        key = key,
        stored = { SosPendingStore.pending(context) },
        send = { sent += it; whileSending() },
        withdraw = { withdrawn++ },
        wait = { whileWaiting() },
    )

    @Before
    fun appStarts() {
        SosPendingStore.pending(context).forEach { SosPendingStore.remove(context, it.alert.dedupeKey) }
        SosReconnect.attach(context)
    }

    @Test
    fun `the app is closed while the SOS is stored - the alarm is already there`() = runBlocking {
        val closed = object : Error() {}
        val page = SosDelivery(
            pairing = { SosPairingStep.SEND },
            post = { error("not reached") },
            enqueue = { alert, tappedAtMs, _ ->
                SosPendingStore.save(context, SosAlertCodec.Queued(alert, tappedAtMs, retryIndex = 0))
                throw closed
            },
            finish = { _, _ -> error("not reached") },
        )
        assertSame(closed, runCatching { page.deliver(queued("a").alert, 1L, SosDeliveryProgress()) }.exceptionOrNull())
        assertEquals("a", shadowOf(alarms.single().operation).savedIntent.data?.schemeSpecificPart)
        wake("a")
        assertEquals(listOf("a"), sent.map { it.alert.dedupeKey })
    }

    @Test
    fun `a queued SOS has one alarm, soon enough that Android does not widen it`() {
        SosReconnect.armSecondWake("a")
        SosReconnect.armSecondWake("a")

        assertEquals(1, alarms.size)
        assertEquals(AlarmManager.ELAPSED_REALTIME_WAKEUP, alarms.single().type)
        val ahead = alarms.single().triggerAtTime - SystemClock.elapsedRealtime()
        assertTrue("$ahead ms ahead", ahead in 1..9_999)
    }

    @Test
    fun `two presses have an alarm each, and ending one keeps the other`() {
        // These two have the same hash code.
        SosReconnect.armSecondWake("sos:Aa")
        SosReconnect.armSecondWake("sos:BB")
        assertEquals(2, alarms.size)
        SosReconnect.finish("sos:Aa", delivered = false)
        assertEquals("sos:BB", shadowOf(alarms.single().operation).savedIntent.data?.schemeSpecificPart)
        SosReconnect.finish("sos:BB", delivered = true)
        assertTrue(alarms.isEmpty())
    }

    @Test
    fun `an SOS of an earlier start of the app ends its alarm too`() {
        SosSecondWake.arm(context, "earlier")
        SosReconnect.finish("earlier", delivered = false)
        assertTrue(alarms.isEmpty())
    }

    @Test
    fun `still waiting - the stored record goes out under its own key`() = runBlocking {
        SosPendingStore.save(context, queued("a"))
        wake("a")
        assertEquals(listOf("a"), sent.map { it.alert.dedupeKey })
        assertEquals(0, withdrawn)
    }

    @Test
    fun `gone before the alarm - nothing is sent`() = runBlocking {
        SosPendingStore.save(context, queued("a"))
        SosPendingStore.remove(context, "a")
        wake("a")
        assertTrue(sent.isEmpty())
    }

    @Test
    fun `gone while the timed job had its head start - nothing is sent`() = runBlocking {
        SosPendingStore.save(context, queued("a"))
        wake("a", whileWaiting = { SosPendingStore.remove(context, "a") })
        assertTrue(sent.isEmpty())
    }

    @Test
    fun `gone while it is handed over - it is taken back`() = runBlocking {
        SosPendingStore.save(context, queued("a"))
        wake("a", whileSending = { SosPendingStore.remove(context, "a") })
        assertEquals(1, withdrawn)
    }

    @Test
    fun `the alarm of one SOS never sends another one`() = runBlocking {
        SosPendingStore.save(context, queued("b"))
        wake("a")
        assertTrue(sent.isEmpty())
    }

    @Test
    fun `each failed attempt moves the one alarm to the next attempt`() {
        SosPendingStore.save(context, queued("a"))
        SosReconnect.armSecondWake("a")
        for (gap in listOf(10_000L, 20_000L, 60_000L)) {
            SosSecondWake.moveToNext(context, queued("a"), gap, nowMs = 1L)
            assertEquals(gap - 500L, alarms.single().triggerAtTime - SystemClock.elapsedRealtime())
        }
    }

    @Test
    fun `half an hour after the press only the timed jobs go on`() {
        SosPendingStore.save(context, queued("a"))
        val window = SosDeliveryPolicy.PERSISTENT_FRESH_WINDOW_MS
        SosSecondWake.moveToNext(context, queued("a"), 60_000L, nowMs = 1L + window)
        assertTrue(alarms.isEmpty())
        SosSecondWake.moveToNext(context, queued("a"), 60_000L, nowMs = window)
        assertEquals(1, alarms.size)
    }

    @Test
    fun `a date that jumps forward does not take the alarm from a fresh SOS`() {
        android.provider.Settings.Global.putInt(context.contentResolver, android.provider.Settings.Global.BOOT_COUNT, 3)
        val fresh = queued("a").copy(tap = SosTap.now(context)!!)
        SosPendingStore.save(context, fresh)
        SosSecondWake.moveToNext(context, fresh, 60_000L, nowMs = 1L + 48L * 60L * 60_000L)
        assertEquals(1, alarms.size)
    }

    @Test
    fun `the SOS ended while an attempt was failing - no alarm is left`() {
        SosPendingStore.save(context, queued("a"))
        SosReconnect.armSecondWake("a")
        SosPendingStore.remove(context, "a")
        SosReconnect.finish("a", delivered = true)
        SosSecondWake.moveToNext(context, queued("a"), 20_000L, nowMs = 1L)
        assertTrue(alarms.isEmpty())
    }

    @Test
    fun `moving the alarm of one press leaves the other press its own`() {
        listOf("sos:Aa", "sos:BB").forEach { SosPendingStore.save(context, queued(it)); SosReconnect.armSecondWake(it) }
        SosSecondWake.moveToNext(context, queued("sos:Aa"), 60_000L, nowMs = 1L)
        assertEquals(
            mapOf("sos:Aa" to 59_500L, "sos:BB" to 9_500L),
            alarms.associate {
                shadowOf(it.operation).savedIntent.data?.schemeSpecificPart to it.triggerAtTime - SystemClock.elapsedRealtime()
            },
        )
    }

    @Test
    fun `the timed job ran during its head start - the alarm sends nothing more`() = runBlocking {
        SosPendingStore.save(context, queued("a"))
        wake("a", whileWaiting = { SosPendingStore.advance(context, queued("a", retryIndex = 1)) })
        assertTrue(sent.isEmpty())
    }

    @Test
    fun `gaps after a second wake-up grow with the time since the press`() {
        assertEquals(
            listOf(10_000L, 13_000L, 26_000L, 60_000L, 60_000L, 60_000L),
            listOf(500L, 13_000L, 26_000L, 60_000L, 900_000L, -5_000L).map(SosDeliveryPolicy::wakeGapMs),
        )
    }
}
