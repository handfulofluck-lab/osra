package com.familyshield.agent.vpn

import com.familyshield.agent.network.dto.AppRuleDto
import com.familyshield.agent.network.dto.RuleSetDto
import com.familyshield.agent.network.dto.WebFilterRuleDto
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * #1051 way A: the pure rules of the block page for a blocked site whose page is in front in a browser.
 *
 * Mutants, one per row:
 * - a look-alike host or a shared video server matched by `youtube.com` -> [a blocked site covers itself and its
 *   subdomains only].
 * - an allowed domain losing to a block -> [an allowed site stays open].
 * - a blocked app's own site not covered -> [a blocked app's site is covered through the same rules].
 * - the retry window dropping the Home escalation (or sending Home on the first hit) -> [a repeat of the same rule
 *   inside five seconds sends the phone Home first].
 * - the block page allowed over SOS, a Ring or a Lock -> [the block page never comes over SOS, a Ring or a Lock].
 */
class SiteBlockPolicyTest {

    private fun rules(
        blocked: List<String> = emptyList(),
        allowed: List<String> = emptyList(),
        apps: List<AppRuleDto> = emptyList(),
    ) = RuleSetDto(
        id = "r-1",
        childId = "c-1",
        webFilter = WebFilterRuleDto(blockedDomains = blocked, allowedDomains = allowed),
        appRules = apps,
    )

    @Test
    fun `the host comes from the address-bar text as the path guard reads it`() {
        assertEquals("www.youtube.com", SiteBlockPolicy.hostOf("https://www.youtube.com/watch?v=abc#t=1"))
        assertEquals("m.youtube.com", SiteBlockPolicy.hostOf("m.youtube.com/results?search_query=x"))
        assertEquals("youtube.com", SiteBlockPolicy.hostOf("  YouTube.com  "))
        assertEquals("example.org", SiteBlockPolicy.hostOf("user@example.org:8080/a/b"))
        assertNull("a search draft is not an address", SiteBlockPolicy.hostOf("how to block youtube"))
        assertNull(SiteBlockPolicy.hostOf(null))
        assertNull(SiteBlockPolicy.hostOf(""))
        assertNull("a bare word is no host", SiteBlockPolicy.hostOf("localhost"))
    }

    @Test
    fun `a blocked site covers itself and its subdomains only`() {
        val r = rules(blocked = listOf("youtube.com"))
        assertEquals("youtube.com", SiteBlockPolicy.blockedRuleFor("https://www.youtube.com/watch?v=x", r))
        assertEquals("youtube.com", SiteBlockPolicy.blockedRuleFor("https://m.youtube.com/watch?v=x", r))
        assertEquals("youtube.com", SiteBlockPolicy.blockedRuleFor("https://youtube.com/", r))
        assertNull("a look-alike beside the rule is not covered", SiteBlockPolicy.blockedRuleFor("https://notyoutube.com/watch", r))
        assertNull("the rule as a prefix of another host is not covered", SiteBlockPolicy.blockedRuleFor("https://youtube.com.evil.example/watch", r))
        assertNull("the shared video server is not covered by blocking the site (way B/C stay out)", SiteBlockPolicy.blockedRuleFor("https://rr1---sn-x.googlevideo.com/videoplayback", r))
        assertNull("no rules: nothing", SiteBlockPolicy.blockedRuleFor("https://www.youtube.com/", null))
        assertNull("an unrelated allowed page", SiteBlockPolicy.blockedRuleFor("https://example.org/", r))
    }

    @Test
    fun `an allowed site stays open`() {
        val r = rules(blocked = listOf("youtube.com"), allowed = listOf("youtube.com"))
        assertNull("the parent's allow wins over the block", SiteBlockPolicy.blockedRuleFor("https://www.youtube.com/watch?v=x", r))
        val sub = rules(blocked = listOf("youtube.com"), allowed = listOf("music.youtube.com"))
        assertNull("an allowed subdomain wins for itself", SiteBlockPolicy.blockedRuleFor("https://music.youtube.com/", sub))
        assertEquals("and the rest of the site stays blocked", "youtube.com", SiteBlockPolicy.blockedRuleFor("https://www.youtube.com/", sub))
    }

    @Test
    fun `a blocked app's site is covered through the same rules`() {
        val r = rules(apps = listOf(AppRuleDto(packageId = "com.google.android.youtube", action = "block")))
        assertEquals("youtube.com", SiteBlockPolicy.blockedRuleFor("https://m.youtube.com/watch?v=x", r))
        val timeLimit = rules(apps = listOf(AppRuleDto(packageId = "com.google.android.youtube", action = "time_limit")))
        assertNull("a time limit is not a block", SiteBlockPolicy.blockedRuleFor("https://m.youtube.com/watch?v=x", timeLimit))
        val both = rules(blocked = listOf("youtube.com", "www.youtube.com"))
        assertEquals("the longest matching rule names the site", "www.youtube.com", SiteBlockPolicy.blockedRuleFor("https://www.youtube.com/watch", both))
    }

    @Test
    fun `a repeat of the same rule inside five seconds sends the phone Home first`() {
        val r = rules(blocked = listOf("youtube.com"))
        val url = "https://www.youtube.com/watch?v=x"
        assertEquals(SiteBlockPolicy.Trigger("youtube.com", sendHome = false), SiteBlockPolicy.decide(url, r, lastRule = null, lastAtMs = 0L, nowMs = 10_000L))
        assertEquals(SiteBlockPolicy.Trigger("youtube.com", sendHome = true), SiteBlockPolicy.decide(url, r, lastRule = "youtube.com", lastAtMs = 10_000L, nowMs = 14_999L))
        assertEquals("at the window edge still Home", SiteBlockPolicy.Trigger("youtube.com", sendHome = true), SiteBlockPolicy.decide(url, r, lastRule = "youtube.com", lastAtMs = 10_000L, nowMs = 15_000L))
        assertEquals("after the window the block page alone again", SiteBlockPolicy.Trigger("youtube.com", sendHome = false), SiteBlockPolicy.decide(url, r, lastRule = "youtube.com", lastAtMs = 10_000L, nowMs = 15_001L))
        assertEquals("another rule is a fresh hit", SiteBlockPolicy.Trigger("youtube.com", sendHome = false), SiteBlockPolicy.decide(url, r, lastRule = "example.com", lastAtMs = 10_000L, nowMs = 10_100L))
        assertNull(SiteBlockPolicy.decide("https://example.org/", r, lastRule = "youtube.com", lastAtMs = 10_000L, nowMs = 10_100L))
    }

    @Test
    fun `the block page never comes over SOS, a Ring or a Lock`() {
        assertTrue(SiteBlockPolicy.mayCoverPage(lockActive = false, ringing = false, sosShowing = false))
        assertFalse(SiteBlockPolicy.mayCoverPage(lockActive = true, ringing = false, sosShowing = false))
        assertFalse(SiteBlockPolicy.mayCoverPage(lockActive = false, ringing = true, sosShowing = false))
        assertFalse(SiteBlockPolicy.mayCoverPage(lockActive = false, ringing = false, sosShowing = true))
    }
}
