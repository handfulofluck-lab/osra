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
