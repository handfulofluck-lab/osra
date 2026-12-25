package com.familyshield.agent.data

import java.io.File
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

/** Source wiring complements PairingGenerationTest: removing either settings advance kills these rows. */
class PairingSettingsWiringTest {
    @Test
    fun `successful pairing and clearing both advance after identity state changes`() {
        val source = File("src/main/java/com/familyshield/agent/data/AgentSettings.kt").readText()
        val save = source.substringAfter("suspend fun savePairing(").substringBefore("suspend fun clearPairing()")
        val clear = source.substringAfter("suspend fun clearPairing()").substringBefore("Synchronous snapshot of the stored base URL")

        assertTrue(save.contains("pairingGeneration.advance()"))
        assertTrue(save.indexOf("pairingGeneration.advance()") > save.indexOf("tokenLoaded = true"))
        assertTrue(clear.contains("pairingGeneration.advance()"))
        assertTrue(clear.indexOf("pairingGeneration.advance()") > clear.indexOf("tokenLoaded = true"))
    }

    /** Mutant: save or clear without the lock, and an old answer can take effect in the middle of a new pairing. */
    @Test
    fun `a pairing is saved and cleared while no answer takes effect`() {
        val source = File("src/main/java/com/familyshield/agent/data/AgentSettings.kt").readText()
        fun signature(name: String) = source.substringAfter("suspend fun $name(").substringBefore("\n")
        val save = source.substringAfter("suspend fun savePairing(").substringBefore("suspend fun clearPairing()")
        assertTrue("this lock first, then the other one", save.contains("PairingGeneration.changes.withLock changes@{ transitionMutex.withLock {"))
        assertTrue(signature("clearPairing").endsWith("= PairingGeneration.changes.withLock { clearPairingHeld() }"))
        val callers = File("src/main/java").walk().filter { it.extension == "kt" && "clearPairingHeld()" in it.readText() }
        assertEquals("only the removal holds the lock itself", setOf("AgentSettings.kt", "DeviceUnlinker.kt"), callers.map { it.name }.toSet())
    }

    @Test
    fun `settings exposes the current generation and listener registration`() {
        val source = File("src/main/java/com/familyshield/agent/data/AgentSettings.kt").readText()

        assertTrue(source.contains("fun pairingGenerationSync(): String? = pairingGeneration.current()"))
        assertTrue(source.contains("fun addPairingListener(listener: (childId: String?, deviceId: String?) -> Unit)"))
        assertTrue(source.contains("pairingGeneration.addListener { listener(childIdCache, deviceIdCache) }"))
    }

    @Test
    fun `pairing and clearing both forget the installed-app fingerprint so the new device record gets the list`() {
        // Flip4, 11 Dec: the re-pair made a new device record with no app list, and the kept fingerprint held the
        // upload back for up to 24 h. Drop either removal and this row fails.
        val source = File("src/main/java/com/familyshield/agent/data/AgentSettings.kt").readText()
        val save = source.substringAfter("suspend fun savePairing(").substringBefore("suspend fun clearPairing()")
        val clear = source.substringAfter("suspend fun clearPairing()").substringBefore("Synchronous snapshot of the stored base URL")

        for (body in listOf(save, clear)) {
            assertTrue(body.contains("it.remove(KEY_INSTALLED_APPS_HASH)"))
            assertTrue(body.contains("it.remove(KEY_INSTALLED_APPS_REPORTED_AT)"))
        }
    }
}
