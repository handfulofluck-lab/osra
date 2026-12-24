package com.familyshield.agent.data

import android.content.Context
import android.content.SharedPreferences
import com.familyshield.agent.enforcement.PackageFacts
import com.familyshield.agent.network.ApiService
import com.familyshield.agent.network.dto.RuleSetDto
import com.squareup.moshi.Moshi
import com.squareup.moshi.kotlin.reflect.KotlinJsonAdapterFactory
import java.io.File
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import org.mockito.Mockito

/**
 * #2024: the phone stops and starts with the family's plan. What a green run does not mean: that a real phone released
 * a lock or sent an SOS during a pause. Those are phone rows.
 *
 * Mutants: accept "paused" without a higher version; let an old "running" lower the version, or "paused" raise it; keep the empty rules of a late "paused"; treat a missing field as
 * "running"; let a 2xx poll end a plan pause; let a plan pause count as withdrawn consent; keep the pause for a new
 * pairing; apply an answer from an earlier pairing; leave a countdown running.
 */
class PlanPauseTest {

    private val settings = Mockito.mock(AgentSettings::class.java)
    private val moshi: Moshi = Moshi.Builder().addLast(KotlinJsonAdapterFactory()).build()

    private fun state(): ConsentState {
        val context = Mockito.mock(Context::class.java)
        val prefs = Mockito.mock(SharedPreferences::class.java)
        Mockito.`when`(context.getSharedPreferences(Mockito.anyString(), Mockito.anyInt())).thenReturn(prefs)
        return ConsentState(settings, context)
    }

    @Test
    fun `a pause needs a higher version and running always counts`() {
        val paused = PlanPause().after("paused", 3)
        assertEquals(PlanPause(true, 0), paused)
        assertEquals("the same answer again changes nothing", paused, paused.after("paused", 3))
        val running = paused.after("running", 4)
        assertEquals(PlanPause(false, 4), running)
        assertEquals("a late answer cannot pause again", running, running.after("paused", 3))
        assertEquals("a late running answer does not hide the pause for good", paused, paused.after("running", 2).after("paused", 3))
        assertEquals("running without a version keeps the known one", running, running.after("paused", 5).after("running", null))
        assertEquals(PlanPause(true, 4), running.after("paused", 5))
        val paid = running.after("running", 8)
        assertEquals("an old running answer does not lower the version", paid, paid.after("running", 4))
        assertEquals("so an old pause stays out", paid, paid.after("running", 4).after("paused", 7))
    }

    @Test
    fun `a missing or unknown answer changes nothing`() {
        for (now in listOf(PlanPause(), PlanPause(true, 3))) {
            assertEquals(now, now.after(null, null))
            assertEquals(now, now.after("something_new", 9))
            assertEquals(now, now.after("paused", null))
        }
    }

    @Test
    fun `a late paused answer is thrown away with its empty rules`() = runBlocking {
        val api = Mockito.mock(ApiService::class.java)
        val state = state()
        val own = RuleSetDto(rulesVersion = 2, service = "running", serviceVersion = 6)
        Mockito.`when`(settings.childId()).thenReturn("child-1")
        Mockito.`when`(api.getRules("child-1")).thenReturn(own)
        val rules = repository(api, state)
        rules.refresh()
        Mockito.`when`(api.getRules("child-1")).thenReturn(RuleSetDto(service = "paused", serviceVersion = 5))
        assertEquals(own, rules.refresh())
        assertEquals(own, rules.cachedRules())
        assertFalse(state.isPaused())
    }

    private fun repository(api: ApiService, state: ConsentState) = RuleRepository(
        api, settings, moshi, Mockito.mock(BlocklistStore::class.java), null, state, Mockito.mock(PackageFacts::class.java),
    )

    @Test
    fun `an older server's rules say nothing about the plan`() {
        val rules = moshi.adapter(RuleSetDto::class.java)
        val old = rules.fromJson("""{"childId":"c","rulesVersion":4}""")!!
        assertEquals(PlanPause(true, 3), PlanPause(true, 3).after(old.service, old.serviceVersion))
        val new = rules.fromJson("""{"childId":"c","service":"paused","serviceVersion":4}""")!!
        assertEquals(PlanPause(true, 3), PlanPause(false, 3).after(new.service, new.serviceVersion))
    }

    @Test
    fun `a plan pause stops the service, is not a withdrawn consent, and a good poll does not end it`() {
        val state = state()
        val heard = mutableListOf<Boolean>()
        state.addListener { heard += it }
        state.onService("paused", 1)
        assertTrue(state.isPaused())
        assertFalse(state.isWithdrawn())
        assertEquals("a collector restarts after a pause, as after a withdrawal", 1L, state.pauseEpoch())
        state.onPollStatus(200)
        assertTrue(state.isPaused())
        state.onPollStatus(503)
        assertFalse("a failed poll does not turn the pause into a withdrawal, which would open removal", state.isWithdrawn())
        state.onService("running", 2)
        assertFalse(state.isPaused())
        assertTrue(state.resumedAtMs() > 0)
        assertEquals(listOf(true, false), heard)
    }

    @Test
    fun `the service starts again only when both reasons are gone`() {
        val state = state()
        state.onService("paused", 1)
        state.onPollStatus(428)
        assertTrue(state.isWithdrawn())
        state.onService("running", 2)
        assertTrue("consent is still withdrawn", state.isPaused())
        state.onPollStatus(200)
        assertFalse(state.isPaused())
        assertEquals("one pause, not two", 1L, state.pauseEpoch())
    }

    @Test
    fun `a restart during a pause stays paused`() {
        Mockito.`when`(settings.planPausedSync()).thenReturn(true)
        Mockito.`when`(settings.planPauseVersionSync()).thenReturn(7)
        val state = state()
        assertTrue(state.isPaused())
        state.onService("paused", 7)
        assertTrue(state.isPaused())
        state.onService("running", 8)
        assertFalse(state.isPaused())
    }

    @Test
    fun `the rules answer carries it, also when only the plan changed`() = runBlocking {
        val api = Mockito.mock(ApiService::class.java)
        val state = state()
        Mockito.`when`(settings.childId()).thenReturn("child-1")
        Mockito.`when`(api.getRules("child-1")).thenReturn(RuleSetDto(service = "paused", serviceVersion = 1))
        val rules = repository(api, state)
        rules.refresh()
        assertTrue(state.isPaused())
        assertEquals(RuleRepository.Decision.ALLOW, rules.evaluate("com.example.blocked"))
    }

    @Test
    fun `an answer for an earlier pairing is not applied`() {
        val refresh = source("data/RuleRepository.kt").substringAfter("suspend fun refresh()").substringBefore("fun refreshAsync")
        val before = refresh.indexOf("val pairing = settings.pairingGenerationSync()")
        val asked = refresh.indexOf("api.getRules(childId)")
        val cached = refresh.indexOf("cached = updated")
        val applied = refresh.indexOf("if (pairing == settings.pairingGenerationSync()) consent.onService(")
        assertTrue(before in 0 until asked)
        assertTrue("the new rules are in place before protection starts again", cached in 0 until applied)
        assertTrue(source("data/ConsentState.kt").contains("settings.addPairingListener { _, _ -> set(plan = PlanPause()"))
        for (body in listOf("suspend fun savePairing(", "suspend fun clearPairing(")) {
            val text = source("data/AgentSettings.kt").substringAfter(body).substringBefore("pairingGeneration.advance()")
            assertTrue(body, text.contains("it.remove(KEY_PLAN_PAUSED)") && text.contains("it.remove(KEY_PLAN_PAUSE_VERSION)"))
        }
    }

    /** The parent PIN on removal, the services that carry SOS and the check-in end only with consent, never with the plan. */
    @Test
    fun `what must outlast a plan pause asks only about consent`() {
        for (file in listOf(
            "security/GuardianAdminReceiver.kt", "security/TamperGuardActivity.kt", "security/UnboundTamperWatch.kt",
            "recovery/ServiceRecovery.kt", "recovery/ServiceRevivalReceiver.kt", "FamilyShieldApp.kt", "setup/PairingActivity.kt",
        )) {
            val text = source(file)
            assertTrue(file, text.contains("consentState().isWithdrawn()"))
            assertFalse(file, text.contains("consentState().isPaused()"))
        }
        for (file in listOf("services/LocationService.kt", "vpn/FilterVpnService.kt")) {
            val calls = source(file).split("ServiceRevivalScheduler.").drop(1).map { it.substringBefore("}") }.filter { it.contains("consentPaused =") }
            assertEquals(file, 3, calls.size)
            assertTrue(file, calls.all { it.contains(".isWithdrawn()") })
        }
        val reporter = source("telemetry/UsageReporter.kt")
        for (report in listOf("reportCapabilitiesIfChanged", "reportAppliedRulesIfChanged", "reportLocationGrantIfChanged")) {
            assertTrue(report, reporter.substringAfter("suspend fun $report(").substringBefore("api.postTelemetry").contains("if (consent.isWithdrawn()) return"))
        }
    }

    @Test
    fun `SOS never asks whether the service is paused`() {
        val sos = File(root(), "sos").listFiles().orEmpty().filter { it.extension == "kt" }
        assertTrue(sos.isNotEmpty())
        for (file in sos) {
            val text = file.readText()
            assertFalse(file.name, text.contains("isPaused()") || text.contains("isWithdrawn()") || text.contains("planPaused"))
        }
    }

    @Test
    fun `a countdown and an internet pause end with the pause, and the child is not told a parent changed a rule`() {
        val dispatcher = source("commands/CommandDispatcher.kt")
        assertTrue(dispatcher.contains("consent.addListener { paused -> if (paused) dropHolds() }"))
        val drop = dispatcher.substringAfter("private fun dropHolds() {").substringBefore("\n    }")
        assertTrue(drop.contains("windDownJob?.cancel()") && drop.contains("rules.setPausedInternet(false)"))
        val updated = dispatcher.substringAfter("\"rules_updated\" -> {").substringBefore("scope.launch")
        val quiet = updated.indexOf("if (data[\"reason\"] != \"service_changed\") {")
        assertTrue(quiet in 0 until updated.indexOf("clearPendingRequest"))
    }

    private fun source(relative: String) = File(root(), relative).readText().replace("\r\n", "\n")

    private fun root(): File {
        var dir: File? = File(System.getProperty("user.dir")).absoluteFile
        while (dir != null) {
            val found = File(dir, "app/src/main/java/com/familyshield/agent")
            if (found.isDirectory) return found
            dir = dir.parentFile
        }
        error("source folder not found")
    }
}
