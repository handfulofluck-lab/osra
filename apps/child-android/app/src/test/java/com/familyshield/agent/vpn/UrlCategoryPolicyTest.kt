package com.familyshield.agent.vpn

import com.familyshield.agent.data.BlocklistStore
import com.familyshield.agent.network.dto.BlocklistCategoryDto
import com.familyshield.agent.network.dto.BlocklistPackDto
import java.io.File
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** Flip4, 11 Dec: Reddit's LGBT pages in Chrome passed the DNS filter, which only sees `reddit.com`. */
class UrlCategoryPolicyTest {
    private val rules = mapOf(
        "reddit.com/r/lgbt" to "lgbt",
        "reddit.com/r/gay" to "lgbt",
    )

    @Test
    fun `the page Chrome showed on the Flip4 matches, in every way the address bar writes it`() {
        for (address in listOf(
            "reddit.com/r/lgbt",
            "reddit.com/r/lgbt/",
            "www.reddit.com/r/lgbt/comments/abc123/some_title/",
            "https://www.reddit.com/r/LGBT/?share_id=x#top",
            "old.reddit.com/r/lgbt",
            "m.reddit.com/r/lgbt/top",
        )) {
            val m = UrlCategoryPolicy.match(address, rules)
            assertEquals(address, "lgbt", m?.category)
        }
    }

    @Test
    fun `paths match whole segments and hosts never match look-alikes`() {
        // Mutant: a plain startsWith on the path blocks r/gaming under the r/gay rule.
        assertNull(UrlCategoryPolicy.match("reddit.com/r/gaming", rules))
        assertNull(UrlCategoryPolicy.match("reddit.com/r/lgbtq_free_other", rules))
        // Mutant: endsWith(ruleHost) without the dot blocks notreddit.com.
        assertNull(UrlCategoryPolicy.match("notreddit.com/r/lgbt", rules))
        assertNull(UrlCategoryPolicy.match("reddit.com/", rules))
        assertNull(UrlCategoryPolicy.match("reddit.com", rules))
    }

    @Test
    fun `a search draft, an empty bar and an empty rule set do nothing`() {
        assertNull(UrlCategoryPolicy.match("lgbt reddit", rules))
        assertNull(UrlCategoryPolicy.match("", rules))
        assertNull(UrlCategoryPolicy.match(null, rules))
        assertNull(UrlCategoryPolicy.match("reddit.com/r/lgbt", emptyMap()))
    }

    @Test
    fun `a parent's allowed domain wins, as in the DNS filter`() {
        assertNull(UrlCategoryPolicy.match("www.reddit.com/r/lgbt", rules, allowedDomains = listOf("reddit.com")))
        assertEquals("lgbt", UrlCategoryPolicy.match("www.reddit.com/r/lgbt", rules, listOf("example.com"))?.category)
    }

    @Test
    fun `pack rules normalise and a bare host is refused`() {
        assertEquals("reddit.com/r/lgbt", UrlCategoryPolicy.normalizeRule(" Reddit.com/r/LGBT/ "))
        assertEquals("reddit.com/r/lgbt", UrlCategoryPolicy.normalizeRule("https://reddit.com/r/lgbt"))
        assertNull(UrlCategoryPolicy.normalizeRule("reddit.com"))
        assertNull(UrlCategoryPolicy.normalizeRule("reddit.com/"))
        assertNull(UrlCategoryPolicy.normalizeRule(""))
    }

    @Test
    fun `the store keeps paths only for blocked categories`() {
        val pack = BlocklistPackDto(
            categories = listOf(
                BlocklistCategoryDto(category = "lgbt", domains = listOf("example-lgbt.com"), paths = listOf("reddit.com/r/lgbt", "reddit.com")),
                BlocklistCategoryDto(category = "gambling", paths = listOf("reddit.com/r/poker")),
            ),
        )
        assertEquals(mapOf("reddit.com/r/lgbt" to "lgbt"), BlocklistStore.mergePaths(pack, listOf("LGBT")))
        assertTrue(BlocklistStore.mergePaths(pack, emptyList()).isEmpty())
        assertTrue(BlocklistStore.mergePaths(pack, listOf("pornography")).isEmpty())
    }

    @Test
    fun `back first, then home when the same page is still in front`() {
        val g = UrlCategoryGuard
        assertEquals(UrlCategoryGuard.Action.BACK, g.escalation(null, 0L, "reddit.com/r/lgbt", 10_000L))
        assertEquals(UrlCategoryGuard.Action.HOME, g.escalation("reddit.com/r/lgbt", 10_000L, "reddit.com/r/lgbt", 12_000L))
        assertEquals(UrlCategoryGuard.Action.BACK, g.escalation("reddit.com/r/lgbt", 10_000L, "reddit.com/r/lgbt", 20_000L))
        assertEquals(UrlCategoryGuard.Action.BACK, g.escalation("reddit.com/r/gay", 10_000L, "reddit.com/r/lgbt", 11_000L))
    }

    @Test
    fun `the accessibility service and search capture are wired to the guard`() {
        // Mutant: dropping either hook leaves the policy tested and the phone unprotected.
        val capture = File("src/main/java/com/familyshield/agent/social/SearchCapture.kt").readText()
        assertEquals(2, Regex("""val address = node\.text\?\.toString\(\)\s+if \(onAddressRead\?\.invoke\(pkg, address\) == true\) return""").findAll(capture).count())
        val service = File("src/main/java/com/familyshield/agent/services/AccessibilityMonitorService.kt").readText()
        assertTrue(service.contains("searches.onAddressRead = { _, address ->"))
        assertTrue(service.contains("urlGuard.check(address)"))
        assertTrue(service.contains("performGlobalAction(GLOBAL_ACTION_BACK)"))
    }
}
