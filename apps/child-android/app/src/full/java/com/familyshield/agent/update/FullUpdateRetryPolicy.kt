package com.familyshield.agent.update

internal object FullUpdateRetryPolicy {
    private const val INSTALL_RETRY_INTERVAL_MS = 15 * 60 * 1000L

    fun mayInstall(version: Long, now: Long, lastVersion: Long, lastAt: Long, outstandingSession: Boolean): Boolean =
        !outstandingSession &&
            (lastVersion != version || now < lastAt || now - lastAt >= INSTALL_RETRY_INTERVAL_MS)

    fun matchesRetained(retained: RetainedUpdateMetadata?, version: Long, sha256: String, size: Long): Boolean =
        retained != null && retained.versionCode == version && retained.size == size &&
            retained.sha256.equals(sha256, ignoreCase = true)

    fun canPostNotice(appEnabled: Boolean, channelBlocked: Boolean): Boolean = appEnabled && !channelBlocked
}
