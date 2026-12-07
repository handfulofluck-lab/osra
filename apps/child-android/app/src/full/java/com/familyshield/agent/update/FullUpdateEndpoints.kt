package com.familyshield.agent.update

import java.net.URI

internal class FullUpdateEndpoints private constructor(
    val manifestUrl: String,
    private val acceptsSourceApk: (URI) -> Boolean,
    private val acceptsAssetRedirect: (URI) -> Boolean,
) {
    val signatureUrl: String get() = "$manifestUrl.sig"

    fun acceptsApk(value: String): Boolean = checkedUrl(value)?.let(acceptsSourceApk) == true

    fun acceptsRedirect(value: String): Boolean = checkedUrl(value)?.let(acceptsAssetRedirect) == true

    companion object {
        private val unsafeEncoding = Regex("%(?:2e|2f|5c|25)", RegexOption.IGNORE_CASE)

        val production = FullUpdateEndpoints(
            manifestUrl = "https://osratech.com/android/latest.json",
            acceptsSourceApk = {
                it.rawAuthority.equals("osratech.com", ignoreCase = true) &&
                    it.rawPath.startsWith("/android/") && it.rawPath.endsWith(".apk") && it.rawQuery == null
            },
            acceptsAssetRedirect = { false },
        )

        fun staging(releaseBase: String, assetHost: String): FullUpdateEndpoints {
            return stagingAsset("$releaseBase/osra-child-full-staging.apk", assetHost)
        }

        fun stagingAsset(apkUrl: String, assetHost: String): FullUpdateEndpoints {
            return FullUpdateEndpoints(
                manifestUrl = "${apkUrl.substringBeforeLast('/')}/latest.json",
                acceptsSourceApk = { it.toASCIIString() == apkUrl },
                acceptsAssetRedirect = {
                    it.rawAuthority.equals(assetHost, ignoreCase = true) &&
                        it.rawPath.startsWith("/github-production-release-asset/")
                },
            )
        }

        private fun checkedUrl(value: String): URI? {
            val uri = runCatching { URI(value) }.getOrNull() ?: return null
            val path = uri.rawPath ?: return null
            if (uri.scheme != "https" || uri.host == null || uri.rawUserInfo != null ||
                uri.port != -1 || uri.rawFragment != null || uri.normalize().rawPath != path ||
                !path.startsWith("/") || unsafeEncoding.containsMatchIn(path)
            ) return null
            return uri
        }
    }
}
