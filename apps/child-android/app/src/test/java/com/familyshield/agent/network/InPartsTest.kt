package com.familyshield.agent.network

import java.io.IOException
import kotlinx.coroutines.runBlocking
import okhttp3.ResponseBody.Companion.toResponseBody
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Test
import retrofit2.HttpException
import retrofit2.Response

/** One waiting row the server cannot take must not hold up the others. */
class InPartsTest {
    private val taken = mutableListOf<Int>()
    private val settled = mutableListOf<Int>()
    private var requests = 0

    private fun parts(answer: (List<Int>) -> Int) = InParts<Int>(
        max = 500,
        post = { rows ->
            requests++
            val code = answer(rows)
            if (code == 0) throw IOException("offline")
            if (code != 200) throw HttpException(Response.error<Any>(code, "".toResponseBody()))
            taken += rows
        },
        settle = { settled += it },
    )

    @Test
    fun `a long backlog goes out oldest first in requests of the size the server takes`() = runBlocking {
        val rows = (1..1_201).toList()
        assertTrue(parts { if (it.size <= 500) 200 else 400 }.send(rows))
        assertEquals(rows, taken)
        assertEquals(rows, settled)
        assertEquals(3, requests)
    }

    @Test
    fun `rows the server cannot take are given up and all others arrive in order`() = runBlocking {
        for (bad in listOf(setOf(1), setOf(250), setOf(500), setOf(1, 2), setOf(700, 701, 702, 1_200))) {
            taken.clear(); settled.clear(); requests = 0
            val rows = (1..1_200).toList()
            assertTrue("$bad", parts { part -> if (part.any { it in bad }) 400 else 200 }.send(rows))
            assertEquals("$bad", rows - bad, taken)
            assertEquals("$bad", rows, settled.sorted())
            assertTrue("$bad: $requests requests", requests <= 3 + bad.size * 20)
        }
    }

    @Test
    fun `a server that takes nothing costs no row and few requests`() = runBlocking {
        assertFalse(parts { 400 }.send((1..1_200).toList()))
        assertEquals(emptyList<Int>(), settled)
        assertTrue("$requests requests", requests <= 15)
        assertFalse("also a single row", parts { 400 }.send(listOf(1)))
        assertEquals(emptyList<Int>(), settled)
    }

    @Test
    fun `an answer that says nothing about the rows stops the run and keeps the rest`() {
        for (code in listOf(0, 401, 403, 408, 428, 429, 500, 503)) {
            taken.clear(); settled.clear(); requests = 0
            assertThrows("$code", Exception::class.java) {
                runBlocking { parts { if (it.first() == 1) 200 else code }.send((1..1_200).toList()) }
            }
            assertEquals("$code", (1..500).toList(), settled)
            assertEquals("$code", 2, requests)
        }
    }
}
