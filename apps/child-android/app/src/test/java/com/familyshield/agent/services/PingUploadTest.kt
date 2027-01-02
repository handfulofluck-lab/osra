package com.familyshield.agent.services

import android.app.Application
import com.familyshield.agent.data.PairedPhone
import com.familyshield.agent.data.WaitingGate
import com.familyshield.agent.data.db.PendingPingEntity
import com.familyshield.agent.data.ownedBy
import com.familyshield.agent.network.dto.LocationPingBatchDto
import com.familyshield.agent.network.dto.LocationPingDto
import java.io.IOException
import java.time.Instant
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.annotation.Config

/** #1867: a long time offline must not end in an upload the server refuses. Synthetic positions, the real database. */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34], application = Application::class)
class PingUploadTest {

    private val start = 1_800_000_000_000L
    private val phone = PairedPhone(RuntimeEnvironment.getApplication()).also { runBlocking { it.pair("A") } }
    private val dao = phone.db.pendingPingDao()
    private val sent = mutableListOf<LocationPingDto>()
    private val log = mutableListOf<String>()

    private fun stored(numbers: List<Int>) = runBlocking {
        val owner = phone.settings.ownerForNewRowSync()!!
        dao.insertAll(numbers.map { PendingPingEntity(it.toLong(), 1.0, 2.0, 10f, start + it * 30_000L).ownedBy(owner, start) })
    }

    private fun live(at: Long) =
        OwnedPing(LocationPingDto(1.0, 2.0, 10f, Instant.ofEpochMilli(at).toString()), phone.settings.ownerForNewRowSync()!!, start)

    /** The server's rule: `PingBatchEnvelopeSchema` answers 400 above 500. */
    private class Server(val failFrom: Int = Int.MAX_VALUE) {
        val batches = mutableListOf<LocationPingBatchDto>()
        fun accept(batch: LocationPingBatchDto) {
            check(batch.pings.size <= 500) { "400" }
            if (batches.size >= failFrom) throw IOException("offline")
            batches += batch
        }
    }

    private fun send(fresh: List<OwnedPing>, server: Server) = runBlocking {
        WaitingPings(
            dao, phone.settings::resolveScanScopeDecision, { phone.settings.childId() to phone.settings.deviceId() },
            { batch, _ -> server.accept(batch) }, WaitingGate({ start }, { false }, { false }), { start + 100_000_000L }, { log += it },
        ).send(fresh, onSent = { sent += it })
    }

    /** Mutant: send everything in one request (the old code) and the server refuses it. */
    @Test
    fun `1,201 pings go up in three parts, each one once`() {
        val server = Server()
        stored((1..1_200).toList())
        assertEquals(WaitingPings.Outcome.SENT, send(listOf(live(start + 90_000_000L)), server))
        assertEquals(listOf(500, 500, 201), server.batches.map { it.pings.size })
        assertEquals(1_201, sent.map { it.timestamp }.toSet().size)
        assertEquals(0, runBlocking { dao.count() })
    }

    /** The lead's row (#2100). Mutant: sort inside each part only and the order across the parts is lost. */
    @Test
    fun `1,200 pings kept offline all arrive, in order from the newest, none twice`() {
        val server = Server()
        stored((1..1_200).shuffled(java.util.Random(1867)))
        send(emptyList(), server)
        val arrived = server.batches.flatMap { it.pings }.map { it.timestamp }
        assertEquals((1_200 downTo 1).map { Instant.ofEpochMilli(start + it * 30_000L).toString() }, arrived)
    }

    /** Mutant: oldest first and the parent watches the whole day arrive before the position of now. */
    @Test
    fun `the newest position is in the first part`() {
        val server = Server()
        val now = live(start + 90_000_000L)
        stored((1..700).toList())
        send(listOf(now), server)
        assertEquals(now.ping.timestamp, server.batches.first().pings.first().timestamp)
    }

    /** Mutant: report at the end only and a failure in part two sends part one again. */
    @Test
    fun `a failure in the second part leaves only the unsent pings`() {
        stored((1..700).toList())
        assertEquals(WaitingPings.Outcome.KEPT, send(emptyList(), Server(failFrom = 1)))
        assertEquals((201..700).map { Instant.ofEpochMilli(start + it * 30_000L).toString() }.toSet(), sent.map { it.timestamp }.toSet())
        val rest = runBlocking { dao.newestForScope(phone.settings.ownerForNewRowSync()!!.scope, 1_000) }
        assertEquals((200L downTo 1L).toList(), rest.map { it.id })
        assertTrue(log.last().endsWith("result=IOException"))
    }

    @Test
    fun `the log line has counts and ages and no place`() {
        fun row(at: Long) = PendingPingEntity(lat = 1.0, lng = 2.0, accuracyM = 10f, timestamp = at)
        val line = WaitingPings.logLine(listOf(row(start + 40_000L), row(start)), "ok", start + 100_000L)
        assertEquals("upload: pings=2 newest_age_s=60 oldest_age_s=100 result=ok", line)
        assertFalse(line.contains("lat"))
    }
}
