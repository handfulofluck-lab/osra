package com.familyshield.agent.setup

import java.io.File
import java.net.UnknownHostException
import javax.net.ssl.SSLHandshakeException
import javax.xml.parsers.DocumentBuilderFactory
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import org.w3c.dom.Element

class PairingFailureTest {

    @Test
    fun `each technical failure has its own sentence`() {
        assertEquals(PairingFailure.SERVER_ERROR, PairingFailure.of(PairingFailure.ServerAnswer(500)))
        assertEquals(PairingFailure.NO_CONNECTION, PairingFailure.of(UnknownHostException("api.osratech.com")))
        assertEquals(PairingFailure.NO_CONNECTION, PairingFailure.of(SSLHandshakeException("certificate")))
        assertEquals(PairingFailure.UNFINISHED, PairingFailure.of(PairingFailure.Unfinished("no device id")))
        assertEquals(PairingFailure.UNFINISHED, PairingFailure.of(NullPointerException()))
    }

    @Test
    fun `a wrong, used or expired code never becomes a server error`() {
        assertEquals(PairingApproval.ClaimStep.INVALID_CODE, PairingApproval.claimStep(404))
        assertEquals(PairingApproval.ClaimStep.ALREADY_CLAIMED, PairingApproval.claimStep(409))
        assertEquals(PairingApproval.PollStep.EXPIRED, PairingApproval.pollStep(404))
    }

    @Test
    fun `the log names the cause and never quotes an answer`() {
        assertTrue(PairingFailure.logLine(PairingFailure.ServerAnswer(503)).contains("503"))
        assertTrue(PairingFailure.logLine(UnknownHostException("api.osratech.com")).contains("UnknownHostException"))
        // Mutant: the text of a lost connection is logged (Ahmed, osra#2606).
        assertFalse(PairingFailure.logLine(UnknownHostException("api.osratech.com")).contains("osratech"))
        val quoted = IllegalStateException("Value {token: abc} cannot be converted")
        assertFalse(PairingFailure.logLine(quoted).contains("abc"))
        assertTrue(PairingFailure.logLine(quoted).contains("IllegalStateException"))
    }

    @Test
    fun `the pairing page shows a sentence and never the failure's own text`() {
        val source = locate("src/main/java/com/familyshield/agent/setup/PairingActivity.kt").readText()
        val shown = source.substringAfter("private fun userMessage(").substringBefore("private fun requestLocationPermission(")
        val technical = shown.substringAfter("else -> {")
        assertFalse(technical.contains("e.message"))
        for (key in listOf("setup_error_http", "pair_network_error", "setup_error_unfinished")) {
            assertTrue("$key is not used", technical.contains("R.string.$key"))
        }
    }

    @Test
    fun `only the server error carries a number, in every language`() {
        for (language in listOf("", "-ar", "-fr", "-tr", "-in", "-ms", "-ur")) {
            val words = strings("src/main/res/values$language/strings.xml")
            assertTrue("values$language", words.getValue("setup_error_http").contains("%1\$s"))
            assertFalse("values$language", words.getValue("pair_network_error").contains("%"))
            assertFalse("values$language", words.getValue("setup_error_unfinished").contains("%"))
        }
    }

    private fun strings(path: String): Map<String, String> {
        val nodes = DocumentBuilderFactory.newInstance().newDocumentBuilder().parse(locate(path)).getElementsByTagName("string")
        return (0 until nodes.length).map { nodes.item(it) as Element }.associate { it.getAttribute("name") to it.textContent }
    }

    private fun locate(path: String): File =
        listOf(File(path), File("app/$path"), File("apps/child-android/app/$path")).first { it.isFile }
}
