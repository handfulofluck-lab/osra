package com.familyshield.agent.data

import com.familyshield.agent.enforcement.PackageFacts
import com.familyshield.agent.network.ApiService
import com.familyshield.agent.network.dto.RuleSetDto
import com.squareup.moshi.Moshi
import com.squareup.moshi.kotlin.reflect.KotlinJsonAdapterFactory
import java.io.File
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicReference
import kotlinx.coroutines.runBlocking
import okhttp3.ResponseBody.Companion.toResponseBody
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import org.mockito.Mockito
import retrofit2.HttpException
import retrofit2.Response

/**
 * An answer counts only for the pairing it was asked with. The real app runs the same in `LateAnswerInstrumentedTest`.
 *
 * Mutant: call the block in [whilePairedAs] without the comparison.
 */
class LateAnswerTest {

    private val settings: AgentSettings = Mockito.mock(AgentSettings::class.java)
    private val generation = AtomicReference("pairing-1")

    init {
        Mockito.`when`(settings.pairingGenerationSync()).thenAnswer { generation.get() }
    }

    @Test
    fun `an answer to the current pairing takes effect, and holds the next pairing back meanwhile`() = runBlocking {
        val result = settings.whilePairedAs("pairing-1") {
            assertTrue(PairingGeneration.changes.isLocked)
            "done"
        }
        assertEquals("done", result)
        assertFalse(PairingGeneration.changes.isLocked)
    }

    @Test
    fun `an answer to an earlier pairing changes nothing`() = runBlocking {
        generation.set("pairing-2")
        var ran = false
        assertNull(settings.whilePairedAs("pairing-1") { ran = true })
        assertFalse(ran)
    }

    /** The calls that [ConsentState] and the settings got from one rules read, with or without a new pairing meanwhile. */
    private fun rulesRead(pairedAgain: Boolean, answer: () -> RuleSetDto): List<String> = runBlocking {
        val api = Mockito.mock(ApiService::class.java)
        val consent = Mockito.mock(ConsentState::class.java)
        val childId = AtomicReference<String?>(null)
        val firstRead = CountDownLatch(1)
        Mockito.`when`(settings.childId()).thenAnswer { childId.get().also { firstRead.countDown() } }
        Mockito.`when`(settings.rulesJson()).thenReturn(null)
        Mockito.`when`(api.getRules("child-1")).thenAnswer {
            if (pairedAgain) generation.set("pairing-2")
            answer()
        }
        val repository = RuleRepository(
            api,
            settings,
            Moshi.Builder().addLast(KotlinJsonAdapterFactory()).build(),
            Mockito.mock(BlocklistStore::class.java),
            null,
            consent,
            Mockito.mock(PackageFacts::class.java),
        )
        assertTrue(firstRead.await(2, TimeUnit.SECONDS))
        childId.set("child-1")
        repository.refresh()
        val watched = setOf("onReadRefused", "onRulesRead", "saveRulesJson", "saveAppliedRulesVersion")
        (Mockito.mockingDetails(consent).invocations + Mockito.mockingDetails(settings).invocations)
            .map { it.method.name }.filter { it in watched }
    }

    private fun refused(): RuleSetDto = throw HttpException(Response.error<RuleSetDto>(428, "{}".toResponseBody()))

    @Test
    fun `a refused rules read reaches only the pairing it was asked with`() {
        assertEquals(listOf("onReadRefused"), rulesRead(pairedAgain = false) { refused() })
        assertEquals(emptyList<String>(), rulesRead(pairedAgain = true) { refused() })
    }

    @Test
    fun `good rules reach only the pairing they were asked with`() {
        assertEquals(
            listOf("onRulesRead", "saveRulesJson", "saveAppliedRulesVersion"),
            rulesRead(pairedAgain = false) { RuleSetDto(rulesVersion = 7) },
        )
        Mockito.clearInvocations(settings)
        assertEquals(emptyList<String>(), rulesRead(pairedAgain = true) { RuleSetDto(rulesVersion = 7) })
    }

    /** Mutant: read the pairing after the answer, and every answer looks current. */
    @Test
    fun `all three readers note the pairing before they ask`() {
        val readers = mapOf(
            "data/RuleRepository.kt" to ("suspend fun refresh()" to "api.getRules("),
            "commands/CommandPoller.kt" to ("suspend fun pollOnce()" to "fetchCommands(deviceId)"),
            "services/LocationService.kt" to ("suspend fun pollCommandsOnce()" to "fetchCommands(deviceId)"),
        )
        for ((file, marks) in readers) {
            val body = File("src/main/java/com/familyshield/agent/$file").readText().substringAfter(marks.first)
            val noted = body.indexOf("val asked = settings.pairingGenerationSync()")
            assertTrue(file, noted in 0 until body.indexOf(marks.second))
        }
    }
}
