package com.familyshield.agent.capabilities

import com.familyshield.agent.capabilities.DuplicateAgentPolicy.DetectionResult
import com.familyshield.agent.capabilities.DuplicateAgentPolicy.LookupResult
import com.familyshield.agent.capabilities.DuplicateAgentPolicy.SiblingOpenRoute
import com.familyshield.agent.capabilities.DuplicateAgentPolicy.SiblingTrust
import com.familyshield.agent.capabilities.DuplicateAgentPolicy.SignatureCheck
import java.io.File
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * ADR-0039 D1: two OSRA Kids apps on one Android phone.
 *
 * Mutants pinned here:
 * 1. Including `ownPackage` in [DuplicateAgentPolicy.siblingPackages] reports self as a duplicate.
 * 2. Matching by prefix (`startsWith("com.osratech.child")`) flags spoofed package IDs.
 * 3. Mapping [LookupResult.ERROR] to [DetectionResult.NotInstalled] turns a read failure into
 *    `duplicateAgent: false` ("all fine") instead of omitting the key completely.
 * 4. Returning a non-null [DuplicateAgentPolicy.parentSettingsTarget] while unpaired or for `ownPackage`
 *    would expose removal outside Parent Settings or target this app itself.
 * 5. Launching a sibling whose signing certificate is foreign or unreadable (`SignatureCheck.FOREIGN_KEY`
 *    or `SignatureCheck.UNREADABLE`) would hand a parent over to a look-alike app; both must route
 *    to [SiblingOpenRoute.APP_INFO_FALLBACK] while keeping `duplicateAgent = true`.
 * 6. Including `ownCertSha256` when `isDebug = false` would trust an unconfigured release key.
 * 7. Keeping `duplicateAgent` inside [CapabilitiesPolicy.forPairingClaim] would fail pairing on
 *    older API servers that reject unknown capability keys.
 * 8. Dropping a sibling `<package>` from `AndroidManifest.xml` `<queries>` breaks Android 11+
 *    package visibility; adding `QUERY_ALL_PACKAGES` or `REQUEST_DELETE_PACKAGES` breaks Play rules.
 */
class DuplicateAgentPolicyTest {

    private fun baseFacts(duplicateAgent: Boolean? = null) = CapabilitiesPolicy.CapabilityFacts(
        versionName = "0.2.0",
        versionCode = 2,
        fullBuild = true,
        applicableGrants = CapabilitiesPolicy.GRANT_WIRE.toSet(),
        grantedGrants = setOf("accessibility", "usage_access"),
        accessibilityRunning = true,
        canOverlay = true,
        adminLocked = false,
        webFilterSetUp = true,
        tunnelRunning = true,
        backgroundLocation = true,
        callSmsGranted = true,
        profiles = null,
        duplicateAgent = duplicateAgent,
    )

    @Test
    fun `every ordered pair of known OSRA Kids package IDs detects the sibling and never self`() {
        val known = DuplicateAgentPolicy.KNOWN_PACKAGES
        assertEquals(
            listOf("com.osratech.child", "com.osratech.osrakids", "com.osratech.child.full"),
            known,
        )
        for (own in known) {
            assertFalse("ownPackage $own must not appear in siblingPackages", own in DuplicateAgentPolicy.siblingPackages(own))
            for (sibling in known) {
                if (sibling == own) continue
                val queried = mutableListOf<String>()
                val result = DuplicateAgentPolicy.detect(
                    ownPackage = own,
                    lookup = { pkg ->
                        queried += pkg
                        if (pkg == sibling) LookupResult.INSTALLED else LookupResult.NOT_FOUND
                    },
                    verifySignature = { SignatureCheck.TRUSTED_KEY },
                )
                assertEquals(
                    "pair ($own -> $sibling)",
                    DetectionResult.Installed(sibling, SiblingTrust.OUR_APP),
                    result,
                )
                assertEquals("pair ($own -> $sibling) wire value", true, DuplicateAgentPolicy.wireValue(result))
                assertFalse("ownPackage $own must never be looked up", own in queried)
            }
        }
    }

    @Test
    fun `signature verification opens our key, never opens foreign key, and treats unreadable as foreign`() {
        // Row 1: signed by one of our own known keys -> OUR_APP -> launches the other app.
        val trusted = DuplicateAgentPolicy.detect(
            ownPackage = "com.osratech.osrakids",
            lookup = { pkg -> if (pkg == "com.osratech.child.full") LookupResult.INSTALLED else LookupResult.NOT_FOUND },
            verifySignature = { SignatureCheck.TRUSTED_KEY },
        )
        assertEquals(DetectionResult.Installed("com.osratech.child.full", SiblingTrust.OUR_APP), trusted)
        assertEquals(true, DuplicateAgentPolicy.wireValue(trusted))
        assertEquals(
            SiblingOpenRoute.LAUNCH_OTHER_APP,
            DuplicateAgentPolicy.openRoute((trusted as DetectionResult.Installed).trust, hasLaunchIntent = true),
        )
        assertEquals(
            SiblingOpenRoute.APP_INFO_FALLBACK,
            DuplicateAgentPolicy.openRoute(trusted.trust, hasLaunchIntent = false),
        )

        // Row 2: foreign signing key -> UNVERIFIED -> never opens the app, routes to App Info; report stays true.
        val foreign = DuplicateAgentPolicy.detect(
            ownPackage = "com.osratech.osrakids",
            lookup = { pkg -> if (pkg == "com.osratech.child.full") LookupResult.INSTALLED else LookupResult.NOT_FOUND },
            verifySignature = { SignatureCheck.FOREIGN_KEY },
        )
        assertEquals(DetectionResult.Installed("com.osratech.child.full", SiblingTrust.UNVERIFIED), foreign)
        assertEquals(true, DuplicateAgentPolicy.wireValue(foreign))
        assertEquals(
            SiblingOpenRoute.APP_INFO_FALLBACK,
            DuplicateAgentPolicy.openRoute((foreign as DetectionResult.Installed).trust, hasLaunchIntent = true),
        )

        // Row 3: unreadable signature -> counts as foreign (UNVERIFIED) -> never opens the app, routes to App Info; report stays true.
        val unreadable = DuplicateAgentPolicy.detect(
            ownPackage = "com.osratech.osrakids",
            lookup = { pkg -> if (pkg == "com.osratech.child.full") LookupResult.INSTALLED else LookupResult.NOT_FOUND },
            verifySignature = { SignatureCheck.UNREADABLE },
        )
        assertEquals(DetectionResult.Installed("com.osratech.child.full", SiblingTrust.UNVERIFIED), unreadable)
        assertEquals(true, DuplicateAgentPolicy.wireValue(unreadable))
        assertEquals(
            SiblingOpenRoute.APP_INFO_FALLBACK,
            DuplicateAgentPolicy.openRoute((unreadable as DetectionResult.Installed).trust, hasLaunchIntent = true),
        )
    }

    @Test
    fun `trustedCertsForBuild only includes own test key in debug builds and fails safe when unconfigured in release`() {
        val releaseCert = "a".repeat(64)
        val debugOwnCert = "b".repeat(64)

        // Unconfigured release -> empty trusted set (every sibling routes to App Info).
        assertEquals(
            emptySet<String>(),
            DuplicateAgentPolicy.trustedCertsForBuild(
                configuredCsv = "",
                ownCertSha256 = debugOwnCert,
                isDebug = false,
            ),
        )

        // Configured release -> only configured certs, never ownCertSha256.
        assertEquals(
            setOf(releaseCert),
            DuplicateAgentPolicy.trustedCertsForBuild(
                configuredCsv = " ${releaseCert.uppercase()} , not-a-sha256 ",
                ownCertSha256 = debugOwnCert,
                isDebug = false,
            ),
        )

        // Debug build -> configured certs plus own debug/test cert.
        assertEquals(
            setOf(releaseCert, debugOwnCert),
            DuplicateAgentPolicy.trustedCertsForBuild(
                configuredCsv = releaseCert,
                ownCertSha256 = debugOwnCert.uppercase(),
                isDebug = true,
            ),
        )

        // hexToBytes decodes 64 hex chars to 32 bytes.
        val decoded = DuplicateAgentPolicy.hexToBytes("00" + "ff".repeat(31))
        assertEquals(32, decoded.size)
        assertArrayEquals(ByteArray(32) { i -> if (i == 0) 0.toByte() else (-1).toByte() }, decoded)
    }

    @Test
    fun `self only installed returns NotInstalled and wire value false`() {
        for (own in DuplicateAgentPolicy.KNOWN_PACKAGES) {
            val result = DuplicateAgentPolicy.detect(
                ownPackage = own,
                lookup = { pkg -> if (pkg == own) LookupResult.INSTALLED else LookupResult.NOT_FOUND },
            )
            assertEquals(DetectionResult.NotInstalled, result)
            assertEquals(false, DuplicateAgentPolicy.wireValue(result))
            assertFalse(DuplicateAgentPolicy.showUnpairedNotice(result, selfPaired = false))
            assertNull(DuplicateAgentPolicy.uninstallTarget(own, result, selfPaired = true))
        }
    }

    @Test
    fun `closed exact-match list ignores spoofed prefixes`() {
        val spoofedInstalled = setOf(
            "com.osratech.child.fake",
            "com.osratech.child.full.fake",
            "com.osratech.osrakids.clone",
            "com.osratech.parent",
        )
        val queried = mutableListOf<String>()
        val result = DuplicateAgentPolicy.detect(
            ownPackage = "com.osratech.child.full",
            lookup = { pkg ->
                queried += pkg
                if (pkg in spoofedInstalled) LookupResult.INSTALLED else LookupResult.NOT_FOUND
            },
        )
        assertEquals(DetectionResult.NotInstalled, result)
        assertTrue("only known sibling IDs are queried", queried.all { it in DuplicateAgentPolicy.KNOWN_PACKAGES })
    }

    @Test
    fun `read failure yields Unknown, omits duplicateAgent from report, and shows neither fine nor warning`() {
        val result = DuplicateAgentPolicy.detect(
            ownPackage = "com.osratech.child.full",
            lookup = { LookupResult.ERROR },
        )
        assertEquals(DetectionResult.Unknown, result)
        assertNull("Unknown must map to null so the key is omitted", DuplicateAgentPolicy.wireValue(result))
        assertFalse(
            "read failure must not show an unpaired warning",
            DuplicateAgentPolicy.showUnpairedNotice(result, selfPaired = false),
        )
        assertNull(
            "read failure must not offer an action in Parent Settings",
            DuplicateAgentPolicy.uninstallTarget("com.osratech.child.full", result, selfPaired = true),
        )

        val report = CapabilitiesPolicy.report(
            versionName = "0.2.0",
            versionCode = 2,
            flavour = "full",
            facts = baseFacts(duplicateAgent = DuplicateAgentPolicy.wireValue(result)),
        )!!
        assertFalse(
            "capability report must omit duplicateAgent when PackageManager lookup failed",
            CapabilitiesPolicy.KEY_DUPLICATE_AGENT in report,
        )
    }

    @Test
    fun `partial read failure with another sibling confirmed installed still reports Installed`() {
        val result = DuplicateAgentPolicy.detect(
            ownPackage = "com.osratech.child.full",
            lookup = { pkg ->
                when (pkg) {
                    "com.osratech.child" -> LookupResult.ERROR
                    "com.osratech.osrakids" -> LookupResult.INSTALLED
                    else -> LookupResult.NOT_FOUND
                }
            },
            verifySignature = { SignatureCheck.FOREIGN_KEY },
        )
        assertEquals(DetectionResult.Installed("com.osratech.osrakids", SiblingTrust.UNVERIFIED), result)
        assertEquals(true, DuplicateAgentPolicy.wireValue(result))
    }

    @Test
    fun `parentSettingsTarget requires paired state, known sibling, and never targets self`() {
        val installed = DetectionResult.Installed("com.osratech.child", SiblingTrust.OUR_APP)
        assertEquals(
            DuplicateAgentPolicy.ParentSettingsTarget("com.osratech.child", SiblingTrust.OUR_APP),
            DuplicateAgentPolicy.parentSettingsTarget("com.osratech.child.full", installed, selfPaired = true),
        )
        assertNull(
            "unpaired onboarding must never expose an action target",
            DuplicateAgentPolicy.parentSettingsTarget("com.osratech.child.full", installed, selfPaired = false),
        )
        assertNull(
            "must never target self even if passed a crafted DetectionResult",
            DuplicateAgentPolicy.parentSettingsTarget("com.osratech.child", installed, selfPaired = true),
        )
        assertNull(
            "must never target a package outside KNOWN_PACKAGES",
            DuplicateAgentPolicy.parentSettingsTarget(
                "com.osratech.child.full",
                DetectionResult.Installed("com.example.other", SiblingTrust.OUR_APP),
                selfPaired = true,
            ),
        )
    }

    @Test
    fun `showUnpairedNotice is true only when unpaired and a sibling is installed`() {
        val installed = DetectionResult.Installed("com.osratech.child", SiblingTrust.UNVERIFIED)
        assertTrue(DuplicateAgentPolicy.showUnpairedNotice(installed, selfPaired = false))
        assertFalse(DuplicateAgentPolicy.showUnpairedNotice(installed, selfPaired = true))
        assertFalse(DuplicateAgentPolicy.showUnpairedNotice(DetectionResult.NotInstalled, selfPaired = false))
        assertFalse(DuplicateAgentPolicy.showUnpairedNotice(DetectionResult.Unknown, selfPaired = false))
    }

    @Test
    fun `CapabilitiesPolicy emits duplicateAgent on regular report and strips it on pairing claim`() {
        for (value in listOf(true, false)) {
            val report = CapabilitiesPolicy.report("0.2.0", 2, "play", baseFacts(duplicateAgent = value))!!
            assertEquals(value, report[CapabilitiesPolicy.KEY_DUPLICATE_AGENT])

            val claim = CapabilitiesPolicy.forPairingClaim(report)
            assertFalse(
                "pairing claim must omit duplicateAgent so older APIs never reject pairing",
                CapabilitiesPolicy.KEY_DUPLICATE_AGENT in claim,
            )
            assertTrue(
                "regular report must differ from claim fingerprint so first post-pair upload sends duplicateAgent",
                CapabilityUploadPolicy.fingerprint(claim) != CapabilityUploadPolicy.fingerprint(report),
            )
        }
    }

    @Test
    fun `manifest declares narrow queries for all three OSRA Kids IDs with no new broad permissions`() {
        val manifest = sourceFile("app/src/main/AndroidManifest.xml")
        val manifestNoComments = manifest.replace(Regex("<!--[\\s\\S]*?-->"), "")
        val queriesBlock = Regex("<queries>[\\s\\S]*?</queries>").find(manifestNoComments)?.value
            ?: throw AssertionError("missing <queries> block in src/main/AndroidManifest.xml")
        for (pkg in DuplicateAgentPolicy.KNOWN_PACKAGES) {
            assertTrue(
                "src/main/AndroidManifest.xml <queries> must declare <package android:name=\"$pkg\" />",
                queriesBlock.contains("""android:name="$pkg""""),
            )
        }
        assertFalse("must not declare QUERY_ALL_PACKAGES", manifestNoComments.contains("QUERY_ALL_PACKAGES"))
        assertFalse("must not declare REQUEST_DELETE_PACKAGES", manifestNoComments.contains("REQUEST_DELETE_PACKAGES"))
    }

    @Test
    fun `wiring connects CapabilityReporter, checks signing certificates, and keeps action inside ParentSettings only`() {
        val reporter = sourceFile("app/src/main/java/com/familyshield/agent/capabilities/CapabilityReporter.kt")
        assertTrue(reporter.contains("DuplicateAgentDetector(context)"))
        assertTrue(reporter.contains("DuplicateAgentPolicy.wireValue(duplicateAgent.detect())"))

        val pairing = sourceFile("app/src/main/java/com/familyshield/agent/setup/PairingActivity.kt")
        val parentSettingsBody = pairing.substringAfter("private fun showParentSettings(").substringBefore("private fun duplicateAgentLine(")
        assertTrue("showParentSettings must render duplicateAgentLine()", parentSettingsBody.contains("duplicateAgentLine()"))
        // Ensure openDuplicateAgent is only referenced inside duplicateAgentLine (2 branches) and its own definition.
        assertEquals(
            "openDuplicateAgent must only be called from duplicateAgentLine inside ParentSettings",
            3,
            pairing.split("openDuplicateAgent").size - 1,
        )
        assertTrue(
            "openDuplicateAgent must gate getLaunchIntentForPackage on SiblingTrust.OUR_APP",
            pairing.contains("target.trust == com.familyshield.agent.capabilities.DuplicateAgentPolicy.SiblingTrust.OUR_APP"),
        )
        assertFalse(
            "must not read DevicePolicyManager.activeAdmins",
            pairing.contains(".activeAdmins") || pairing.contains("getActiveAdmins("),
        )

        val detector = sourceFile("app/src/main/java/com/familyshield/agent/capabilities/DuplicateAgentDetector.kt")
        assertTrue("detector must verify sibling certificates via hasSigningCertificate", detector.contains("hasSigningCertificate("))
        assertFalse("release logs must not interpolate packageName", detector.contains("\$packageName"))

        // Wiring checks for DuplicateAgentRemovalGrace (Ahmed 8302127414 conditions 1-5):
        val policySource = sourceFile("app/src/main/java/com/familyshield/agent/capabilities/DuplicateAgentPolicy.kt")
        assertFalse("removal grace must be in-memory only (no SharedPreferences)", policySource.contains("SharedPreferences"))
        assertFalse("removal grace must be in-memory only (no DataStore)", policySource.contains("DataStore"))

        val service = sourceFile("app/src/main/java/com/familyshield/agent/services/AccessibilityMonitorService.kt")
        assertTrue("service must clear removal grace on screen off", service.contains("ACTION_SCREEN_OFF -> {\n                    com.familyshield.agent.capabilities.DuplicateAgentRemovalGrace.clear()"))
        assertTrue("service must clear removal grace on package removal/replacement", service.contains("DuplicateAgentRemovalGrace.onPackageRemovedOrReplaced(packageId)"))
        assertTrue("service must clear removal grace onDestroy", service.contains("override fun onDestroy() {\n        com.familyshield.agent.capabilities.DuplicateAgentRemovalGrace.clear()"))
        assertTrue("service must gate enforceVisibleBlocks via DuplicateAgentRemovalGrace", service.contains("DuplicateAgentRemovalGrace.shouldExemptBlockOverlay("))

        val settings = sourceFile("app/src/main/java/com/familyshield/agent/data/AgentSettings.kt")
        assertTrue("AgentSettings must clear removal grace on pairing changes", settings.split("DuplicateAgentRemovalGrace.clear()").size >= 3)
    }

    /**
     * Ahmed 8301106994 (3-app phone): if BOTH a verified sibling and an unverified third OSRA
     * package are installed, UNVERIFIED must win regardless of KNOWN_PACKAGES order so an
     * impostor is never masked by a genuine sibling.
     *
     * Mutant that breaks this test: returning on the first INSTALLED candidate in KNOWN_PACKAGES
     * order instead of scanning every sibling candidate.
     */
    @Test
    fun `three-app phone prefers UNVERIFIED over OUR_APP regardless of package order`() {
        val resultFirstVerified = DuplicateAgentPolicy.detect(
            ownPackage = "com.osratech.child",
            lookup = { pkg ->
                if (pkg == "com.osratech.osrakids" || pkg == "com.osratech.child.full") {
                    LookupResult.INSTALLED
                } else {
                    LookupResult.NOT_FOUND
                }
            },
            verifySignature = { pkg ->
                if (pkg == "com.osratech.osrakids") SignatureCheck.TRUSTED_KEY else SignatureCheck.FOREIGN_KEY
            },
        )
        assertEquals(
            DetectionResult.Installed("com.osratech.child.full", SiblingTrust.UNVERIFIED),
            resultFirstVerified,
        )

        val resultFirstUnverified = DuplicateAgentPolicy.detect(
            ownPackage = "com.osratech.child",
            lookup = { pkg ->
                if (pkg == "com.osratech.osrakids" || pkg == "com.osratech.child.full") {
                    LookupResult.INSTALLED
                } else {
                    LookupResult.NOT_FOUND
                }
            },
            verifySignature = { pkg ->
                if (pkg == "com.osratech.osrakids") SignatureCheck.FOREIGN_KEY else SignatureCheck.TRUSTED_KEY
            },
        )
        assertEquals(
            DetectionResult.Installed("com.osratech.osrakids", SiblingTrust.UNVERIFIED),
            resultFirstUnverified,
        )
    }

    /**
     * Ahmed 8302127414 conditions 1–5 for [DuplicateAgentRemovalWindow].
     *
     * Mutants that break these checks:
     * - Consulting the exception when `lockActive` or `sosShowing` is true (condition 1).
     * - Exempting Settings / own package / any non-granted package, or invoking `verifySibling`
     *   on non-matching packages (conditions 2 & 5).
     * - Allowing grant for `UNVERIFIED` / `ownPackage` / blank pairing ID, or surviving `clear()`,
     *   `onPackageRemovedOrReplaced`, or pairing-device-ID change (condition 3).
     * - Using wall-clock or failing to enforce 120 s idle-from-last-foreground or 10 min hard cap
     *   (condition 4).
     * - Caching signature trust without re-calling `verifySibling` on active sibling use (condition 5).
     */
    @Test
    fun `removal window enforces Lock and SOS precedence, package scope, early ends, idle and hard cap, and live signature recheck`() {
        val w = DuplicateAgentRemovalWindow()
        val own = "com.osratech.child"
        val sibling = "com.osratech.child.full"
        val dev = "device-1"

        // Grant refuses unverified, self, unknown, or blank deviceId.
        assertFalse(w.grant(own, sibling, SiblingTrust.UNVERIFIED, dev, 1_000L))
        assertFalse(w.grant(own, own, SiblingTrust.OUR_APP, dev, 1_000L))
        assertFalse(w.grant(own, "com.example.vpn", SiblingTrust.OUR_APP, dev, 1_000L))
        assertFalse(w.grant(own, sibling, SiblingTrust.OUR_APP, "", 1_000L))

        // Valid grant for verified sibling.
        assertTrue(w.grant(own, sibling, SiblingTrust.OUR_APP, dev, 10_000L))

        // Condition 1: Lock and SOS win immediately without invoking verifySibling.
        var sigCalls = 0
        assertFalse(
            w.shouldExemptBlockOverlay(sibling, inForeground = true, lockActive = true, sosShowing = false, dev, 11_000L) {
                sigCalls++; true
            },
        )
        assertFalse(
            w.shouldExemptBlockOverlay(sibling, inForeground = true, lockActive = false, sosShowing = true, dev, 11_000L) {
                sigCalls++; true
            },
        )
        assertEquals("Lock/SOS must short-circuit before signature check", 0, sigCalls)

        // Condition 2 & 5: Settings, staying app, or other VPN never exempted and never cost a signature check.
        for (other in listOf("com.android.settings", "com.android.packageinstaller", own, "com.example.vpn")) {
            assertFalse(
                w.shouldExemptBlockOverlay(other, inForeground = true, lockActive = false, sosShowing = false, dev, 11_000L) {
                    sigCalls++; true
                },
            )
        }
        assertEquals("Non-sibling packages must cost zero signature checks", 0, sigCalls)

        // Condition 4 & 5: Active verified sibling refreshes 120 s idle window from last foreground,
        // re-checking signature on each matching call, up to 10 min (600_000 ms) hard cap.
        assertTrue(
            w.shouldExemptBlockOverlay(sibling, inForeground = true, lockActive = false, sosShowing = false, dev, 129_999L) {
                sigCalls++; true
            },
        )
        assertEquals(1, sigCalls)
        // 119_999 ms after last foreground (129_999 + 119_999 = 249_998) -> still active!
        assertTrue(
            w.shouldExemptBlockOverlay(sibling, inForeground = true, lockActive = false, sosShowing = false, dev, 249_998L) {
                sigCalls++; true
            },
        )
        assertEquals(2, sigCalls)
        // Touch periodically up to 1 ms before 10 min hard cap (10_000 + 600_000 = 610_000).
        assertTrue(w.shouldExemptBlockOverlay(sibling, true, false, false, dev, 360_000L) { true })
        assertTrue(w.shouldExemptBlockOverlay(sibling, true, false, false, dev, 470_000L) { true })
        assertTrue(w.shouldExemptBlockOverlay(sibling, true, false, false, dev, 580_000L) { true })
        assertTrue(w.shouldExemptBlockOverlay(sibling, true, false, false, dev, 609_999L) { true })
        // At 10 min hard cap (610_000), must expire and clear even though foreground was 1 ms ago!
        assertFalse(w.shouldExemptBlockOverlay(sibling, true, false, false, dev, 610_000L) { true })
        assertFalse(w.isGrantedFor(sibling))

        // Idle timeout: 120_000 ms without sibling in foreground expires and clears.
        assertTrue(w.grant(own, sibling, SiblingTrust.OUR_APP, dev, 1_000L))
        assertFalse(w.shouldExemptBlockOverlay(sibling, true, false, false, dev, 121_000L) { true })
        assertFalse(w.isGrantedFor(sibling))

        // Non-foreground check does NOT extend idle timer.
        assertTrue(w.grant(own, sibling, SiblingTrust.OUR_APP, dev, 1_000L))
        assertTrue(w.shouldExemptBlockOverlay(sibling, inForeground = false, false, false, dev, 100_000L) { true })
        assertFalse(w.shouldExemptBlockOverlay(sibling, inForeground = true, false, false, dev, 121_000L) { true })

        // Condition 5: Live signature re-check failure (e.g. sibling swapped for foreign APK) clears immediately.
        assertTrue(w.grant(own, sibling, SiblingTrust.OUR_APP, dev, 1_000L))
        assertFalse(w.shouldExemptBlockOverlay(sibling, true, false, false, dev, 2_000L) { false })
        assertFalse(w.isGrantedFor(sibling))

        // Condition 3: Early ends — pairing changed, screen off (clear), package removed/replaced.
        assertTrue(w.grant(own, sibling, SiblingTrust.OUR_APP, dev, 1_000L))
        assertFalse(w.shouldExemptBlockOverlay(sibling, true, false, false, "device-2", 2_000L) { true })
        assertFalse(w.isGrantedFor(sibling))

        assertTrue(w.grant(own, sibling, SiblingTrust.OUR_APP, dev, 1_000L))
        w.clear()
        assertFalse(w.isGrantedFor(sibling))

        assertTrue(w.grant(own, sibling, SiblingTrust.OUR_APP, dev, 1_000L))
        w.onPackageRemovedOrReplaced("com.example.unrelated")
        assertTrue("removing an unrelated app must not clear sibling grant", w.isGrantedFor(sibling))
        w.onPackageRemovedOrReplaced(sibling)
        assertFalse("removing the sibling app must clear the grant immediately", w.isGrantedFor(sibling))

        // Backwards clock step fails closed.
        assertTrue(w.grant(own, sibling, SiblingTrust.OUR_APP, dev, 50_000L))
        assertFalse(w.shouldExemptBlockOverlay(sibling, true, false, false, dev, 49_999L) { true })
    }

    /**
     * Regression guard for emulator run 53282362135: `VisibleBlockStep.decide` skips a candidate
     * when `isExempt(pkg)` is true (while `isEssential` only masks Home for PiP).
     *
     * Mutant that breaks this test: wiring `shouldExemptBlockOverlay` into `isEssential` instead of
     * `isExempt`, or dropping `if (isExempt(pkg)) continue` in `VisibleBlockStep.decide`.
     */
    @Test
    fun `VisibleBlockStep exempts verified sibling via isExempt and AccessibilityMonitorService wires it into isExempt`() {
        val own = com.familyshield.agent.BuildConfig.APPLICATION_ID
        val sibling = if (own == "com.osratech.child.full") "com.osratech.child" else "com.osratech.child.full"
        val dev = "device-1"
        val w = DuplicateAgentRemovalWindow()
        assertTrue(w.grant(own, sibling, SiblingTrust.OUR_APP, dev, 1_000L))

        val snapshot = com.familyshield.agent.enforcement.WindowSnapshot(
            activePackage = sibling,
            windows = listOf(
                com.familyshield.agent.enforcement.VisibleWindow(
                    packageName = sibling,
                    inPictureInPicture = false,
                    bounds = com.familyshield.agent.enforcement.WindowBounds(0, 0, 1080, 2400),
                ),
            ),
        )
        val policy = com.familyshield.agent.enforcement.BlockRaisePolicy()
        val vpnBlocked = com.familyshield.agent.data.Verdict(com.familyshield.agent.data.RuleRepository.Decision.BLOCK)

        // Wired into isExempt: verified sibling is skipped (returns null, no BlockActivity).
        val allowed = com.familyshield.agent.enforcement.VisibleBlockStep.decide(
            snapshot = snapshot,
            active = sibling,
            evaluate = { vpnBlocked },
            isEssential = { false },
            policy = policy,
            nowMs = 2_000L,
            isExempt = { pkg ->
                w.shouldExemptBlockOverlay(pkg, pkg == sibling, lockActive = false, sosShowing = false, dev, 2_000L) { true }
            },
        )
        assertNull("Active removal grace must prevent VisibleBlockStep from blocking the verified sibling", allowed)

        // Lock active: even with grace, isExempt returns false and evaluate returns BLOCK.
        val blockedUnderLock = com.familyshield.agent.enforcement.VisibleBlockStep.decide(
            snapshot = snapshot,
            active = sibling,
            evaluate = { vpnBlocked },
            isEssential = { false },
            policy = policy,
            nowMs = 3_000L,
            isExempt = { pkg ->
                w.shouldExemptBlockOverlay(pkg, pkg == sibling, lockActive = true, sosShowing = false, dev, 3_000L) { true }
            },
        )
        assertEquals(sibling, blockedUnderLock?.pkg)

        // Wiring check on AccessibilityMonitorService: keep `evaluate = rules::verdict,` intact and
        // pass DuplicateAgentRemovalGrace into `isExempt =`.
        val svc = sourceFile("apps/child-android/app/src/main/java/com/familyshield/agent/services/AccessibilityMonitorService.kt")
        val blockFn = svc.substringAfter("private fun enforceVisibleBlocks(").substringBefore("private fun dismissPictureInPicture(")
        val exemptIdx = blockFn.indexOf("isExempt =")
        val graceIdx = blockFn.indexOf("DuplicateAgentRemovalGrace.shouldExemptBlockOverlay(")
        assertTrue("enforceVisibleBlocks must wire DuplicateAgentRemovalGrace inside isExempt = (not isEssential =)", exemptIdx in 0 until graceIdx)
    }

    private fun sourceFile(relative: String): String {
        var dir: File? = File(System.getProperty("user.dir") ?: ".").absoluteFile
        while (dir != null) {
            val candidate = File(dir, relative)
            if (candidate.isFile) return candidate.readText()
            dir = dir.parentFile
        }
        throw AssertionError("could not find $relative from ${System.getProperty("user.dir")}")
    }
}
