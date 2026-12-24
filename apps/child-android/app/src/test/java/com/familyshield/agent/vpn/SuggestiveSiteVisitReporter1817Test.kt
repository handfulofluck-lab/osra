package com.familyshield.agent.vpn

import com.familyshield.agent.network.SignatureInterceptor
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File

class SuggestiveSiteVisitReporter1817Test {
    @Test
    fun `only a canonical domain leaves the foreground reader`() {
        // Mutant: return the address text instead of the hostname.
        assertEquals("www.example.com", SuggestiveSiteAddress.domain("HTTPS://WWW.Example.com:8443/path?q=test#section"))
        assertEquals("xn--bcher-kva.de", SuggestiveSiteAddress.domain("bücher.de/example"))
        assertEquals("example.com", SuggestiveSiteAddress.domain("example.com."))
        assertNull(SuggestiveSiteAddress.domain("https://user@example.com/"))
        assertNull(SuggestiveSiteAddress.domain("chrome://settings"))
        assertNull(SuggestiveSiteAddress.domain("https://127.0.0.1/"))
        assertNull(SuggestiveSiteAddress.domain("https://host.internal/"))
        assertNull(SuggestiveSiteAddress.domain("https://host.test/"))
        assertNull(SuggestiveSiteAddress.domain("https://host.da7/"))
        assertNull(SuggestiveSiteAddress.domain("https://api.osratech.com/"))
        assertNull(SuggestiveSiteAddress.domain("example.com:0"))
    }

    @Test
    fun `repeat reads coalesce within a pairing and consent epoch`() {
        // Mutant: suppress an eligible visit on a new enrollment or after consent was re-granted.
        val visits = RecentSuggestiveSiteVisits()
        assertTrue(visits.record("device-a", 0, "example.com", 100))
        assertFalse(visits.record("device-a", 0, "example.com", 101))
        assertTrue(visits.record("device-a", 0, "example.com", 600_100))
        assertTrue(visits.record("device-a", 1, "example.com", 600_101))
        assertTrue(visits.record("device-b", 1, "example.com", 600_102))
    }

    @Test
    fun `unlisted and focused browser controls cannot trigger visit classification`() {
        // Mutant: fan out every accessibility/address read, including a draft or lookalike field.
        val capture = source("social/SearchCapture.kt")
        val listed = capture.substringAfter("var sawListedBar").substringBefore("if (sawListedBar)")
        val lookalike = capture.substringAfter("if (sawListedBar)")
        val foregroundCallback = listed.indexOf("onForegroundPageRead?.invoke(")
        val focusedBar = Regex("""if \(node\.isFocused\)\s*\{\s*sawFocusedListedBar = true\s*continue\s*\}""").find(listed)
        assertTrue((focusedBar?.range?.first ?: -1) in 0 until foregroundCallback)
        assertTrue(listed.indexOf("onAddressRead?.invoke(") in 0 until listed.indexOf("onForegroundPageRead?.invoke("))
        assertTrue(listed.indexOf("if (!node.isVisibleToUser || node.isPassword) continue") in 0 until foregroundCallback)
        assertFalse(lookalike.contains("onForegroundPageRead?.invoke("))
    }

    @Test
    fun `queued work checks consent and enrollment again before it sends`() {
        // Mutant: gate capture only when the foreground event is first observed.
        val report = source("vpn/SuggestiveSiteVisitReporter.kt")
        val send = report.substringAfter("scope.launch").substringBefore("api.postSuggestiveSiteVisit(")
        assertTrue(send.contains("!maySend()"))
        assertTrue(send.contains("consent.pauseEpoch() != consentEpoch"))
        assertTrue(send.contains("generation != settings.pairingGenerationSync()"))
        assertTrue(send.contains("deviceId != settings.deviceIdSync()"))
    }

    @Test
    fun `site classification ingress uses the signed device upload convention`() {
        // Mutant: omit the new path or sign unrelated device endpoints.
        assertEquals(
            SignatureInterceptor.SignedRouteCode.SUGGESTIVE_SITE_VISIT,
            SignatureInterceptor.classifySignedRoute(listOf("v1", "devices", "dev-1", "suggestive-site-visit")),
        )
        assertNull(SignatureInterceptor.classifySignedRoute(listOf("v1", "devices", "dev-1", "telemetry")))
    }

    private fun source(file: String): String {
        val path = "app/src/main/java/com/familyshield/agent/$file"
        return listOf(File(path), File("../$path")).first(File::isFile).readText()
    }
}
