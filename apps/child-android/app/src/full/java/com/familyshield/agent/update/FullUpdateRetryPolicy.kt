package com.familyshield.agent.update

import java.io.File
import java.security.MessageDigest

internal object FullUpdateRetryPolicy {
    private const val INSTALL_RETRY_INTERVAL_MS = 15 * 60 * 1000L
    private const val NOTICE_INTERVAL_MS = 6 * 60 * 60 * 1000L
    private const val UNCOMMITTED_SESSION_TTL_MS = 5 * 60 * 1000L

    fun mayNotify(version: Long, now: Long, lastVersion: Long, lastAt: Long): Boolean =
        lastVersion != version || now < lastAt || now - lastAt >= NOTICE_INTERVAL_MS

    fun isAbandonedSession(committed: Boolean, active: Boolean, createdAt: Long, now: Long): Boolean =
        !committed && !active && createdAt > 0L && now - createdAt >= UNCOMMITTED_SESSION_TTL_MS

    fun isCurrentResult(success: Boolean, sessionId: Int, latestSessionId: Int): Boolean =
        success || sessionId < 0 || latestSessionId < 0 || sessionId == latestSessionId

    fun mayInstall(version: Long, now: Long, lastVersion: Long, lastAt: Long, outstandingSession: Boolean): Boolean =
        !outstandingSession &&
            (lastVersion != version || now < lastAt || now - lastAt >= INSTALL_RETRY_INTERVAL_MS)

    fun matchesRetained(retained: RetainedUpdateMetadata?, version: Long, sha256: String, size: Long): Boolean =
        retained != null && retained.versionCode == version && retained.size == size &&
            retained.sha256.equals(sha256, ignoreCase = true)

    fun matchesRetainedBytes(file: File, expected: RetainedUpdateMetadata): Boolean {
        val digest = MessageDigest.getInstance("SHA-256")
        var size = 0L
        return runCatching {
            file.inputStream().use { input ->
                val buffer = ByteArray(DEFAULT_BUFFER_SIZE)
                while (true) {
                    val count = input.read(buffer)
                    if (count < 0) break
                    size += count
                    if (size > expected.size) return false
                    digest.update(buffer, 0, count)
                }
            }
            size == expected.size &&
                digest.digest().joinToString("") { "%02x".format(it) }.equals(expected.sha256, ignoreCase = true)
        }.getOrDefault(false)
    }

    fun canPostNotice(appEnabled: Boolean, channelBlocked: Boolean): Boolean = appEnabled && !channelBlocked
}
