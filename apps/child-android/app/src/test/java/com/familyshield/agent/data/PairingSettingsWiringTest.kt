package com.familyshield.agent.data

import java.io.File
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

    @Test
    fun `settings exposes the current generation and listener registration`() {
        val source = File("src/main/java/com/familyshield/agent/data/AgentSettings.kt").readText()

        assertTrue(source.contains("fun pairingGenerationSync(): String? = pairingGeneration.current()"))
        assertTrue(source.contains("fun addPairingListener(listener: (childId: String?, deviceId: String?) -> Unit)"))
        assertTrue(source.contains("pairingGeneration.addListener { listener(childIdCache, deviceIdCache) }"))
    }
}
