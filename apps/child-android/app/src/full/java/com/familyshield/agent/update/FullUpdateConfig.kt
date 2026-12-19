package com.familyshield.agent.update

import com.familyshield.agent.BuildConfig

internal data class FullUpdateConfig(
    val endpoints: FullUpdateEndpoints,
    val keys: Map<String, ByteArray>,
    val channel: String,
) {
    companion object {
        fun channelForBuild(
            useStagingTestChannel: Boolean = false,
            buildChannel: String = BuildConfig.FULL_UPDATE_CHANNEL,
            stagingTestApk: String = BuildConfig.FULL_UPDATE_STAGING_TEST_APK,
        ): String? = when (buildChannel) {
            "production" -> "production"
            "staging" -> if (useStagingTestChannel && stagingTestApk.isNotBlank()) "test" else "stable"
            else -> null
        }

        fun forBuild(useStagingTestChannel: Boolean = false): FullUpdateConfig? {
            val channel = channelForBuild(useStagingTestChannel) ?: return null
            return when (BuildConfig.FULL_UPDATE_CHANNEL) {
                "production" -> {
                    val first = key(BuildConfig.FULL_UPDATE_M1)
                    val second = key(BuildConfig.FULL_UPDATE_M2)
                    if (first == null || second == null) null
                    else FullUpdateConfig(FullUpdateEndpoints.production, mapOf("m1" to first, "m2" to second), channel)
                }
                "staging" -> {
                    val staging = key(BuildConfig.FULL_UPDATE_STAGING_KEY)
                    val keyId = BuildConfig.FULL_UPDATE_STAGING_KEY_ID
                    val releaseBase = BuildConfig.FULL_UPDATE_STAGING_RELEASE
                    val assetHost = BuildConfig.FULL_UPDATE_STAGING_ASSET_HOST
                    if (staging == null || keyId.isBlank() || releaseBase.isBlank() || assetHost.isBlank()) null
                    else {
                        val testApk = BuildConfig.FULL_UPDATE_STAGING_TEST_APK
                        val endpoints = if (useStagingTestChannel && testApk.isNotBlank()) {
                            FullUpdateEndpoints.stagingAsset(testApk, assetHost)
                        } else {
                            FullUpdateEndpoints.staging(releaseBase, assetHost)
                        }
                        FullUpdateConfig(endpoints, mapOf(keyId to staging), channel)
                    }
                }
                else -> null
            }
        }

        private fun key(hex: String): ByteArray? {
            if (!hex.matches(Regex("[0-9a-fA-F]{64}"))) return null
            return hex.chunked(2).map { it.toInt(16).toByte() }.toByteArray()
        }
    }
}
