package com.familyshield.agent.vpn

import com.familyshield.agent.network.dto.RuleSetDto
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * #830 + blocked-site-names switch gating: the off-state rows, the blocked-only switch rows, the exclusion
 * list and the flag-on control.
 * Mutants: ignoring `siteNamesEnabled` on the phone lets visited sites upload while off; conflating
 * `blockedSiteNamesEnabled` with `siteNamesEnabled` lets visited sites upload when only blocked-site
 * names are on; ignoring `blocked` lets unblocked sites through or drops blocked ones.
 */
class SiteVisitGateTest {

    @Test
    fun `flag off keeps an unblocked name on the phone`() {
        assertFalse(SiteVisitGate.shouldUpload(siteNamesEnabled = false, blocked = false))
    }

    @Test
    fun `a blocked attempt is behind the flag too (Fable, blocker A)`() {
        // The alert is the hostless count; the activity stream carries no name while both flags are off.
        assertFalse(SiteVisitGate.shouldUpload(siteNamesEnabled = false, blocked = true))
    }

    @Test
    fun `blocked-only switch keeps visited sites off the queue and uploads blocked sites`() {
        // Mutant: returning `blockedSiteNamesEnabled` without checking `blocked` uploads visited sites.
        assertFalse(
            SiteVisitGate.shouldUpload(
                siteNamesEnabled = false,
                blocked = false,
                blockedSiteNamesEnabled = true,
            ),
        )
        // Mutant: checking only `siteNamesEnabled` drops blocked sites when only the new switch is on.
        assertTrue(
            SiteVisitGate.shouldUpload(
                siteNamesEnabled = false,
                blocked = true,
                blockedSiteNamesEnabled = true,
            ),
        )
        // Excluded hosts stay dropped even with blocked-site names on.
        assertFalse(
            SiteVisitGate.shouldUpload(
                siteNamesEnabled = false,
                blocked = true,
                excludedHost = true,
                blockedSiteNamesEnabled = true,
            ),
        )
    }

    @Test
    fun `RuleSetDto defaults both site-name switches off and keeps them independent`() {
        val defaults = RuleSetDto()
        assertFalse(defaults.siteNames)
        assertFalse(defaults.blockedSiteNames)

        val blockedOnly = RuleSetDto(siteNames = false, blockedSiteNames = true)
        assertFalse(blockedOnly.siteNames)
        assertTrue(blockedOnly.blockedSiteNames)
    }

    @Test
    fun `flag on uploads an unblocked name`() {
        assertTrue(SiteVisitGate.shouldUpload(siteNamesEnabled = true, blocked = false))
    }

    @Test
    fun `an excluded host never uploads`() {
        assertFalse(SiteVisitGate.shouldUpload(siteNamesEnabled = true, blocked = true, excludedHost = true))
    }

    @Test
    fun `the phone drops the same hosts the server drops`() {
        for (host in listOf(
            "api.osratech.com",
            "osratech.com",
            "forcesafesearch.google.com",
            "strict.bing.com",
            "restrict.youtube.com",
            "connectivitycheck.gstatic.com",
            "time.android.com",
            "",
        )) {
            assertTrue("$host should be excluded", SiteVisitGate.isExcludedHost(host))
        }
        for (host in listOf("example.com", "notosratech.com", "youtube.com")) {
            assertFalse("$host should not be excluded", SiteVisitGate.isExcludedHost(host))
        }
    }

    @Test
    fun `a DNS name is matched after its trailing dot and case are normalised`() {
        assertTrue(SiteVisitGate.isExcludedHost("API.OSRATECH.COM."))
        assertFalse(SiteVisitGate.isExcludedHost("Example.COM."))
    }
}
