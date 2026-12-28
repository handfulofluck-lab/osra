package com.familyshield.agent.commands

import java.io.IOException
import kotlinx.coroutines.runBlocking
import okhttp3.Headers
import okhttp3.ResponseBody.Companion.toResponseBody
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import retrofit2.Response

class UpdateChannelPollTest {
    @Test
    fun `only a successful response with the exact test value selects test`() = runBlocking {
        // Mutants: accept any non-empty header, or only update the cache when a header is present.
        val recorded = mutableListOf<Boolean>()
        for (value in listOf("test", "stable", "Test", "", null)) {
            val headers = Headers.Builder().apply {
                if (value != null) add("X-OSRA-Update-Channel", value)
            }.build()
            pollWithUpdateChannel({ Response.success("commands", headers) }, recorded::add)
        }
        pollWithUpdateChannel({ Response.error<String>(503, "".toResponseBody()) }, recorded::add)
        assertEquals(listOf(true, false, false, false, false, false), recorded)
    }

    @Test
    fun `a failed fetch records stable before propagation`() = runBlocking {
        // Mutant: move the record call inside the successful fetch path and stale test survives.
        val recorded = mutableListOf<Boolean>()
        val failure = runCatching {
            pollWithUpdateChannel<String>({ throw IOException("offline") }, recorded::add)
        }.exceptionOrNull()
        assertTrue(failure is IOException)
        assertEquals(listOf(false), recorded)
    }
}
