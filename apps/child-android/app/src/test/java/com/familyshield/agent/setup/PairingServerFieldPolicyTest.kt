package com.familyshield.agent.setup

import java.io.File
import javax.xml.parsers.DocumentBuilderFactory
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import org.w3c.dom.Element

/**
 * G4 of the customer guide: a release build must not ask a child to type a server address the parent's screen
 * never shows — and a field that cannot be edited must never be empty.
 */
class PairingServerFieldPolicyTest {

    @Test
    fun `a scanned code wins over everything and locks the field`() {
        val field = PairingServerFieldPolicy.field(
            scannedUrl = "https://api.staging.osratech.com",
            builtInUrl = "https://api.osratech.com",
            typed = "192.168.1.5:3000",
        )
        assertEquals("https://api.staging.osratech.com", field.value)
        assertFalse("a scanned server is not a draft", field.editable)
        assertTrue(field.fromQr)
        assertFalse(field.fromBuild)
        // The scan carries the six digits too, so both fields lock together.
        assertFalse(PairingServerFieldPolicy.codeEditable(field))
    }

    @Test
    fun `a build with its own server prefills and locks it, and still asks for the code`() {
        val field = PairingServerFieldPolicy.field(
            scannedUrl = null,
            builtInUrl = "https://api.osratech.com",
            typed = "",
        )
        assertEquals("https://api.osratech.com", field.value)
        assertFalse("the child cannot mistype the server a store build was made for", field.editable)
        assertTrue(field.fromBuild)
        assertFalse(field.fromQr)
        assertTrue("the code is still read out of the parent's screen", PairingServerFieldPolicy.codeEditable(field))
    }

    @Test
    fun `a build with no server leaves today's behaviour alone`() {
        val field = PairingServerFieldPolicy.field(scannedUrl = null, builtInUrl = null, typed = "192.168.1.5:3000")
        assertEquals("192.168.1.5:3000", field.value)
        assertTrue("a tester must be able to type a LAN address", field.editable)
        assertFalse(field.fromBuild)
        assertTrue(PairingServerFieldPolicy.codeEditable(field))
    }

    @Test
    fun `a blank build value is not a server, and does not lock an empty field`() {
        // The failure this exists for: `API_BASE=""` in a build that never set it must not produce a locked,
        // empty field that no one can fix.
        for (blank in listOf("", "   ", null)) {
            val field = PairingServerFieldPolicy.field(scannedUrl = null, builtInUrl = blank, typed = "10.0.0.2:3000")
            assertTrue("[$blank] must leave the field editable", field.editable)
            assertEquals("10.0.0.2:3000", field.value)
        }
    }

    @Test
    fun `a failed scan keeps what the tester had typed`() {
        // `scannedUrl` is null after a failed scan, so the typist's work is not lost on the way back.
        val field = PairingServerFieldPolicy.field(scannedUrl = null, builtInUrl = "  ", typed = "192.168.1.5:3000")
        assertEquals("192.168.1.5:3000", field.value)
        assertTrue(field.editable)
    }

    @Test
    fun `whitespace around a real value is trimmed, not kept`() {
        assertEquals(
            "https://api.osratech.com",
            PairingServerFieldPolicy.field(scannedUrl = "  ", builtInUrl = " https://api.osratech.com ", typed = "").value,
        )
    }

    @Test
    fun `C-05 shows editable server field on debug build when no server is preset or scanned (#1452)`() {
        // Mutant: returning HIDDEN_PRESET when field.editable && isDebug hides the Server URL field
        // on debug builds and reproduces #1452 (error asks for a server URL with no field to type it).
        val field = PairingServerFieldPolicy.field(scannedUrl = null, builtInUrl = "", typed = "")
        assertEquals(
            PairingServerFieldPolicy.C05ServerMode.EDITABLE_FIELD,
            PairingServerFieldPolicy.c05ServerMode(field = field, isDebug = true),
        )
    }

    @Test
    fun `C-05 guides to QR scan on non-debug build when no server is preset or scanned (#1452)`() {
        // Mutant: returning EDITABLE_FIELD on !isDebug violates G4/#538 by exposing raw server URL
        // input in release builds; returning HIDDEN_PRESET reproduces #1452's dead Connect path.
        val field = PairingServerFieldPolicy.field(scannedUrl = null, builtInUrl = "", typed = "")
        assertEquals(
            PairingServerFieldPolicy.C05ServerMode.REQUIRE_QR_SCAN,
            PairingServerFieldPolicy.c05ServerMode(field = field, isDebug = false),
        )
    }

    @Test
    fun `C-05 keeps server field hidden when preset by build or scanned via QR (#1452)`() {
        // Mutant: showing EDITABLE_FIELD even when builtInUrl or scannedUrl is set regresses #538/G4.
        val builtIn = PairingServerFieldPolicy.field(
            scannedUrl = null,
            builtInUrl = "https://api.osratech.com",
            typed = "",
        )
        val scanned = PairingServerFieldPolicy.field(
            scannedUrl = "https://api.staging.osratech.com",
            builtInUrl = "",
            typed = "",
        )
        for (isDebug in listOf(true, false)) {
            assertEquals(
                PairingServerFieldPolicy.C05ServerMode.HIDDEN_PRESET,
                PairingServerFieldPolicy.c05ServerMode(field = builtIn, isDebug = isDebug),
            )
            assertEquals(
                PairingServerFieldPolicy.C05ServerMode.HIDDEN_PRESET,
                PairingServerFieldPolicy.c05ServerMode(field = scanned, isDebug = isDebug),
            )
        }
    }

    @Test
    fun `C-05 pairing step wires serverMode, editable Server URL field, and localized QR guidance (#1452)`() {
        // Mutant: dropping c05ServerMode or serverUrl/onServerChange wiring in showC05PairingStep,
        // or keeping targetServer = presetServer on EDITABLE_FIELD, leaves the typed server ignored
        // and reproduces #1452.
        val activitySrc = locate("src/main/java/com/familyshield/agent/setup/PairingActivity.kt")
            .readText()
            .substringAfter("private fun showC05PairingStep(")
            .substringBefore("private fun startScan(")
        assertTrue(activitySrc.contains("PairingServerFieldPolicy.c05ServerMode("))
        assertTrue(activitySrc.contains("com.familyshield.agent.BuildConfig.DEBUG"))
        assertTrue(activitySrc.contains("R.string.pair_server_label"))
        assertTrue(activitySrc.contains("R.string.pair_server_hint"))
        assertTrue(activitySrc.contains("R.string.c05_pair_scan_qr_required"))
        assertTrue(activitySrc.contains("serverUrl = serverUrl"))
        assertTrue(activitySrc.contains("onServerChange ="))
        assertTrue(activitySrc.contains("composeServer = updated"))
        assertTrue(activitySrc.contains("C05ServerMode.REQUIRE_QR_SCAN"))
        assertTrue(activitySrc.contains("C05ServerMode.EDITABLE_FIELD"))

        val screenSrc = locate("src/main/java/com/familyshield/agent/ui/pairing/OnboardingWelcomeAndStepsScreen.kt")
            .readText()
            .substringAfter("fun OnboardingPairingStepScreen(")
            .substringBefore("private fun OsraFamilyRulesCard(")
        assertTrue(screenSrc.contains("copy.serverGuidance"))
        assertTrue(screenSrc.contains("copy.serverLabel"))
        assertTrue(screenSrc.contains("onServerChange"))
        assertTrue(screenSrc.contains("KeyboardType.Uri"))

        val en = loadStrings("src/main/res/values/strings.xml")
        val ar = loadStrings("src/main/res/values-ar/strings.xml")
        assertTrue("EN c05_pair_scan_qr_required must be non-blank", !en["c05_pair_scan_qr_required"].isNullOrBlank())
        assertTrue("AR c05_pair_scan_qr_required must be non-blank", !ar["c05_pair_scan_qr_required"].isNullOrBlank())
    }

    private fun loadStrings(relativeToModule: String): Map<String, String> {
        val doc = DocumentBuilderFactory.newInstance().newDocumentBuilder().parse(locate(relativeToModule))
        val nodes = doc.getElementsByTagName("string")
        return (0 until nodes.length)
            .map { nodes.item(it) as Element }
            .associate { it.getAttribute("name") to it.textContent }
    }

    private fun locate(relativeToModule: String): File {
        val working = File(System.getProperty("user.dir") ?: ".").absoluteFile
        return generateSequence(working) { it.parentFile }
            .flatMap { sequenceOf(File(it, relativeToModule), File(it, "app/$relativeToModule")) }
            .firstOrNull { it.isFile }
            ?: error("Could not find $relativeToModule from ${working.path}")
    }
}
