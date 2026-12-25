package com.familyshield.agent.vpn

import com.familyshield.agent.data.BlocklistStore
import com.familyshield.agent.network.dto.BlocklistCategoryDto
import com.familyshield.agent.network.dto.BlocklistPackDto
import com.familyshield.agent.network.dto.HelplineEntryDto
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * #1811: Pure JVM regression suite for alert-only helplines on Child Android.
 *
 * Mutants:
 * - Evaluate `blockedDomains` or `categoryDomains` before `helplineDomains` in `DnsFilterPolicy.decide` → Precedence-0 test fails.
 * - Merge `helplines` into `BlocklistStore.mergeDomains` → disjointness test fails.
 * - Match prefix without segment boundary (`reddit.com/r/suicidewatch_other`) → path matching test fails.
 */
class HelplinePolicy1811Test {

    @Test
    fun `DnsFilterPolicy forwards helpline domains at Precedence 0 over blocks, categories, and pause-internet`() {
        val config = DnsFilterPolicy.Config(
            pausedInternet = true,
            safeSearch = true,
            blockedDomains = listOf("988lifeline.org", "childline.org.uk"),
            categoryDomains = mapOf("childline.org.uk" to "self_harm"),
            helplineDomains = listOf("988lifeline.org", "childline.org.uk"),
        )
        val crisis = DnsFilterPolicy.decide("www.988lifeline.org.", config)
        assertEquals(DnsFilterPolicy.Action.FORWARD, crisis.action)
        assertEquals("helpline", crisis.reason)

        val abuse = DnsFilterPolicy.decide("childline.org.uk", config)
        assertEquals(DnsFilterPolicy.Action.FORWARD, abuse.action)
        assertEquals("helpline", abuse.reason)

        // Look-alike and ordinary blocked domains still sink.
        assertEquals(DnsFilterPolicy.Action.SINK, DnsFilterPolicy.decide("not988lifeline.org", config).action)
        assertEquals(DnsFilterPolicy.Action.SINK, DnsFilterPolicy.decide("example.com", config).action)
    }

    @Test
    fun `BlocklistStore merges helplines independently of blockedCategories and never adds them to blocked domains`() {
        val pack = BlocklistPackDto(
            version = 2,
            updatedAt = "2026-12-13T00:00:00.000Z",
            categories = listOf(
                BlocklistCategoryDto(
                    category = "lgbt",
                    domains = listOf("thetrevorproject.org"),
                    paths = listOf("reddit.com/r/lgbt"),
                ),
            ),
            helplines = listOf(
                HelplineEntryDto(
                    id = "988lifeline",
                    name = "988 Suicide & Crisis Lifeline",
                    topic = "crisis",
                    domains = listOf("988lifeline.org"),
                ),
                HelplineEntryDto(
                    id = "reddit_suicidewatch",
                    name = "SuicideWatch (Reddit)",
                    topic = "crisis",
                    domains = emptyList(),
                    paths = listOf("reddit.com/r/suicidewatch"),
                ),
            ),
        )
        // Even with zero blocked categories, helplines stay active for alerting.
        val hlDomains = BlocklistStore.mergeHelplineDomains(pack)
        val hlPaths = BlocklistStore.mergeHelplinePaths(pack)
        assertEquals(mapOf("988lifeline.org" to "988lifeline"), hlDomains)
        assertEquals(mapOf("reddit.com/r/suicidewatch" to "reddit_suicidewatch"), hlPaths)

        // Blocked domains/paths never absorb helplines.
        val blockedDomains = BlocklistStore.mergeDomains(pack, listOf("lgbt"))
        val blockedPaths = BlocklistStore.mergePaths(pack, listOf("lgbt"))
        assertTrue("988lifeline.org" !in blockedDomains)
        assertTrue("reddit.com/r/suicidewatch" !in blockedPaths)
    }

    @Test
    fun `HelplinePolicy matches domain and whole-segment host path without matching look-alikes`() {
        val hlDomains = mapOf("988lifeline.org" to "988lifeline", "dfwac.ae" to "dfwac_uae")
        val hlPaths = mapOf("reddit.com/r/suicidewatch" to "reddit_suicidewatch")

        assertEquals("988lifeline", HelplinePolicy.matchDomain("chat.988lifeline.org.", hlDomains))
        assertNull(HelplinePolicy.matchDomain("evil988lifeline.org", hlDomains))

        assertEquals(
            "reddit_suicidewatch",
            HelplinePolicy.matchAddress("https://old.reddit.com/r/SuicideWatch/comments/abc", hlDomains, hlPaths),
        )
        assertEquals(
            "dfwac_uae",
            HelplinePolicy.matchAddress("https://www.dfwac.ae/get-help?lang=ar", hlDomains, hlPaths),
        )
        assertNull(HelplinePolicy.matchAddress("https://reddit.com/r/suicidewatch_other", hlDomains, hlPaths))
        assertNull(HelplinePolicy.matchAddress("https://reddit.com/r/gaming", hlDomains, hlPaths))
        assertEquals("helpline:988lifeline:2026-12-13", HelplinePolicy.dedupeKey("988Lifeline", "2026-12-13"))
    }
}
