package com.familyshield.agent.vpn

import java.io.File
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * #1305 item 5: the policy and its rows can be green while **nothing in `src/main` asks the question** — the
 * failure Hydrogen recorded on #1079. This reads `FilterVpnService` as text, the idiom `WebFilterPackStateWiringTest`
 * already uses, and proves the tunnel's config actually carries the derived domains.
 *
 * Mutant: delete the `AppDomainBlockPolicy.blockedDomains(...)` line from `applyRules` and the first assertion
 * fails; the pure-table tests keep passing, which is exactly the trap this exists to catch.
 */
class AppDomainBlockWiringTest {

    private val service = sourceFile("app/src/main/java/com/familyshield/agent/vpn/FilterVpnService.kt")

    @Test
    fun `the tunnel derives domains from the app rules it just loaded`() {
        val body = functionBody(service, "private fun applyRules(")
        assertTrue(
            "the config must include the domains of blocked apps, or the app block stops at the launcher",
            body.contains("AppDomainBlockPolicy.blockedDomains("),
        )
    }

    @Test
    fun `the derived domains are merged into the blocked list, not dropped in a local`() {
        val body = functionBody(service, "private fun applyRules(")
        assertTrue(
            "a computed list that never reaches the config is the same as no list",
            body.contains("blockedDomains = (wf?.blockedDomains ?: emptyList()) + appBlockedDomains"),
        )
    }

    private fun functionBody(source: String, signature: String): String {
        val start = source.indexOf(signature)
        assertTrue("$signature exists", start >= 0)
        val end = source.indexOf("\n    private fun ", start + 1).let { if (it < 0) source.length else it }
        return source.substring(start, end)
    }

    private fun sourceFile(relative: String): String {
        var dir: File? = File(System.getProperty("user.dir")).absoluteFile
        while (dir != null) {
            val candidate = File(dir, relative)
            if (candidate.isFile) return candidate.readText()
            dir = dir.parentFile
        }
        throw AssertionError("could not find $relative from ${System.getProperty("user.dir")}")
    }
}
