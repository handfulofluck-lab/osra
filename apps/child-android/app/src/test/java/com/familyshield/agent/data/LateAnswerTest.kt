package com.familyshield.agent.data

import com.familyshield.agent.enforcement.PackageFacts
import com.familyshield.agent.network.ApiService
import com.familyshield.agent.network.DeviceUnlinker
import com.familyshield.agent.network.UnlinkPolicy
import com.familyshield.agent.network.dto.RuleSetDto
import com.familyshield.agent.security.DeviceAdminManager
import com.familyshield.agent.security.ParentPinStore
import com.squareup.moshi.Moshi
import com.squareup.moshi.kotlin.reflect.KotlinJsonAdapterFactory
import java.io.File
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicReference
import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.sync.withLock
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

    /** What a removal did, in order. A new pairing starts while the old one is being cleared. */
    private fun removal(asked: String): Pair<Boolean, List<String>> = runBlocking {
        val done = mutableListOf<String>()
        val rules = Mockito.mock(RuleRepository::class.java)
        val admin = Mockito.mock(DeviceAdminManager::class.java)
        val scope = this
        Mockito.`when`(settings.clearPairingHeld()).thenAnswer {
            done += "pairing"
            scope.launch(start = CoroutineStart.UNDISPATCHED) { PairingGeneration.changes.withLock { done += "new pairing" } }
            Unit
        }
        Mockito.`when`(rules.forgetRules()).thenAnswer { done.add("rules").let { } }
        Mockito.`when`(admin.removeAdmin(false)).thenAnswer {
            done += "admin"
            null
        }
        val pin = Mockito.mock(ParentPinStore::class.java)
        DeviceUnlinker(Mockito.mock(android.content.Context::class.java), settings, rules, admin, pin).unlink(asked) to done
    }

    /** Mutant: take the lock for clearing the pairing only. */
    @Test
    fun `a new pairing waits for the last step of a removal`() {
        assertEquals(true to listOf("pairing", "rules", "admin", "new pairing"), removal("pairing-1"))
    }

    @Test
    fun `a removal of an earlier pairing touches nothing`() {
        generation.set("pairing-2")
        assertEquals(false to emptyList<String>(), removal("pairing-1"))
    }

    @Test
    fun `a new pairing needs two answers of its own`() {
        val policy = UnlinkPolicy(confirmAfterMs = 60_000L)
        assertFalse(policy.onDeviceRevoked(1_000L))
        assertTrue(policy.onDeviceRevoked(61_000L))
        policy.onUnlinkFinished()
        assertFalse(policy.isUnlinked())
        assertFalse(policy.onDeviceRevoked(62_000L))
        assertTrue(policy.onDeviceRevoked(122_000L))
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
