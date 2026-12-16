package com.familyshield.agent.vpn

import java.io.File
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * #1827: Regression tests for Android helpline follow-ups from #1825 R3 review (`7662919146`, `7662960265`).
 *
 * Mutants:
 * - Call `recordSiteVisit(q.name, blocked = false)` unconditionally on `Action.FORWARD` → browsing-history & wiring tests fail.
 * - Report helpline alert when `pausedInternet = true` or `sinkholeAll = true` → Pause-Internet suppression test fails.
 */
class HelplineFollowUp1827Test {

    @Test
    fun `normal helpline forward alerts parent and never writes to browsing history`() {
        val decision = DnsFilterPolicy.Decision(DnsFilterPolicy.Action.FORWARD, reason = "helpline")
        val outcome = HelplinePolicy.vpnForwardOutcome(decision, pausedInternet = false, sinkholeAll = false)
        assertTrue(outcome.reportHelplineAlert)
        assertFalse(outcome.recordSiteVisit)
    }

    @Test
    fun `helpline DNS lookup during Pause Internet or sinkhole-all suppresses alert and browsing history`() {
        val decision = DnsFilterPolicy.Decision(DnsFilterPolicy.Action.FORWARD, reason = "helpline")

        val paused = HelplinePolicy.vpnForwardOutcome(decision, pausedInternet = true, sinkholeAll = false)
        assertFalse("must not raise 'stays open' alert from DNS lookup while Pause Internet drops traffic", paused.reportHelplineAlert)
        assertFalse(paused.recordSiteVisit)

        val sinkholed = HelplinePolicy.vpnForwardOutcome(decision, pausedInternet = false, sinkholeAll = true)
        assertFalse("must not raise 'stays open' alert while sinkhole-all drops traffic", sinkholed.reportHelplineAlert)
        assertFalse(sinkholed.recordSiteVisit)
    }

    @Test
    fun `non-helpline forwarded sites still record browsing history and never raise helpline alerts`() {
        for (reason in listOf("allowed", "default")) {
            val decision = DnsFilterPolicy.Decision(DnsFilterPolicy.Action.FORWARD, reason = reason)
            val outcome = HelplinePolicy.vpnForwardOutcome(decision, pausedInternet = false, sinkholeAll = false)
            assertFalse(outcome.reportHelplineAlert)
            assertTrue(outcome.recordSiteVisit)
        }
    }

    @Test
    fun `FilterVpnService wires FORWARD helpline alert and recordSiteVisit through HelplinePolicy_vpnForwardOutcome`() {
        val vpn = source("apps/child-android/app/src/main/java/com/familyshield/agent/vpn/FilterVpnService.kt")
        val forwardBranch = vpn.substringAfter("DnsFilterPolicy.Action.FORWARD -> {")
            .substringBefore("DnsFilterPolicy.Action.SINK -> {")
        assertTrue(forwardBranch.contains("HelplinePolicy.vpnForwardOutcome("))
        assertTrue(forwardBranch.contains("pausedInternet = config.pausedInternet"))
        assertTrue(forwardBranch.contains("sinkholeAll = mode == MODE_SINKHOLE_ALL"))
        assertTrue(forwardBranch.contains("if (outcome.reportHelplineAlert)"))
        assertTrue(forwardBranch.contains("if (outcome.recordSiteVisit)"))
    }

    @Test
    fun `Android Pause Internet pins sinkhole-all traffic drop with zero helpline alerts while phone calls stay open (#1811)`() {
        // #1811 (#617 7690918085): pin Android's existing runtime behavior without changing it.
        // 1. Pause Internet routes the VPN to MODE_SINKHOLE_ALL (dropping all non-DNS IP packets,
        //    so helpline websites cannot load while Pause Internet is active).
        val reset = source("apps/child-android/app/src/main/java/com/familyshield/agent/vpn/WebFilterConnectionReset.kt")
        assertTrue(
            "internetPaused must select MODE_SINKHOLE_ALL",
            reset.contains("val target = if (internetPausedNow || authorizedMode == FilterVpnService.MODE_SINKHOLE_ALL)"),
        )
        val vpn = source("apps/child-android/app/src/main/java/com/familyshield/agent/vpn/FilterVpnService.kt")
        assertTrue(
            "MODE_SINKHOLE_ALL must enter sinkhole loop",
            vpn.contains("if (mode == MODE_SINKHOLE_ALL)"),
        )

        // 2. Helpline alerts and browsing-history records remain suppressed under Pause Internet / sinkhole-all.
        val decision = DnsFilterPolicy.Decision(DnsFilterPolicy.Action.FORWARD, reason = "helpline")
        val pausedOutcome = HelplinePolicy.vpnForwardOutcome(decision, pausedInternet = true, sinkholeAll = true)
        assertFalse(pausedOutcome.reportHelplineAlert)
        assertFalse(pausedOutcome.recordSiteVisit)

        // 3. Phone calls stay open everywhere (dialer packages remain essential / never blocked).
        assertTrue(
            "Android dialer must remain essential so calls stay open during Pause/Lock",
            com.familyshield.agent.enforcement.EssentialPackages.isEssential("com.android.dialer"),
        )
        assertTrue(
            "Google Dialer must remain essential so calls stay open during Pause/Lock",
            com.familyshield.agent.enforcement.EssentialPackages.isEssential("com.google.android.dialer"),
        )
    }

    private fun source(relative: String): String {
        var dir: File? = File(System.getProperty("user.dir") ?: ".").absoluteFile
        while (dir != null) {
            val candidate = File(dir, relative)
            if (candidate.isFile) return candidate.readText()
            dir = dir.parentFile
        }
        throw AssertionError("not found from ${System.getProperty("user.dir")}: $relative")
    }
}
