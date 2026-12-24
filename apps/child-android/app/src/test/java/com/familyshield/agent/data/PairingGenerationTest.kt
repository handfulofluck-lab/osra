package com.familyshield.agent.data

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertTrue
import org.junit.Test

/** Mutants killed: reusing a generation, notifying before advancing, or allowing one listener to stop the rest. */
class PairingGenerationTest {
    @Test
    fun `advance changes opaque value before listeners are notified`() {
        val generation = PairingGeneration()
        val first = generation.current()
        var observed: String? = null
        generation.addListener { observed = generation.current() }

        generation.advance()

        assertTrue(first.isNotBlank())
        assertNotEquals(first, generation.current())
        assertEquals(generation.current(), observed)
    }

    @Test
    fun `one failing listener does not retain other consumers`() {
        val generation = PairingGeneration()
        var calls = 0
        generation.addListener { error("consumer failed") }
        generation.addListener { calls += 1 }

        generation.advance()

        assertEquals(1, calls)
    }
}
