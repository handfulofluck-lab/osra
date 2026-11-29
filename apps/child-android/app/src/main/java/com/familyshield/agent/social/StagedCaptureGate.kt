package com.familyshield.agent.social

import java.net.URI

internal object StagedCaptureGate {
    fun buildEligible(buildDebug: Boolean, builtInBaseUrl: String?): Boolean =
        buildDebug || isStagingApi(builtInBaseUrl)

    fun allows(
        buildDebug: Boolean,
        builtInBaseUrl: String?,
        activeBaseUrl: String?,
        paired: Boolean,
        consentPaused: Boolean,
    ): Boolean {
        if (!paired || consentPaused) return false
        if (!buildEligible(buildDebug, builtInBaseUrl)) return false
        return isStagingApi(activeBaseUrl)
    }

    private fun isStagingApi(raw: String?): Boolean {
        val value = raw?.trim()?.takeIf { it.isNotEmpty() } ?: return false
        val uri = try {
            URI(value)
        } catch (_: Exception) {
            return false
        }
        return uri.scheme.equals("https", ignoreCase = true) &&
            uri.host.equals(STAGING_HOST, ignoreCase = true) &&
            uri.userInfo == null &&
            uri.port == -1 &&
            (uri.path.isNullOrEmpty() || uri.path == "/") &&
            uri.query == null &&
            uri.fragment == null
    }

    private const val STAGING_HOST = "api.staging.osratech.com"
}
