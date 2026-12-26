package com.familyshield.agent.social

import java.io.File
import org.junit.Assert.assertTrue
import org.junit.Test

/** Mutants killed: removing the producer, changing either occurrence ID, or dropping a lifecycle invalidation. */
class SocialCaptureStagedWiringTest {
    private val source = File("src/main/java/com/familyshield/agent/social/SocialCapture.kt").readText()

    @Test
    fun `producer runs before scan enqueue with the same capture occurrence ID`() {
        val loop = source.substringAfter("trackerAtCapture.newCapturesDurable").substringBefore("return")
        val staged = loop.indexOf("staged.onCapture(")
        val enqueue = loop.indexOf("queue.enqueueDurable(")

        assertTrue("staged producer must run in the capture loop", staged >= 0)
        assertTrue("staged producer must run before queue.enqueueDurable", staged in 0 until enqueue)
        val stagedCall = loop.substring(staged, enqueue)
        val queueCall = loop.substring(enqueue)
        assertTrue(stagedCall.contains("occurrenceId = assessed.occurrenceId"))
        assertTrue(queueCall.contains("occurrenceId = assessed.occurrenceId"))
    }

    @Test
    fun `Neon sink setter delegates to the staged producer`() {
        val setter = source.substringAfter("fun setStagedChatLineSink(").substringBefore("/**", "")

        assertTrue(setter.contains("staged.setSink(sink)"))
    }

    @Test
    fun `consent opt out pairing and service pause invalidate staged scopes`() {
        assertTrue(source.contains("staged.invalidateAll()"))
        assertTrue(source.contains("staged.retainOnly"))
        assertTrue(source.contains("settings.addPairingListener"))
        assertTrue(source.contains("staged.onPairingChanged()"))
        val paused = source.substringAfter("fun onMonitoringPaused()")

        assertTrue(paused.substringBefore("companion object").contains("staged.invalidateAll()"))
    }

    @Test
    fun `producer admission uses both build and active pairing gates`() {
        val build = source.indexOf("StagedCaptureGate.buildEligible(")
        val active = source.indexOf("StagedCaptureGate.allows(")
        assertTrue("production must reject before active pairing reads", build in 0 until active)
        assertTrue(source.contains("buildDebug = com.familyshield.agent.BuildConfig.DEBUG"))
        assertTrue(source.contains("builtInBaseUrl = com.familyshield.agent.BuildConfig.API_BASE"))
        assertTrue(source.contains("activeBaseUrl = settings.baseUrlSync()"))
        assertTrue(source.contains("paired = settings.mayCollectSync("))
        assertTrue(source.contains("consentPaused = consent.isPaused()"))
    }
}
