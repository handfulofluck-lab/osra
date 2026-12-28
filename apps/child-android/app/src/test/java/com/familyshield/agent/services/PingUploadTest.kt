package com.familyshield.agent.services

import com.familyshield.agent.data.db.PendingPingEntity
import com.familyshield.agent.network.dto.LocationPingBatchDto
import com.familyshield.agent.network.dto.LocationPingDto
import java.io.IOException
import java.time.Instant
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Test

/** #1867: a long time offline must not end in an upload the server refuses. Synthetic positions. */
class PingUploadTest {

    private val start = 1_800_000_000_000L

    private fun stored(count: Int) =
        (1..count).map { PendingPingEntity(it.toLong(), 1.0, 2.0, 10f, start + it * 30_000L) }.map(PingUpload::fromStore)

    private fun live(at: Long) = PingUpload.fromMemory(LocationPingDto(1.0, 2.0, 10f, Instant.ofEpochMilli(at).toString()))

    /** The server's rule: `PingBatchEnvelopeSchema` answers 400 above 500. */
    private class Server(val failFrom: Int = Int.MAX_VALUE) {
        val batches = mutableListOf<LocationPingBatchDto>()
        fun accept(batch: LocationPingBatchDto) {
            check(batch.pings.size <= 500) { "400" }
            if (batches.size >= failFrom) throw IOException("offline")
            batches += batch
        }
    }

    private fun send(items: List<PingUpload.Item>, server: Server, sent: MutableList<PingUpload.Item>, log: MutableList<String> = mutableListOf()) =
        runBlocking { PingUpload.send(items, { true }, { server.accept(it) }, { sent += it }, { start + 100_000_000L }, { log += it }) }

    /** Mutant: send everything in one request (the old code) and the server refuses it. */
    @Test
    fun `1,201 pings go up in three parts, each one once`() {
        val server = Server()
        val sent = mutableListOf<PingUpload.Item>()
        send(stored(1_200) + live(start + 90_000_000L), server, sent)
        assertEquals(listOf(500, 500, 201), server.batches.map { it.pings.size })
        assertEquals(1_201, sent.size)
        assertEquals((1L..1_200L).toSet(), sent.mapNotNull { it.storedId }.toSet())
    }

    /** The lead's row (#2100). Mutant: sort inside each part only and the order across the parts is lost. */
    @Test
    fun `1,200 pings kept offline all arrive, in order from the newest, none twice`() {
        val server = Server()
        send(stored(1_200).shuffled(java.util.Random(1867)), server, mutableListOf())
        val arrived = server.batches.flatMap { it.pings }.map { it.timestamp }
        assertEquals((1_200 downTo 1).map { Instant.ofEpochMilli(start + it * 30_000L).toString() }, arrived)
    }

    /** Mutant: oldest first and the parent watches the whole day arrive before the position of now. */
    @Test
    fun `the newest position is in the first part`() {
        val server = Server()
        val now = live(start + 90_000_000L)
        send(stored(700) + now, server, mutableListOf())
        assertEquals(now.ping, server.batches.first().pings.first())
    }

    /** Mutant: report at the end only and a failure in part two sends part one again. */
    @Test
    fun `a failure in the second part leaves only the unsent pings`() {
        val sent = mutableListOf<PingUpload.Item>()
        val log = mutableListOf<String>()
        assertThrows(IOException::class.java) { send(stored(700), Server(failFrom = 1), sent, log) }
        assertEquals((201L..700L).toSet(), sent.mapNotNull { it.storedId }.toSet())
        assertTrue(log.last().endsWith("result=IOException"))
    }

    @Test
    fun `the log line has counts and ages and no place`() {
        val line = PingUpload.logLine(listOf(live(start + 40_000L), live(start)), "ok", start + 100_000L)
        assertEquals("upload: pings=2 newest_age_s=60 oldest_age_s=100 result=ok", line)
        assertFalse(line.contains("lat"))
    }
}
