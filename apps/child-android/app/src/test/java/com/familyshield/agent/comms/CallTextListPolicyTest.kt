package com.familyshield.agent.comms

import com.familyshield.agent.comms.CallTextListPolicy.TextRound
import com.familyshield.agent.data.RuleRepository
import java.io.File
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/** #1372: OSRA Kids Full reads calls and texts for the list only after a parent's yes. `CallTextListSwitchTest` runs it. */
class CallTextListPolicyTest {

    @Test
    fun `only a yes is a yes`() {
        // Mutant: the default of the chat apps, where a missing key means on.
        assertFalse(RuleRepository.socialMonitoringEnabled(null, CallTextListPolicy.KEY))
        assertFalse(RuleRepository.socialMonitoringEnabled(emptyMap(), CallTextListPolicy.KEY))
        assertFalse(RuleRepository.socialMonitoringEnabled(mapOf("sms" to true), CallTextListPolicy.KEY))
        assertFalse(RuleRepository.socialMonitoringEnabled(mapOf(CallTextListPolicy.KEY to false), CallTextListPolicy.KEY))
        assertTrue(RuleRepository.socialMonitoringEnabled(mapOf(CallTextListPolicy.KEY to true), CallTextListPolicy.KEY))
        assertFalse(RuleRepository.socialMonitoringEnabled(mapOf(CallTextListPolicy.KEY to true), "sms"))
    }

    @Test
    fun `a WhatsApp call notice is looked at only with a yes`() {
        var dir: File? = File(System.getProperty("user.dir")!!).absoluteFile
        val path = "app/src/full/java/com/familyshield/agent/services/NotificationCaptureService.kt"
        while (dir != null && !File(dir, path).isFile) dir = dir.parentFile
        val service = File(dir!!, path).readText()
        val posted = service.substringAfter("private fun trackWhatsAppCall(").substringBefore("\n    }")
        assertTrue(posted.indexOf("if (!callListOn()) return") in 0 until posted.indexOf("whatsAppSnapshotOf("))
        assertTrue(service.substringAfter("private fun settle()").substringBefore("tracker.settle(").contains("!callListOn()"))
    }

    @Test
    fun `every state of the two switches`() {
        for (reading in listOf(null, true, false)) for (open in listOf(null, true, false)) {
            assertEquals(TextRound.NOTHING, CallTextListPolicy.textRound(listOn = false, checkOn = false, reading, open))
        }
        for (open in listOf(null, true, false)) {
            assertEquals(TextRound.BEGIN_HERE, CallTextListPolicy.textRound(listOn = true, checkOn = false, reading = false, open))
            assertEquals(TextRound.BEGIN_HERE, CallTextListPolicy.textRound(listOn = false, checkOn = true, reading = false, open))
            // A list that is off is never read for, whatever is stored.
            assertEquals(TextRound.CHECK_ONLY, CallTextListPolicy.textRound(listOn = false, checkOn = true, reading = true, open))
        }
        for (reading in listOf(null, true)) for (check in listOf(true, false)) {
            assertEquals(TextRound.LIST, CallTextListPolicy.textRound(listOn = true, checkOn = check, reading, listOpen = true))
            assertEquals(TextRound.CHECK_ONLY, CallTextListPolicy.textRound(listOn = true, checkOn = check, reading, listOpen = false))
            assertEquals(TextRound.CHECK_ONLY, CallTextListPolicy.textRound(listOn = true, checkOn = check, reading, listOpen = null))
        }
    }
}
