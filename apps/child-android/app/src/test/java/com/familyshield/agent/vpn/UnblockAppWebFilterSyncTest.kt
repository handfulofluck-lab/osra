package com.familyshield.agent.vpn

import com.familyshield.agent.network.dto.AppRuleDto
import com.familyshield.agent.network.dto.WebFilterRuleDto
import java.io.File
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * #1439: unblocking an app must clear its auto-blocked websites in the child's web filter
 * near-instantly (without touching manually blocked domains) by:
 *  1. using a short sink TTL (<= 5s) instead of 30s so OS/browser resolvers do not hold 0.0.0.0,
 *  2. updating FilterVpnService config immediately whenever RuleRepository applies rules,
 *  3. detecting app-derived domain additions (connection reset) and removals (MODE_DNS cache flush)
 *     on `rules_updated`.
 */
class UnblockAppWebFilterSyncTest {

    private fun query(name: String, type: Int = DnsMessage.TYPE_A): ByteArray {
        val out = java.io.ByteArrayOutputStream()
        out.write(0x12); out.write(0x34)
        out.write(0x01); out.write(0x00)
        out.write(0); out.write(1); out.write(ByteArray(6))
        out.write(DnsMessage.encodeName(name))
        out.write(type ushr 8); out.write(type and 0xff); out.write(0); out.write(1)
        return out.toByteArray()
    }

    private fun firstAnswerTtl(response: ByteArray, questionEnd: Int): Int {
        // Answer starts with 2-byte pointer + 2-byte type + 2-byte class + 4-byte TTL.
        val o = questionEnd + 6
        return ((response[o].toInt() and 0xff) shl 24) or
            ((response[o + 1].toInt() and 0xff) shl 16) or
            ((response[o + 2].toInt() and 0xff) shl 8) or
            (response[o + 3].toInt() and 0xff)
    }

    @Test
    fun `default sink DNS answer uses a short TTL of at most 5 seconds so Chrome drops 0_0_0_0 promptly on unblock`() {
        // Mutant: leaving buildSink's default TTL at 30 s holds 0.0.0.0 in netd/Chrome after unblock.
        val qb = query("telegram.org")
        val q = DnsMessage.parseQuestion(qb)!!
        val resp = DnsMessage.buildSink(qb, q)
        val ttl = firstAnswerTtl(resp, q.questionEnd)
        assertTrue("default sink TTL must be in 1..5s (got $ttl)", ttl in 1..5)
    }

    @Test
    fun `FilterVpnService subscribes to RuleRepository applied updates and exposes ACTION_FLUSH_DNS_CACHE`() {
        // Mutant: dropping addRulesAppliedListener or ACTION_FLUSH_DNS_CACHE forces a poll/TTL wait after unblock.
        val vpn = sourceFile("app/src/main/java/com/familyshield/agent/vpn/FilterVpnService.kt")
        assertTrue("FilterVpnService must listen to rules.addRulesAppliedListener", vpn.contains("rules.addRulesAppliedListener("))
        assertTrue("FilterVpnService must remove its listener in onDestroy", vpn.contains("rules.removeRulesAppliedListener("))
        assertTrue("FilterVpnService must define ACTION_FLUSH_DNS_CACHE", vpn.contains("const val ACTION_FLUSH_DNS_CACHE"))
        assertTrue("FilterVpnService must expose flushDnsCache(context)", vpn.contains("fun flushDnsCache("))
        assertTrue("flushDnsCache must bind EXTRA_TARGET_INSTANCE_ID to currentInstanceId", vpn.contains(".setAction(ACTION_FLUSH_DNS_CACHE)") && vpn.contains("EXTRA_TARGET_INSTANCE_ID"))
        assertTrue("ACTION_FLUSH_DNS_CACHE must consult WebFilterConnectionReset.decideDnsCacheFlush", vpn.contains("WebFilterConnectionReset.decideDnsCacheFlush("))
    }

    @Test
    fun `decideDnsCacheFlush stops unestablished instances on stop race and only applies on matching active MODE_DNS`() {
        // Mutant (Codex 7362373793): omitting targetInstanceId or stopRequested allows a raced flush to revive a stopped service.
        assertEquals(
            WebFilterConnectionReset.DnsFlushAction.APPLY,
            WebFilterConnectionReset.decideDnsCacheFlush(
                targetInstanceId = 7L,
                currentInstanceId = 7L,
                serviceStopping = false,
                stopRequested = false,
                activeMode = FilterVpnService.MODE_DNS,
                hadEstablishedTunnel = true,
                internetPaused = false,
                consentPaused = false,
                transientResetActive = false,
            ),
        )
        assertEquals(
            WebFilterConnectionReset.DnsFlushAction.STOP_UNESTABLISHED,
            WebFilterConnectionReset.decideDnsCacheFlush(
                targetInstanceId = 7L,
                currentInstanceId = 8L,
                serviceStopping = false,
                stopRequested = false,
                activeMode = null,
                hadEstablishedTunnel = false,
                internetPaused = false,
                consentPaused = false,
                transientResetActive = false,
            ),
        )
        assertEquals(
            WebFilterConnectionReset.DnsFlushAction.IGNORE,
            WebFilterConnectionReset.decideDnsCacheFlush(
                targetInstanceId = 7L,
                currentInstanceId = 7L,
                serviceStopping = false,
                stopRequested = true,
                activeMode = FilterVpnService.MODE_DNS,
                hadEstablishedTunnel = true,
                internetPaused = false,
                consentPaused = false,
                transientResetActive = false,
            ),
        )
        assertEquals(
            WebFilterConnectionReset.DnsFlushAction.IGNORE,
            WebFilterConnectionReset.decideDnsCacheFlush(
                targetInstanceId = 7L,
                currentInstanceId = 7L,
                serviceStopping = false,
                stopRequested = false,
                activeMode = FilterVpnService.MODE_SINKHOLE_ALL,
                hadEstablishedTunnel = true,
                internetPaused = false,
                consentPaused = false,
                transientResetActive = false,
            ),
        )
    }

    @Test
    fun `CommandDispatcher rules_updated handles appRules changes for both block reset and unblock DNS cache flush`() {
        // Mutant: passing only webFilter to resetIfNeeded ignores appRules; omitting flushDnsCache leaves Chrome holding 0.0.0.0.
        val dispatcher = sourceFile("app/src/main/java/com/familyshield/agent/commands/CommandDispatcher.kt")
        val branch = dispatcher.substringAfter("\"rules_updated\" ->").substringBefore("\"locate_now\" ->")
        assertTrue("rules_updated must pass beforeAppRules to resetIfNeeded", branch.contains("beforeAppRules ="))
        assertTrue("rules_updated must pass afterAppRules to resetIfNeeded", branch.contains("afterAppRules ="))
        assertTrue("rules_updated must check hasRemovedBlockedDomains", branch.contains("hasRemovedBlockedDomains("))
        assertTrue("rules_updated must call FilterVpnService.flushDnsCache", branch.contains("FilterVpnService.flushDnsCache("))
    }

    @Test
    fun `unblocking an app reports removed blocked domains without triggering a block-mode connection reset`() {
        val manualOnly = WebFilterRuleDto(blockedDomains = listOf("manual-block.example"))
        val telegramBlocked = listOf(AppRuleDto(packageId = "org.telegram.messenger", action = "block"))

        assertTrue(
            "unblocking Telegram must report removed domains so DNS cache flush runs",
            WebFilterConnectionReset.hasRemovedBlockedDomains(
                before = manualOnly,
                after = manualOnly,
                beforeAppRules = telegramBlocked,
                afterAppRules = emptyList(),
            ),
        )
        assertFalse(
            "unblocking Telegram must not trigger a sinkhole_all block reset",
            WebFilterConnectionReset.shouldResetConnections(
                before = manualOnly,
                after = manualOnly,
                beforeAppRules = telegramBlocked,
                afterAppRules = emptyList(),
            ),
        )
        assertTrue(
            "blocking Telegram must trigger a connection reset for its app-derived domains",
            WebFilterConnectionReset.shouldResetConnections(
                before = manualOnly,
                after = manualOnly,
                beforeAppRules = emptyList(),
                afterAppRules = telegramBlocked,
            ),
        )
    }

    @Test
    fun `unblocking an app does not report removed domains if all of its domains are also manually blocked`() {
        val withManualTelegram = WebFilterRuleDto(
            blockedDomains = AppDomainBlockPolicy.blockedDomains(
                listOf(AppRuleDto(packageId = "org.telegram.messenger", action = "block")),
            ),
        )
        val telegramBlocked = listOf(AppRuleDto(packageId = "org.telegram.messenger", action = "block"))

        assertFalse(
            "manually blocked domains remain effectively blocked when app is unblocked",
            WebFilterConnectionReset.hasRemovedBlockedDomains(
                before = withManualTelegram,
                after = withManualTelegram,
                beforeAppRules = telegramBlocked,
                afterAppRules = emptyList(),
            ),
        )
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
