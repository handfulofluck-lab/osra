package com.familyshield.agent.social

import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * Mutants killed: accepting a production active URL, trusting a staging build paired to production,
 * trusting a production build paired to staging, or ignoring pairing/consent each turns a row red.
 */
class StagedCaptureGateTest {
    @Test
    fun `debug and staging artefacts admit only an active staging pairing`() {
        assertTrue(allows(buildDebug = true, builtIn = "", active = STAGING))
        assertTrue(allows(buildDebug = false, builtIn = STAGING, active = STAGING_WITH_SLASH))
    }

    @Test
    fun `staging artefact paired to production fails closed`() {
        assertFalse(allows(buildDebug = false, builtIn = STAGING, active = PRODUCTION))
    }

    @Test
    fun `production artefact paired to staging by QR fails closed`() {
        assertFalse(allows(buildDebug = false, builtIn = PRODUCTION, active = STAGING))
    }

    @Test
    fun `production active URL is refused even in a debug build`() {
        assertFalse(allows(buildDebug = true, builtIn = "", active = PRODUCTION))
    }

    @Test
    fun `missing pairing or withdrawn consent refuses capture`() {
        assertFalse(allows(buildDebug = true, builtIn = "", active = STAGING, paired = false))
        assertFalse(allows(buildDebug = true, builtIn = "", active = STAGING, consentPaused = true))
    }

    @Test
    fun `lookalike and malformed staging URLs fail closed`() {
        listOf(
            "http://api.staging.osratech.com",
            "https://api.staging.osratech.com.example.test",
            "https://user@api.staging.osratech.com",
            "https://api.staging.osratech.com/v1",
            "not a URL",
            "",
        ).forEach { active ->
            assertFalse(active, allows(buildDebug = true, builtIn = "", active = active))
        }
    }

    @Test
    fun `build eligibility is decided independently of active pairing reads`() {
        assertTrue(StagedCaptureGate.buildEligible(buildDebug = true, builtInBaseUrl = PRODUCTION))
        assertTrue(StagedCaptureGate.buildEligible(buildDebug = false, builtInBaseUrl = STAGING))
        assertFalse(StagedCaptureGate.buildEligible(buildDebug = false, builtInBaseUrl = PRODUCTION))
        assertFalse(StagedCaptureGate.buildEligible(buildDebug = false, builtInBaseUrl = ""))
    }

    private fun allows(
        buildDebug: Boolean,
        builtIn: String,
        active: String,
        paired: Boolean = true,
        consentPaused: Boolean = false,
    ): Boolean = StagedCaptureGate.allows(
        buildDebug = buildDebug,
        builtInBaseUrl = builtIn,
        activeBaseUrl = active,
        paired = paired,
        consentPaused = consentPaused,
    )

    private companion object {
        const val STAGING = "https://api.staging.osratech.com"
        const val STAGING_WITH_SLASH = "https://api.staging.osratech.com/"
        const val PRODUCTION = "https://api.osratech.com"
    }
}
