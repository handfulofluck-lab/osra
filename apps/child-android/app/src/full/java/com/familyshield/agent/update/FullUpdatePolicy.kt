package com.familyshield.agent.update

import com.google.crypto.tink.subtle.Ed25519Verify
import com.squareup.moshi.Moshi
import com.squareup.moshi.kotlin.reflect.KotlinJsonAdapterFactory
import java.security.GeneralSecurityException
import java.time.Duration
import java.time.Instant

internal data class FullUpdateManifest(
    val schema: Int,
    val keyId: String,
    val packageName: String,
    val versionCode: Long,
    val url: String,
    val sha256: String,
    val size: Long,
    val minSdk: Int,
    val releasedAt: String,
    val expiresAt: String,
)

internal data class UpdateCheckpoint(val versionCode: Long, val releasedAt: Instant)

internal data class UpdateArchiveEvidence(
    val packageName: String,
    val versionCode: Long,
    val signerTrusted: Boolean,
    val size: Long,
    val sha256: String,
)

internal enum class UpdateRefusal {
    BAD_SIGNATURE, BAD_MANIFEST, STALE_MANIFEST, WRONG_PACKAGE, WRONG_SIGNER, NOT_NEWER,
    VERSION_MISMATCH, BAD_URL, BAD_HASH, UNSUPPORTED_SDK,
}

internal data class UpdateManifestResult(
    val manifest: FullUpdateManifest? = null,
    val refusal: UpdateRefusal? = null,
)

internal class FullUpdatePolicy(
    publicKeys: Map<String, ByteArray>,
    private val packageName: String,
    private val installedVersion: Long,
    private val sdkVersion: Int,
    private val now: () -> Instant = Instant::now,
    private val acceptsApkUrl: (String) -> Boolean = FullUpdateEndpoints.production::acceptsApk,
) {
    private val trustedKeys = publicKeys
        .filterValues { key -> key.size == 32 }
        .mapValues { (_, key) -> Ed25519Verify(key) }

    fun verifyManifest(
        bytes: ByteArray,
        signature: ByteArray,
        previous: UpdateCheckpoint? = null,
    ): UpdateManifestResult {
        if (bytes.isEmpty() || bytes.size > MAX_MANIFEST_BYTES) {
            return refused(UpdateRefusal.BAD_MANIFEST)
        }
        if (signature.size != 64) return refused(UpdateRefusal.BAD_SIGNATURE)

        // Trust the signed bytes before parsing their key ID or any update fields.
        val authenticatedIds = trustedKeys.filterValues { key ->
            try {
                key.verify(signature, bytes)
                true
            } catch (_: GeneralSecurityException) {
                false
            }
        }.keys
        if (authenticatedIds.isEmpty()) return refused(UpdateRefusal.BAD_SIGNATURE)

        val manifest = try {
            manifestAdapter.fromJson(bytes.decodeToString(throwOnInvalidSequence = true))
        } catch (_: Exception) {
            null
        } ?: return refused(UpdateRefusal.BAD_MANIFEST)
        if (manifest.keyId !in authenticatedIds) return refused(UpdateRefusal.BAD_SIGNATURE)
        if (manifest.schema != 1 || manifest.size !in 1..MAX_APK_BYTES ||
            !sha256Pattern.matches(manifest.sha256) || manifest.versionCode <= 0
        ) return refused(UpdateRefusal.BAD_MANIFEST)
        if (manifest.packageName != packageName) return refused(UpdateRefusal.WRONG_PACKAGE)
        if (manifest.versionCode <= installedVersion) return refused(UpdateRefusal.NOT_NEWER)
        if (manifest.minSdk !in 1..sdkVersion) return refused(UpdateRefusal.UNSUPPORTED_SDK)
        if (!acceptsApkUrl(manifest.url)) return refused(UpdateRefusal.BAD_URL)

        val released = timestamp(manifest.releasedAt) ?: return refused(UpdateRefusal.BAD_MANIFEST)
        val expires = timestamp(manifest.expiresAt) ?: return refused(UpdateRefusal.BAD_MANIFEST)
        if (expires <= released || Duration.between(released, expires) > Duration.ofDays(30)) {
            return refused(UpdateRefusal.BAD_MANIFEST)
        }
        val currentTime = now()
        if (expires <= currentTime || released > currentTime ||
            previous != null && (manifest.versionCode < previous.versionCode || released < previous.releasedAt)
        ) return refused(UpdateRefusal.STALE_MANIFEST)

        return UpdateManifestResult(manifest = manifest)
    }

    fun verifyArchive(manifest: FullUpdateManifest, evidence: UpdateArchiveEvidence): UpdateRefusal? = when {
        evidence.packageName != packageName -> UpdateRefusal.WRONG_PACKAGE
        evidence.versionCode <= installedVersion -> UpdateRefusal.NOT_NEWER
        evidence.versionCode != manifest.versionCode -> UpdateRefusal.VERSION_MISMATCH
        !evidence.signerTrusted -> UpdateRefusal.WRONG_SIGNER
        evidence.size != manifest.size || !evidence.sha256.equals(manifest.sha256, ignoreCase = true) ->
            UpdateRefusal.BAD_HASH
        else -> null
    }

    private fun refused(reason: UpdateRefusal) = UpdateManifestResult(refusal = reason)

    companion object {
        const val MAX_MANIFEST_BYTES = 64 * 1024
        const val MAX_APK_BYTES = 256 * 1024 * 1024L
        private val sha256Pattern = Regex("[a-fA-F0-9]{64}")
        private val manifestAdapter = Moshi.Builder()
            .addLast(KotlinJsonAdapterFactory())
            .build()
            .adapter(FullUpdateManifest::class.java)

        private fun timestamp(value: String): Instant? = runCatching { Instant.parse(value) }.getOrNull()

    }
}
