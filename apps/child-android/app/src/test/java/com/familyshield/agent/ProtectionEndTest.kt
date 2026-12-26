package com.familyshield.agent

import android.content.Context
import com.familyshield.agent.data.AgentSettings
import com.familyshield.agent.data.ConsentState
import com.familyshield.agent.data.ProtectionEnd
import com.familyshield.agent.data.ProtectionEnd.Kind
import com.familyshield.agent.security.AdminDisableRequestPolicy
import com.familyshield.agent.security.ManageSpaceGatePolicy
import com.familyshield.agent.security.UnboundTamperPolicy
import java.io.File
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import org.mockito.Mockito

/**
 * ADR-0008, amendment 2026-12-24: a phone lets go only when the server says that protection has ended.
 *
 * Mutants: release on any 428; accept the text "true"; treat an unknown kind as final; let a good commands read bring
 * protection back; run a Lock after the end.
 */
class ProtectionEndTest {

    private fun body(mark: String, extra: String = "") = """{"error":"parental_consent_required","childId":"c"$mark$extra}"""
    private val finalEnd = body(""","protectionEnded":true,"endKind":"final"""")

    @Test
    fun `only the server's real mark is an end`() {
        assertEquals(Kind.FINAL, ProtectionEnd.parse(428, finalEnd)!!.kind)
        assertEquals(Kind.PAUSE, ProtectionEnd.parse(428, body(""","protectionEnded":true,"endKind":"pause""""))!!.kind)
        assertNull("a plain 428", ProtectionEnd.parse(428, body(""))!!.kind)
        for (wrong in listOf("\"true\"", "1", "false", "null", "[true]", "{}")) {
            assertNull(wrong, ProtectionEnd.parse(428, body(""","protectionEnded":$wrong,"endKind":"final""""))!!.kind)
        }
        for (broken in listOf(null, "", "   ", "<html>", "[]", finalEnd.dropLast(4))) {
            assertNull("$broken", ProtectionEnd.parse(428, broken)!!.kind)
        }
    }

    @Test
    fun `a missing or unknown kind is an end that keeps the removal protection`() {
        assertEquals(Kind.UNKNOWN, ProtectionEnd.parse(428, body(""","protectionEnded":true"""))!!.kind)
        for (kind in listOf("\"FINAL\"", "\"later\"", "null", "7")) {
            assertEquals(kind, Kind.UNKNOWN, ProtectionEnd.parse(428, body(""","protectionEnded":true,"endKind":$kind"""))!!.kind)
        }
    }

    @Test
    fun `no other status says anything, whatever its body`() {
        for (status in listOf(200, 401, 403, 404, 429, 500, 503)) assertNull("$status", ProtectionEnd.parse(status, finalEnd))
    }

    @Test
    fun `only the five safe commands come out of the refusal, with or without the mark`() {
        val list = (ProtectionEnd.SAFE_COMMANDS + listOf("lock", "ring", "locate_now", "bonus_time", ""))
            .joinToString(",") { """{"id":"id-$it","type":"$it","payload":{},"ts":"2026-12-24T00:00:00.000Z"}""" }
        for (mark in listOf("", ""","protectionEnded":true,"endKind":"final"""")) {
            val commands = ProtectionEnd.parse(428, body(mark, ""","releaseCommands":[$list]"""))!!.releaseCommands
            assertEquals(ProtectionEnd.SAFE_COMMANDS.toList(), commands.map { it.type })
            assertEquals("id-unlock", commands.first().id)
        }
    }

    @Test
    fun `after the end no restricting command runs`() {
        for (type in listOf("lock", "pause", "pause_internet", "ring", "locate_now", "bonus_time", "wind_down", "new_kind")) {
            assertFalse(type, ProtectionEnd.mayRun(ended = true, type = type))
            assertTrue(type, ProtectionEnd.mayRun(ended = false, type = type))
        }
        for (type in ProtectionEnd.SAFE_COMMANDS + listOf("consent_granted", "consent_revoked", "rules_updated")) {
            assertTrue(type, ProtectionEnd.mayRun(ended = true, type = type))
        }
    }

    // --- the stored state -------------------------------------------------------------------------------------------

    private val settings: AgentSettings = Mockito.mock(AgentSettings::class.java)
    private val released = mutableListOf<Kind>()

    private fun state(stored: String? = null): ConsentState {
        Mockito.`when`(settings.protectionEndSync()).thenReturn(stored)
        val context = Mockito.mock(Context::class.java)
        val prefs = Mockito.mock(android.content.SharedPreferences::class.java)
        Mockito.`when`(context.getSharedPreferences(Mockito.anyString(), Mockito.anyInt())).thenReturn(prefs)
        return ConsentState(settings, context).apply { addEndListener { released += it } }
    }

    private fun quietly(block: suspend () -> Unit) =
        Mockito.mockStatic(android.util.Log::class.java).use { runBlocking { block() } }

    @Test
    fun `a final end pauses, is stored, releases, and gives up the removal protection`() = quietly {
        val consent = state()
        consent.onReadRefused(428, finalEnd)
        assertTrue(consent.isPaused())
        assertTrue(consent.removalReleased())
        assertEquals(listOf(Kind.FINAL), released)
        Mockito.verify(settings).saveProtectionEnd("FINAL", 1L)
    }

    /** Mutant: store the old counter. The phone then starts again as "already paused" and never counts this pause. */
    @Test
    fun `the end is stored together with its count, once for each pause`() = quietly {
        val stored = mutableListOf<Long>()
        Mockito.doAnswer { stored += it.getArgument<Long>(1); Unit }
            .`when`(settings).saveProtectionEnd(Mockito.anyString(), Mockito.anyLong())
        val consent = state()
        consent.onReadRefused(428, finalEnd)
        assertEquals(1L, consent.pauseEpoch())
        consent.onReadRefused(428, finalEnd)
        consent.onRulesRead()
        consent.onPollStatus(428)
        consent.onReadRefused(428, finalEnd)
        assertEquals("what is stored is what the running app counts", listOf(1L, 1L, 2L), stored)
        assertEquals(2L, consent.pauseEpoch())
    }

    @Test
    fun `a plain 428 pauses and releases nothing`() = quietly {
        val consent = state()
        consent.onReadRefused(428, body(""))
        assertTrue(consent.isPaused())
        assertNull(consent.protectionEnd())
        assertFalse(consent.removalReleased())
        assertTrue(released.isEmpty())
    }

    @Test
    fun `a pause and an unknown end release the phone but keep the removal protection`() = quietly {
        for ((mark, kind) in listOf(""","endKind":"pause"""" to Kind.PAUSE, "" to Kind.UNKNOWN)) {
            released.clear()
            val consent = state()
            consent.onReadRefused(428, body(""","protectionEnded":true""", mark))
            assertEquals(listOf(kind), released)
            assertFalse(consent.removalReleased())
        }
    }

    @Test
    fun `an upload's 428, a queued command and an outage release nothing`() = quietly {
        val consent = state()
        consent.onPollStatus(428)
        consent.onCommand("consent_revoked")
        consent.onReadRefused(503, finalEnd)
        assertNull(consent.protectionEnd())
        assertTrue(released.isEmpty())
    }

    @Test
    fun `the end survives a restart, and only the rules end it`() = quietly {
        val consent = state(stored = "FINAL")
        assertTrue(consent.removalReleased())
        consent.onReadRefused(503, null)
        assertEquals(Kind.FINAL, consent.protectionEnd())
        consent.onRulesRead()
        assertNull(consent.protectionEnd())
        assertFalse(consent.isPaused())
        Mockito.verify(settings).clearProtectionEnd()
    }

    /** What [ConsentState] registered for a changed pairing. The real call is in the emulator test. */
    private fun pairingChanged() = Mockito.mockingDetails(settings).invocations
        .filter { it.method.name == "addPairingListener" }
        .forEach { it.getArgument<(String?, String?) -> Unit>(0)("child-2", "device-2") }

    @Test
    fun `a new pairing starts protected before any rules are read, and collection still waits`() = quietly {
        val consent = state()
        consent.onReadRefused(428, finalEnd)
        assertTrue(consent.removalReleased())
        pairingChanged()
        assertNull(consent.protectionEnd())
        assertFalse(consent.removalReleased())
        assertTrue("collection waits for the server's yes", consent.isPaused())
    }

    @Test
    fun `a pairing that could not be saved changes nothing, and a saved one forgets the stored end first`() {
        val save = source("data/AgentSettings.kt").substringAfter("suspend fun savePairing(").substringBefore("suspend fun clearPairing()")
        val refused = save.lastIndexOf("return false")
        val forgotten = save.indexOf("it.remove(KEY_PROTECTION_END)")
        assertTrue(refused in 0 until forgotten)
        assertTrue(forgotten < save.indexOf("pairingGeneration.advance()"))
    }

    @Test
    fun `an unreadable stored kind keeps the removal protection`() {
        val consent = state(stored = "SOMETHING")
        assertEquals(Kind.UNKNOWN, consent.protectionEnd())
        assertFalse(consent.removalReleased())
    }

    // --- the wiring, read as text like the neighbouring wiring tests --------------------------------------------------

    @Test
    fun `both reads go through the mark, and a good commands read alone never resumes`() {
        assertTrue(source("data/RuleRepository.kt").contains("consent.onReadRefused(refused.code()"))
        assertTrue(source("data/RuleRepository.kt").contains("consent.onRulesRead()"))
        val poller = source("commands/CommandPoller.kt")
        assertTrue(poller.contains("consent.onReadRefused(response.code(), body)"))
        assertTrue(poller.contains("if (consent.isPaused()) rules.refresh()"))
        assertTrue(poller.contains("val commands = runnable(response.body().orEmpty())"))
        val service = source("services/LocationService.kt")
        assertTrue(service.contains("val commands = commandPoller.runnable(response.body().orEmpty())"))
        assertFalse("a commands 200 must not switch collection on", service.contains("consentState.onPollStatus(200)"))
    }

    @Test
    fun `every removal guard asks for a final end, not for a pause`() {
        for (file in listOf("security/GuardianAdminReceiver.kt", "security/UnboundTamperWatch.kt", "security/TamperGuardActivity.kt")) {
            assertTrue(file, source(file).contains("consentState().removalReleased()"))
            assertFalse(file, source(file).contains("consentState().isPaused()"))
        }
        assertTrue(source("services/AccessibilityMonitorService.kt").contains("|| consentState.removalReleased()"))
    }

    /** Which of the four guards hold, asked the way each file asks [consent]. The phone is paired and has a PIN. */
    private fun guardsThatHold(consent: ConsentState): Set<String> {
        fun open(file: String, before: String): Boolean {
            val part = source(file).substringBefore(before).takeLast(1_500)
            return Regex("""consentState(?:\(\))?\.(\w+)\(\)""").findAll(part).lastOrNull()?.groupValues?.get(1)
                ?.let { ConsentState::class.java.getMethod(it).invoke(consent) as Boolean } ?: false
        }
        val admin = AdminDisableRequestPolicy.decide(
            paired = true, setupCompletedOnce = true, pinConfigured = true,
            consentPaused = open("security/GuardianAdminReceiver.kt", "AdminDisableRequestPolicy.decide("),
            nowMs = 1_000L, graceUntilMs = 0L, sanctionedUntilMs = 0L, gateSuppressed = false, canLaunchFromBackground = true,
        ) == AdminDisableRequestPolicy.Action.LAUNCH_PIN_GATE
        val storage = ManageSpaceGatePolicy.decide(
            paired = true, unlinkPending = false, setupCompletedOnce = true, pinConfigured = true,
            consentPaused = open("security/TamperGuardActivity.kt", "ManageSpaceGatePolicy.Action.FINISH_UNLINKING ->"),
            nowMs = 1_000L, graceUntilMs = 0L, sanctionedUntilMs = 0L,
        ) == ManageSpaceGatePolicy.Action.REQUIRE_PIN_THEN_OPEN_MANAGEMENT
        val unbound = UnboundTamperPolicy.shouldMonitor(
            paired = true, setupCompletedOnce = true, pinConfigured = true,
            consentPaused = open("security/UnboundTamperWatch.kt", "UnboundTamperPolicy.shouldMonitor("),
            accessibilityBound = false, canDrawOverlays = true, usageAccessGranted = true, interactive = true,
        )
        // The only guard without a policy of its own: it returns when the phone is not managed or this says yes.
        val early = Regex("""if \(!settings\.isManagedWhenAlreadyActiveSync\(\)( \|\| consentState\.\w+\(\))?\) \{\s+clearGuardBackstop\(\)""")
            .find(source("services/AccessibilityMonitorService.kt"))
        assertTrue("the screens' guard asks the managed question first", early != null)
        val question = early!!.groupValues[1].substringAfter("consentState.", "").removeSuffix("()")
        val screens = question.isEmpty() || !(ConsentState::class.java.getMethod(question).invoke(consent) as Boolean)
        return setOfNotNull("admin".takeIf { admin }, "storage".takeIf { storage }, "unbound".takeIf { unbound }, "screens".takeIf { screens })
    }

    private val everyGuard = setOf("admin", "storage", "unbound", "screens")

    @Test
    fun `a pause without a final end keeps all four guards`() = quietly {
        val marks = listOf("", ""","protectionEnded":true,"endKind":"pause"""", ""","protectionEnded":true""")
        for (mark in marks) {
            val consent = state()
            consent.onReadRefused(428, body(mark))
            assertTrue(consent.isPaused())
            assertEquals(mark, everyGuard, guardsThatHold(consent))
        }
    }

    @Test
    fun `a final end opens all four guards`() = quietly {
        val consent = state()
        assertEquals(everyGuard, guardsThatHold(consent))
        consent.onReadRefused(428, finalEnd)
        assertEquals(emptySet<String>(), guardsThatHold(consent))
    }

    @Test
    fun `the release is wired before the first read and finishes after a restart`() {
        val app = source("FamilyShieldApp.kt")
        assertTrue(app.contains("addEndListener(entry.commandDispatcher()::releaseForProtectionEnd)"))
        assertTrue(app.contains("protectionEnd()?.let"))
        assertTrue("open block screens close", source("commands/CommandDispatcher.kt").contains("rules.recheckOpenScreens()"))
    }

    private fun source(relative: String): String {
        var dir: File? = File(System.getProperty("user.dir") ?: ".").absoluteFile
        while (dir != null) {
            val file = File(dir, "app/src/main/java/com/familyshield/agent/$relative")
            if (file.exists()) return file.readText()
            dir = dir.parentFile
        }
        error("not found: $relative")
    }
}
