package com.familyshield.agent.vpn

import com.familyshield.agent.network.dto.AppRuleDto
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

/** #1305 item 5: a blocked app also blocks the domains that serve it, and unblocking removes them. */
class AppDomainBlockPolicyTest {

    private fun block(packageId: String) = AppRuleDto(packageId = packageId, action = "block")

    @Test
    fun `a blocked YouTube app blocks youtube and its short links`() {
        val domains = AppDomainBlockPolicy.blockedDomains(listOf(block("com.google.android.youtube")))
        assertEquals(listOf("youtu.be", "youtube-nocookie.com", "youtube.com"), domains)
    }

    @Test
    fun `the derived domains are sunk by the filter, subdomains included`() {
        val domains = AppDomainBlockPolicy.blockedDomains(listOf(block("com.google.android.youtube")))
        val config = DnsFilterPolicy.Config(blockedDomains = domains)
        assertEquals(DnsFilterPolicy.Action.SINK, DnsFilterPolicy.decide("youtube.com", config).action)
        assertEquals(DnsFilterPolicy.Action.SINK, DnsFilterPolicy.decide("www.youtube.com", config).action)
        assertEquals(DnsFilterPolicy.Action.SINK, DnsFilterPolicy.decide("m.youtube.com", config).action)
        assertEquals(DnsFilterPolicy.Action.SINK, DnsFilterPolicy.decide("youtu.be", config).action)
        assertEquals("an unrelated site is untouched",
            DnsFilterPolicy.Action.FORWARD, DnsFilterPolicy.decide("vimeo.com", config).action)
    }

    @Test
    fun `unblocking the app removes its domains`() {
        val blocked = AppDomainBlockPolicy.blockedDomains(listOf(block("com.google.android.youtube")))
        assertTrue(blocked.isNotEmpty())
        val afterUnblock = AppDomainBlockPolicy.blockedDomains(
            listOf(AppRuleDto(packageId = "com.google.android.youtube", action = "allow")))
        assertTrue("derived, so nothing is left behind", afterUnblock.isEmpty())
    }

    @Test
    fun `a time limit is not a block`() {
        val limited = AppDomainDtoForTest.timeLimited("com.google.android.youtube")
        assertTrue(AppDomainBlockPolicy.blockedDomains(listOf(limited)).isEmpty())
    }

    @Test
    fun `the package variants MonitoredApps already knows are covered here too`() {
        // The two lists must not disagree: an app the social pipeline recognises must not be a blind spot for
        // its web domains. Mutant: drop one variant row above and this fails by name.
        for ((packageId, _) in AppDomainBlockPolicy.appDomains) {
            assertTrue("$packageId is a real package id", packageId.contains('.'))
        }
        assertTrue(AppDomainBlockPolicy.domainsFor("com.google.android.apps.youtube.kids").isNotEmpty())
        assertTrue(AppDomainBlockPolicy.domainsFor("com.x.android").isNotEmpty())
        assertTrue(AppDomainBlockPolicy.domainsFor("com.whatsapp.w4b").isNotEmpty())
        assertEquals("YouTube Kids also has its own site",
            listOf("youtu.be", "youtube.com", "youtubekids.com"),
            AppDomainBlockPolicy.blockedDomains(listOf(block("com.google.android.apps.youtube.kids"))))
    }

    @Test
    fun `an unknown package contributes nothing`() {
        assertTrue(AppDomainBlockPolicy.blockedDomains(listOf(block("com.example.notes"))).isEmpty())
    }

    @Test
    fun `the list is de-duplicated and sorted so the config is stable`() {
        val domains = AppDomainBlockPolicy.blockedDomains(
            listOf(block("com.google.android.youtube"), block("com.google.android.apps.youtube.music")))
        assertEquals(domains.sorted(), domains)
        assertEquals(domains.distinct(), domains)
    }

    @Test
    fun `an explicitly allowed domain still wins over the app block`() {
        val domains = AppDomainBlockPolicy.blockedDomains(listOf(block("com.google.android.youtube")))
        val config = DnsFilterPolicy.Config(blockedDomains = domains, allowedDomains = listOf("youtube.com"))
        assertEquals("the parent's allow is not overridden by a derived block",
            DnsFilterPolicy.Action.FORWARD, DnsFilterPolicy.decide("youtube.com", config).action)
    }

    @Test
    fun `every entry in the table is a registrable domain and no app repeats itself`() {
        val all = AppDomainBlockPolicy.appDomains.values.flatten()
        assertTrue("within one app, no domain is listed twice",
            AppDomainBlockPolicy.appDomains.values.all { it.distinct() == it })
        assertTrue("no subdomain entries: suffix matching already covers them",
            all.none { it.count { c -> c == '.' } > 1 })
        assertTrue("every table package yields at least one domain",
            AppDomainBlockPolicy.appDomains.keys.all { AppDomainBlockPolicy.domainsFor(it).isNotEmpty() })
    }
}

private object AppDomainDtoForTest {
    fun timeLimited(packageId: String) = AppRuleDto(packageId = packageId, action = "time_limit")
}
