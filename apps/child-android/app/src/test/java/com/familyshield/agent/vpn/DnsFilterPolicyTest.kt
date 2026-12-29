package com.familyshield.agent.vpn

import com.familyshield.agent.vpn.DnsFilterPolicy.Action
import com.familyshield.agent.vpn.DnsFilterPolicy.Config
import com.familyshield.agent.vpn.DnsFilterPolicy.EnforcementState
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/** Plan 1.4: the sinkhole's decision table. */
class DnsFilterPolicyTest {

    @Test
    fun `nothing configured forwards everything`() {
        assertEquals(Action.FORWARD, DnsFilterPolicy.decide("example.com", Config()).action)
        assertEquals(Action.FORWARD, DnsFilterPolicy.decide("www.google.com", Config()).action)
        assertEquals(Action.FORWARD, DnsFilterPolicy.decide("www.youtube.com", Config(youtubeMode = "off")).action)
    }

    @Test
    fun `blocked domain sinks itself and its subdomains, not look-alikes`() {
        val c = Config(blockedDomains = listOf("Blocked.example."))
        assertEquals(Action.SINK, DnsFilterPolicy.decide("blocked.example", c).action)
        assertEquals(Action.SINK, DnsFilterPolicy.decide("WWW.blocked.example.", c).action)
        assertEquals(Action.FORWARD, DnsFilterPolicy.decide("notblocked.example", c).action)
        assertEquals("blocked_domain:blocked.example", DnsFilterPolicy.decide("a.blocked.example", c).reason)
    }

    @Test
    fun `category domains from the pack sink with the category as reason`() {
        val c = Config(categoryDomains = mapOf("*.gambling.example" to "Gambling"))
        val d = DnsFilterPolicy.decide("play.gambling.example", c)
        assertEquals(Action.SINK, d.action)
        assertEquals("category:gambling", d.reason)
    }

    @Test
    fun `allowed domain beats blocked domain, category, safesearch and youtube`() {
        val c = Config(
            safeSearch = true, youtubeMode = "strict",
            allowedDomains = listOf("www.youtube.com", "blocked.example", "google.com"),
            blockedDomains = listOf("blocked.example"),
            categoryDomains = mapOf("blocked.example" to "x"),
        )
        assertEquals(Action.FORWARD, DnsFilterPolicy.decide("www.blocked.example", c).action)
        assertEquals(Action.FORWARD, DnsFilterPolicy.decide("www.youtube.com", c).action)
        assertEquals(Action.FORWARD, DnsFilterPolicy.decide("www.google.com", c).action)
    }

    @Test
    fun `pause-internet sinks everything including allowed domains`() {
        val c = Config(pausedInternet = true, allowedDomains = listOf("school.example"))
        assertEquals(Action.SINK, DnsFilterPolicy.decide("school.example", c).action)
        assertEquals("paused_internet", DnsFilterPolicy.decide("anything.example", c).reason)
    }

    @Test
    fun `safesearch rewrites the search engines to their enforcement hosts`() {
        val c = Config(safeSearch = true)
        assertEquals("forcesafesearch.google.com", DnsFilterPolicy.decide("www.google.com", c).target)
        assertEquals("forcesafesearch.google.com", DnsFilterPolicy.decide("google.co.uk", c).target)
        assertEquals("forcesafesearch.google.com", DnsFilterPolicy.decide("www.google.ae", c).target)
        assertEquals("strict.bing.com", DnsFilterPolicy.decide("www.bing.com", c).target)
        assertEquals("safe.duckduckgo.com", DnsFilterPolicy.decide("duckduckgo.com", c).target)
        // not search hosts
        assertEquals(Action.FORWARD, DnsFilterPolicy.decide("mail.google.com", c).action)
        assertEquals(Action.FORWARD, DnsFilterPolicy.decide("googleapis.com", c).action)
        assertEquals(Action.FORWARD, DnsFilterPolicy.decide("www.googleadservices.com", c).action)
        // the enforcement hosts themselves are never touched (no rewrite loop)
        assertEquals(Action.FORWARD, DnsFilterPolicy.decide("forcesafesearch.google.com", c).action)
    }

    @Test
    fun `youtube restricted mode rewrites the youtube hosts, strict or moderate`() {
        val strict = Config(youtubeMode = "strict")
        val moderate = Config(youtubeMode = "Moderate")
        for (h in listOf("www.youtube.com", "m.youtube.com", "youtubei.googleapis.com", "youtube.googleapis.com", "www.youtube-nocookie.com")) {
            assertEquals(h, "restrict.youtube.com", DnsFilterPolicy.decide(h, strict).target)
            assertEquals(h, "restrictmoderate.youtube.com", DnsFilterPolicy.decide(h, moderate).target)
        }
        assertEquals(Action.FORWARD, DnsFilterPolicy.decide("restrict.youtube.com", strict).action)
        assertEquals(Action.FORWARD, DnsFilterPolicy.decide("i.ytimg.com", strict).action)
        assertEquals(Action.FORWARD, DnsFilterPolicy.decide("www.youtube.com", Config(youtubeMode = "off")).action)
    }

    @Test
    fun `a blocked domain also sinks the enforcement host it points at (#825, Fable B1)`() {
        val youtubeBlocked = Config(youtubeMode = "strict", blockedDomains = listOf("youtube.com"))
        assertEquals(Action.SINK, DnsFilterPolicy.decide("restrict.youtube.com", youtubeBlocked).action)
        assertEquals(Action.SINK, DnsFilterPolicy.decide("restrictmoderate.youtube.com", youtubeBlocked).action)
        assertEquals(Action.SINK, DnsFilterPolicy.decide("forcesafesearch.google.com", Config(safeSearch = true, blockedDomains = listOf("google.com"))).action)
        assertEquals(Action.SINK, DnsFilterPolicy.decide("strict.bing.com", Config(safeSearch = true, blockedDomains = listOf("bing.com"))).action)
        // With nothing blocked the enforcement hosts are still forwarded.
        assertEquals(Action.FORWARD, DnsFilterPolicy.decide("restrict.youtube.com", Config(youtubeMode = "strict")).action)
        assertEquals(Action.FORWARD, DnsFilterPolicy.decide("forcesafesearch.google.com", Config(safeSearch = true)).action)
    }

    @Test
    fun `an explicit blocked domain sinks before the youtube or safesearch rewrite (#825)`() {
        val c = Config(
            safeSearch = true,
            youtubeMode = "strict",
            blockedDomains = listOf("youtube.com", "google.com", "bing.com"),
        )
        assertEquals(Action.SINK, DnsFilterPolicy.decide("www.youtube.com", c).action)
        assertEquals(Action.SINK, DnsFilterPolicy.decide("m.youtube.com", c).action)
        assertEquals("blocked_domain:youtube.com", DnsFilterPolicy.decide("www.youtube.com", c).reason)
        assertEquals(Action.SINK, DnsFilterPolicy.decide("www.google.com", c).action)
        assertEquals(Action.SINK, DnsFilterPolicy.decide("www.bing.com", c).action)
        // The rest of the rewrite still works for everything the parent did not block.
        assertEquals("restrict.youtube.com", DnsFilterPolicy.decide("youtubei.googleapis.com", c).target)
        assertEquals("forcesafesearch.google.com", DnsFilterPolicy.decide("google.ae", c).target)
    }

    @Test
    fun `safesearch off leaves the engines alone even with youtube strict`() {
        val c = Config(safeSearch = false, youtubeMode = "strict")
        assertEquals(Action.FORWARD, DnsFilterPolicy.decide("www.google.com", c).action)
        assertEquals(Action.REWRITE, DnsFilterPolicy.decide("www.youtube.com", c).action)
    }

    @Test
    fun `google search host detection`() {
        assertTrue(DnsFilterPolicy.isGoogleSearchHost("google.com"))
        assertTrue(DnsFilterPolicy.isGoogleSearchHost("www.google.com.au"))
        assertTrue(DnsFilterPolicy.isGoogleSearchHost("google.de"))
        assertFalse(DnsFilterPolicy.isGoogleSearchHost("accounts.google.com"))
        assertFalse(DnsFilterPolicy.isGoogleSearchHost("google.example.com"))
        assertFalse(DnsFilterPolicy.isGoogleSearchHost("notgoogle.com"))
    }

    // Issue #1079: a filter with no pack looked exactly like a working filter on child 2 — `sex.com` loaded
    // while the tunnel was up. These rows pin the three states; the mutant each names is "drop the
    // blockedCategories check" (an empty pack would then read as ENFORCING whenever it is marked loaded).

    @Test
    fun `a family that blocks no category reports NOT_APPLICABLE even with an empty pack`() {
        assertEquals(
            EnforcementState.NOT_APPLICABLE,
            DnsFilterPolicy.enforcement(Config(packLoaded = false, categoryDomains = emptyMap(), blockedCategories = emptyList())),
        )
        // …and the same when the pack is loaded and full: nothing is claimed about a category nobody blocks.
        assertEquals(
            EnforcementState.NOT_APPLICABLE,
            DnsFilterPolicy.enforcement(Config(categoryDomains = mapOf("x.example" to "pornography"), blockedCategories = emptyList())),
        )
    }

    @Test
    fun `a blocked category with a loaded pack reports ENFORCING`() {
        assertEquals(
            EnforcementState.ENFORCING,
            DnsFilterPolicy.enforcement(
                Config(categoryDomains = mapOf("sex.com" to "pornography"), blockedCategories = listOf("pornography")),
            ),
        )
    }

    @Test
    fun `a blocked category with no pack reports UNPROTECTED, which is the child-2 shape`() {
        assertEquals(
            EnforcementState.UNPROTECTED,
            DnsFilterPolicy.enforcement(Config(packLoaded = false, categoryDomains = emptyMap(), blockedCategories = listOf("pornography"))),
        )
        // A pack that is "loaded" but empty is the same lie: the category is blocked and nothing enforces it.
        assertEquals(
            EnforcementState.UNPROTECTED,
            DnsFilterPolicy.enforcement(Config(packLoaded = true, categoryDomains = emptyMap(), blockedCategories = listOf("pornography"))),
        )
    }

    @Test
    fun `the enforcement state changes nothing about what the filter does with a packet`() {
        // #1079 review note: the state is observability, not policy. Failing closed is a product decision that
        // was not taken, so an unprotected filter must still forward exactly as it did before this change.
        val unprotected = Config(
            categoryDomains = emptyMap(),
            packLoaded = false,
            blockedCategories = listOf("pornography"),
        )
        assertEquals(EnforcementState.UNPROTECTED, DnsFilterPolicy.enforcement(unprotected))
        assertEquals(Action.FORWARD, DnsFilterPolicy.decide("sex.com", unprotected).action)
    }

    @Test
    fun `a category list of blanks is no category, not a broken filter`() {
        // Hydrogen's #1097 note: `blockedCategories.isEmpty()` is not the question — a server sending ["", "  "]
        // blocks nothing, and calling that UNPROTECTED would raise an alarm over nothing.
        assertEquals(
            EnforcementState.NOT_APPLICABLE,
            DnsFilterPolicy.enforcement(Config(packLoaded = false, blockedCategories = listOf("", "  "))),
        )
    }

    @Test
    fun `a pack whose domains all normalise away does not count as enforcing`() {
        // Mutant: reading `config.categoryDomains.isNotEmpty()` instead of the normalised map — a pack of blank
        // or bare "*." entries would report ENFORCING with nothing to sink.
        assertEquals(
            EnforcementState.UNPROTECTED,
            DnsFilterPolicy.enforcement(
                Config(
                    packLoaded = true,
                    categoryDomains = mapOf("" to "pornography", "*." to "pornography"),
                    blockedCategories = listOf("pornography"),
                ),
            ),
        )
    }

    @Test
    fun `a bare asterisk is not a domain`() {
        // Mutant: leaving "*" as a normalised name keeps a junk pack non-empty, so an all-junk table reads
        // ENFORCING while nothing can be sunk. Found by the row above failing on the first run (1293 tests).
        assertEquals("", DnsFilterPolicy.normalize("*"))
        assertEquals("", DnsFilterPolicy.normalize("*."))
        assertEquals("example.com", DnsFilterPolicy.normalize("*.example.com"))
    }

    @Test
    fun `the three-fact overload asks the same question as the config`() {
        // Both src/main sites call this overload; if it drifts from the Config rule the report and the tunnel
        // would disagree about the same phone.
        val cases = listOf(
            Triple(emptyMap<String, String>(), false, emptyList<String>()),
            Triple(mapOf("sex.com" to "pornography"), true, listOf("pornography")),
            Triple(mapOf<String, String>(), false, listOf("pornography")),
            Triple(mapOf("sex.com" to "pornography"), false, listOf("pornography")),
        )
        for ((domains, stored, categories) in cases) {
            assertEquals(
                "domains=$domains stored=$stored categories=$categories",
                DnsFilterPolicy.enforcement(
                    Config(categoryDomains = domains, packLoaded = stored, blockedCategories = categories),
                ),
                DnsFilterPolicy.enforcement(domains, stored, categories),
            )
        }
    }

    @Test
    fun `blank and dotted names normalise`() {
        assertEquals(Action.FORWARD, DnsFilterPolicy.decide("", Config(pausedInternet = true)).action)
        assertEquals("example.com", DnsFilterPolicy.normalize(" *.Example.COM. "))
    }

    @Test
    fun `longest matching blocked domain wins regardless of rule order (#2519)`() {
        val broadFirst = Config(blockedDomains = listOf("youtube.com", "m.youtube.com"))
        val specificFirst = Config(blockedDomains = listOf("m.youtube.com", "youtube.com"))
        assertEquals("blocked_domain:m.youtube.com", DnsFilterPolicy.decide("m.youtube.com", broadFirst).reason)
        assertEquals("blocked_domain:m.youtube.com", DnsFilterPolicy.decide("sub.m.youtube.com", broadFirst).reason)
        assertEquals("blocked_domain:m.youtube.com", DnsFilterPolicy.decide("m.youtube.com", specificFirst).reason)
        assertEquals("blocked_domain:youtube.com", DnsFilterPolicy.decide("www.youtube.com", specificFirst).reason)
    }

    @Test
    fun `dotless blocked rule still blocks in decide while blockedAlertSubject keeps the queried host (#2519)`() {
        val c = Config(blockedDomains = listOf("com", "youtube.com"))
        val dotlessMatch = DnsFilterPolicy.decide("example.com", c)
        assertEquals(Action.SINK, dotlessMatch.action)
        assertEquals("blocked_domain:com", dotlessMatch.reason)
        assertEquals("example.com", DnsFilterPolicy.blockedAlertSubject("example.com", dotlessMatch.reason))
        // Longer dotted rule still beats the shorter dotless rule regardless of order.
        assertEquals("blocked_domain:youtube.com", DnsFilterPolicy.decide("www.youtube.com", c).reason)
        assertEquals("www.youtube.com", DnsFilterPolicy.blockedAlertSubject("www.youtube.com", "blocked_domain:com"))
    }

    @Test
    fun `blockedAlertSubject collapses subdomains to matching blocked_domain rule and guards mismatches (#2519)`() {
        assertEquals("youtube.com", DnsFilterPolicy.blockedAlertSubject("www.youtube.com", "blocked_domain:youtube.com"))
        assertEquals("youtube.com", DnsFilterPolicy.blockedAlertSubject("M.YOUTUBE.COM.", "blocked_domain:youtube.com"))
        assertEquals("youtube.com", DnsFilterPolicy.blockedAlertSubject("youtube.com", "blocked_domain:youtube.com"))
        // Mismatched rule does not replace the queried host.
        assertEquals("evil.example", DnsFilterPolicy.blockedAlertSubject("evil.example", "blocked_domain:youtube.com"))
        // Look-alike suffix must not match.
        assertEquals("notyoutube.com", DnsFilterPolicy.blockedAlertSubject("notyoutube.com", "blocked_domain:youtube.com"))
        // Category blocks keep the normalized queried host.
        assertEquals("play.gambling.example", DnsFilterPolicy.blockedAlertSubject("Play.Gambling.Example.", "category:gambling"))
        // Blank host stays empty.
        assertEquals("", DnsFilterPolicy.blockedAlertSubject("  ", "blocked_domain:youtube.com"))
    }
}
