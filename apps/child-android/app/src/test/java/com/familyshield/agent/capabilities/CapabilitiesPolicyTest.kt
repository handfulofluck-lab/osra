package com.familyshield.agent.capabilities

import com.familyshield.agent.di.NetworkModule
import com.familyshield.agent.security.ProfilePolicy
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * ADR-0034 decision 1: the report the phone sends says what this phone can actually do.
 *
 * The rules that are easy to get wrong, and are pinned below: **`ready` needs the working path, not the
 * grant** (the lock needs the accessibility service to re-raise its screen, #368); a build that cannot do a
 * feature **omits it** rather than claiming `not_supported`, which is the server's word; and a weaker path the
 * agent still serves is `degraded`, not `unavailable`.
 */
class CapabilitiesPolicyTest {

    /** Every key the vocabulary has — what the Full build asks for. */
    private val GRANT_ALL = CapabilitiesPolicy.GRANT_WIRE.toSet()

    /** The Play artefact's list: the same minus notification access (ADR-0016 §4). */
    private val GRANT_FULL_MINUS_LISTENER = GRANT_ALL - "notification_listener"

    private fun facts(
        fullBuild: Boolean = true,
        applicable: Set<String> = GRANT_ALL,
        granted: Set<String> = emptySet(),
        accessibility: Boolean = false,
        overlay: Boolean = false,
        adminLocked: Boolean = false,
        filterSetUp: Boolean = true,
        tunnel: Boolean = true,
        backgroundLocation: Boolean = false,
        callSms: Boolean = true,
        profiles: ProfilePolicy.Report? = null,
        webFilter: com.familyshield.agent.vpn.DnsFilterPolicy.EnforcementState =
            com.familyshield.agent.vpn.DnsFilterPolicy.EnforcementState.NOT_APPLICABLE,
    ) = CapabilitiesPolicy.CapabilityFacts(
        versionName = "0.2.0",
        versionCode = 2,
        fullBuild = fullBuild,
        applicableGrants = applicable,
        grantedGrants = granted,
        accessibilityRunning = accessibility,
        canOverlay = overlay,
        adminLocked = adminLocked,
        webFilterSetUp = filterSetUp,
        tunnelRunning = tunnel,
        backgroundLocation = backgroundLocation,
        callSmsGranted = callSms,
        profiles = profiles,
        webFilter = webFilter,
    )

    @Test
    fun `every grant the vocabulary has is reported, in its order, with three states`() {
        val report = CapabilitiesPolicy.grants(
            facts(
                applicable = setOf("accessibility", "usage_access"),
                granted = setOf("accessibility"),
            ).copy(installUpdates = false),
        )
        assertEquals(CapabilitiesPolicy.GRANT_WIRE, report.keys.toList())
        assertEquals("granted", report["accessibility"])
        assertEquals("missing", report["usage_access"])
        assertEquals("not_applicable", report["overlay"])
        assertEquals("missing", report["install_updates"])
        assertNull(CapabilitiesPolicy.grants(facts())["install_updates"])
        assertNull(CapabilitiesPolicy.grants(facts(fullBuild = false).copy(installUpdates = true))["install_updates"])
    }

    @Test
    fun `the Play build reports notification access as not applicable, not missing`() {
        // ADR-0016 §4: the Play artefact has no listener, so asking its parent to grant notification access
        // would request a permission the build cannot use. The key still appears — it is a key Android has.
        val play = CapabilitiesPolicy.grants(facts(fullBuild = false, applicable = GRANT_FULL_MINUS_LISTENER))
        assertEquals("not_applicable", play["notification_listener"])
        val full = CapabilitiesPolicy.grants(facts(fullBuild = true, applicable = GRANT_ALL))
        assertEquals("missing", full["notification_listener"])
    }

    @Test
    fun `the lock is ready only when a path can hold it, not when the grants are there`() {
        // #368: an overlay-only lock shows once and Home takes it away, so a granted overlay with the service
        // off is still unavailable. That is what EnforceabilityPolicy already decides, and this must agree.
        assertEquals("unavailable", CapabilitiesPolicy.features(facts(overlay = true, accessibility = false))["lock_screen"])
        assertEquals("ready", CapabilitiesPolicy.features(facts(overlay = true, accessibility = true))["lock_screen"])
        assertEquals(
            "the accessibility path alone still holds the screen",
            "ready",
            CapabilitiesPolicy.features(facts(overlay = false, accessibility = true))["lock_screen"],
        )
    }

    @Test
    fun `the filter has no weaker path, so a tunnel that is down is unavailable`() {
        // #535 review, point 1: Android filters only through the tunnel. Reporting `degraded` there claimed a
        // weaker path that does not exist, and `pauseInternetOutcome` refuses on the same facts.
        val noConsent = facts(granted = emptySet(), filterSetUp = false, tunnel = false)
        assertEquals("unavailable", CapabilitiesPolicy.features(noConsent)["web_filter"])

        val consentNoTunnel = facts(granted = setOf("web_filter"), filterSetUp = true, tunnel = false)
        assertEquals("unavailable", CapabilitiesPolicy.features(consentNoTunnel)["web_filter"])

        val working = facts(granted = setOf("web_filter"), filterSetUp = true, tunnel = true)
        assertEquals("ready", CapabilitiesPolicy.features(working)["web_filter"])

        // Issue #1079, fail-visible (Claude 7143266097): the tunnel is up but the list that blocks the parent's
        // categories is not on the phone. Some of the filter still works — SafeSearch and the YouTube rewrite
        // need no pack — so the honest verdict is `degraded`, not `ready` and not `unavailable`. Mutant: leaving
        // this case on the `else` branch reports `ready`, which is the silence child 2 was given.
        val tunnelNoPack = facts(
            granted = setOf("web_filter"),
            filterSetUp = true,
            tunnel = true,
            webFilter = com.familyshield.agent.vpn.DnsFilterPolicy.EnforcementState.UNPROTECTED,
        )
        assertEquals("degraded", CapabilitiesPolicy.features(tunnelNoPack)["web_filter"])

        // And the two states that carry no bad news keep the old verdicts.
        val notApplicable = facts(
            granted = setOf("web_filter"),
            filterSetUp = true,
            tunnel = true,
            webFilter = com.familyshield.agent.vpn.DnsFilterPolicy.EnforcementState.NOT_APPLICABLE,
        )
        assertEquals("ready", CapabilitiesPolicy.features(notApplicable)["web_filter"])
        val enforcing = facts(
            granted = setOf("web_filter"),
            filterSetUp = true,
            tunnel = true,
            webFilter = com.familyshield.agent.vpn.DnsFilterPolicy.EnforcementState.ENFORCING,
        )
        assertEquals("ready", CapabilitiesPolicy.features(enforcing)["web_filter"])
    }

    @Test
    fun `app blocking needs the running service, pause_screen is retired, and pausing the internet needs a running tunnel`() {
        // Claude's #535 review (f7, f10) + #1454 item 5: pause_screen is retired; each remaining feature
        // defers to the policy the command itself uses, so the report cannot say ready for a refused command.
        assertTrue("pause_screen" !in CapabilitiesPolicy.features(facts(overlay = true, accessibility = true)))
        assertEquals("unavailable", CapabilitiesPolicy.features(facts(accessibility = false))["app_blocking"])
        assertEquals("ready", CapabilitiesPolicy.features(facts(accessibility = true))["app_blocking"])
        assertEquals("unavailable", CapabilitiesPolicy.features(facts(filterSetUp = false, tunnel = false))["pause_internet"])
        assertEquals("ready", CapabilitiesPolicy.features(facts(filterSetUp = true, tunnel = true))["pause_internet"])
    }

    @Test
    fun `pausing the internet is degraded, not unavailable, while the tunnel is down but set up`() {
        // The asymmetric case, decided in the #535 review (F-B): `web_filter` is unavailable on exactly these
        // facts, because nothing is filtered; `pause_internet` is degraded, because the dispatcher starts the
        // tunnel and waits for it before deciding, and the server never refuses `degraded`. Saying unavailable
        // here would refuse a command the phone would have carried out.
        val setUpNoTunnel = facts(granted = setOf("web_filter"), filterSetUp = true, tunnel = false)
        assertEquals("unavailable", CapabilitiesPolicy.features(setUpNoTunnel)["web_filter"])
        assertEquals("degraded", CapabilitiesPolicy.features(setUpNoTunnel)["pause_internet"])
    }

    @Test
    fun `location without background access is degraded, because the foreground path still answers`() {
        assertEquals("unavailable", CapabilitiesPolicy.features(facts())["location"])
        assertEquals(
            "degraded",
            CapabilitiesPolicy.features(facts(granted = setOf("location"), backgroundLocation = false))["location"],
        )
        assertEquals(
            "ready",
            CapabilitiesPolicy.features(facts(granted = setOf("location"), backgroundLocation = true))["location"],
        )
    }

    @Test
    fun `both editions report a PIN reset, ready only while the PIN can be stored (#1108)`() {
        for (full in listOf(true, false)) {
            val writable = facts(fullBuild = full).copy(pinStoreWritable = true)
            assertEquals("ready", CapabilitiesPolicy.features(writable)["reset_pin"])
            assertEquals("unavailable", CapabilitiesPolicy.features(facts(fullBuild = full))["reset_pin"])
        }
    }

    @Test
    fun `the pairing claim leaves the PIN reset out and changes nothing else (#1108)`() {
        val report = CapabilitiesPolicy.report("0.2.0", 2, "play", facts(fullBuild = false).copy(pinStoreWritable = true))!!
        val claim = CapabilitiesPolicy.forPairingClaim(report)

        @Suppress("UNCHECKED_CAST")
        val features = report["features"] as Map<String, Any?>
        assertEquals("ready", features["reset_pin"])
        assertEquals(report + ("features" to (features - "reset_pin")), claim)
        assertTrue(
            "the first regular report must read as a change, or the reset stays unknown to the server",
            CapabilityUploadPolicy.fingerprint(claim) != CapabilityUploadPolicy.fingerprint(report),
        )
    }

    /** Mutant: say it while device admin is on, or in the pairing claim, which an older server would refuse. */
    @Test
    fun `a setup without device admin is reported while it is off, and not in the pairing claim`() {
        val off = facts().let { it.copy(grantedGrants = it.grantedGrants - "device_admin", setupWithoutAdmin = true) }
        val report = CapabilitiesPolicy.report("0.2.0", 2, "play", off)!!
        assertEquals(true, report["deviceAdminSkipped"])
        assertTrue(CapabilityUploadPolicy.fingerprint(report) != CapabilityUploadPolicy.fingerprint(report - "deviceAdminSkipped"))
        assertFalse("deviceAdminSkipped" in CapabilitiesPolicy.forPairingClaim(report))
        val on = off.copy(grantedGrants = off.grantedGrants + "device_admin")
        assertFalse("deviceAdminSkipped" in CapabilitiesPolicy.report("0.2.0", 2, "play", on)!!)
        assertFalse("deviceAdminSkipped" in CapabilitiesPolicy.report("0.2.0", 2, "play", off.copy(setupWithoutAdmin = false))!!)
    }

    @Test
    fun `the Play build says nothing about the two features it cannot do`() {
        // `not_supported` is the server's word from its static table (A1). A device that claimed it would be
        // shown as `unavailable`, so the Play artefact omits the keys instead of reporting a state it cannot
        // honestly hold.
        val play = CapabilitiesPolicy.features(facts(fullBuild = false, granted = setOf("notification_listener")))
        assertTrue("no key at all", "notification_scan" !in play && "call_sms_log" !in play)
        val full = CapabilitiesPolicy.features(facts(fullBuild = true, granted = setOf("notification_listener")))
        assertEquals("ready", full["notification_scan"])
        assertEquals("unavailable", CapabilitiesPolicy.features(facts(fullBuild = true, callSms = false))["call_sms_log"])
    }

    @Test
    fun `the uninstall guard needs the admin and the service, and screen time needs usage access`() {
        assertEquals(
            "unavailable",
            CapabilitiesPolicy.features(facts(granted = setOf("device_admin"), accessibility = false))["uninstall_guard"],
        )
        assertEquals(
            "ready",
            CapabilitiesPolicy.features(facts(granted = setOf("device_admin"), accessibility = true))["uninstall_guard"],
        )
        assertEquals("unavailable", CapabilitiesPolicy.features(facts())["screen_time"])
        assertEquals("ready", CapabilitiesPolicy.features(facts(granted = setOf("usage_access")))["screen_time"])
    }

    @Test
    fun `profiles travel when they were read, and are absent when they were not`() {
        val withProfiles = CapabilitiesPolicy.report(
            "0.2.0",
            2,
            "full",
            facts(profiles = ProfilePolicy.Report(1, listOf("clone"))),
        )!!
        assertEquals(mapOf("others" to 1, "kinds" to listOf("clone")), withProfiles["profiles"])

        val without = CapabilitiesPolicy.report("0.2.0", 2, "full", facts(profiles = null))!!
        assertTrue("a report without profiles leaves the stored value alone", "profiles" !in without)
    }

    @Test
    fun `the client block is the same build the header names`() {
        val report = CapabilitiesPolicy.report("0.2", 2, "full", facts())!!
        @Suppress("UNCHECKED_CAST")
        val client = report["client"] as Map<String, Any?>
        assertEquals("child-android", client["app"])
        assertEquals("the padded version, not the raw one", "0.2.0", client["version"])
        assertEquals(2, client["build"])
        assertEquals("full", client["flavour"])
    }

    @Test
    fun `a build that cannot name itself sends no report`() {
        // A report whose client block fails the strict schema rejects the whole upload, so it is not sent.
        assertNull(CapabilitiesPolicy.report("0.2.0-rc1", 2, "full", facts()))
        assertNull(CapabilitiesPolicy.report(null, 2, "full", facts()))
    }

    @Test
    fun `pendingUpdate travels only for Full builds when readyBuild exceeds installed version`() {
        val detectedAtMs = 1_765_400_000_000L
        val fullPending = CapabilitiesPolicy.report(
            "0.2.0",
            1688,
            "full",
            facts(fullBuild = true).copy(
                pendingUpdateBuild = 1719L,
                pendingUpdateDetectedAtMs = detectedAtMs,
            ),
        )!!
        @Suppress("UNCHECKED_CAST")
        val pending = fullPending["pendingUpdate"] as Map<String, Any?>
        assertEquals(1688, pending["currentBuild"])
        assertEquals(1719L, pending["readyBuild"])
        assertEquals(java.time.Instant.ofEpochMilli(detectedAtMs).toString(), pending["detectedAt"])

        val notNewer = CapabilitiesPolicy.report(
            "0.2.0",
            1719,
            "full",
            facts(fullBuild = true).copy(pendingUpdateBuild = 1719L),
        )!!
        assertTrue("equal version must not report pendingUpdate", "pendingUpdate" !in notNewer)

        val playPending = CapabilitiesPolicy.report(
            "0.2.0",
            1688,
            "play",
            facts(fullBuild = false).copy(pendingUpdateBuild = 1719L),
        )!!
        assertTrue("Play build must never emit pendingUpdate", "pendingUpdate" !in playPending)
    }

    @Test
    fun `Full emits the confirmed update block and Play omits update and source`() {
        val progress = com.familyshield.agent.update.UpdateProgressReport(
            channel = "test",
            lastCheckAt = "2026-12-12T10:00:00Z",
            lastResult = "failed",
            failureCode = "network",
        )
        val full = CapabilitiesPolicy.report(
            "0.2.0",
            2,
            "full",
            facts(fullBuild = true).copy(update = progress),
        )!!
        @Suppress("UNCHECKED_CAST")
        val update = full["update"] as Map<String, Any?>
        assertEquals("test", update["channel"])
        assertEquals("2026-12-12T10:00:00Z", update["lastCheckAt"])
        assertEquals("failed", update["lastResult"])
        assertEquals("network", update["failureCode"])
        assertTrue("no source field belongs on Android", "source" !in full)

        val play = CapabilitiesPolicy.report(
            "0.2.0",
            2,
            "play",
            facts(fullBuild = false).copy(update = progress),
        )!!
        assertTrue("Play must omit update", "update" !in play)
        assertTrue("Play must not claim source store", "source" !in play)
    }

    @Test
    fun `non failed update wire form omits failure code`() {
        val progress = com.familyshield.agent.update.UpdateProgressReport(
            channel = "stable",
            lastCheckAt = "2026-12-12T10:00:00Z",
            lastResult = "up_to_date",
        )
        val report = CapabilitiesPolicy.report(
            "0.2.0",
            2,
            "full",
            facts(fullBuild = true).copy(update = progress),
        )!!
        val json = NetworkModule.provideMoshi().adapter(Map::class.java).toJson(report)
        assertFalse(json.contains("failureCode"))
    }

    @Test
    fun `Full without a completed check omits the update block`() {
        val report = CapabilitiesPolicy.report("0.2.0", 2, "full", facts(fullBuild = true))!!
        assertTrue("update" !in report)
    }
}
