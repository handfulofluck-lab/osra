package com.familyshield.agent.update

import java.security.KeyPairGenerator
import java.security.Signature
import java.time.Instant
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Test

class FullUpdatePolicyTest {
    private val key = KeyPairGenerator.getInstance("Ed25519").generateKeyPair()
    private val otherKey = KeyPairGenerator.getInstance("Ed25519").generateKeyPair()
    private val policy = FullUpdatePolicy(
        publicKeys = mapOf("m1" to key.public.encoded.takeLast(32).toByteArray()),
        packageName = "com.osratech.child.full",
        installedVersion = 7,
        sdkVersion = 33,
        now = { Instant.parse("2026-12-03T00:00:00Z") },
    )

    @Test fun verifiesSignedManifestBeforeReadingItsFields() {
        val payload = manifest()
        assertNotNull(policy.verifyManifest(payload, sign(payload)).manifest)
        assertEquals(UpdateRefusal.BAD_SIGNATURE, policy.verifyManifest(payload, ByteArray(0)).refusal)
        assertEquals(UpdateRefusal.BAD_SIGNATURE, policy.verifyManifest(manifest(version = 10), sign(payload)).refusal)
        assertEquals(UpdateRefusal.BAD_SIGNATURE, policy.verifyManifest(payload, sign(payload, other = true)).refusal)
        val wrongId = manifest(keyId = "m2")
        assertEquals(UpdateRefusal.BAD_SIGNATURE, policy.verifyManifest(wrongId, sign(wrongId)).refusal)
    }

    @Test fun rejectsEqualOlderAndPreviouslySupersededVersions() {
        for (version in listOf(6L, 7L)) {
            val payload = manifest(version)
            assertEquals(UpdateRefusal.NOT_NEWER, policy.verifyManifest(payload, sign(payload)).refusal)
        }
        val payload = manifest(version = 9)
        val accepted = UpdateCheckpoint(10, Instant.parse("2026-12-02T10:00:00Z"))
        assertEquals(UpdateRefusal.STALE_MANIFEST, policy.verifyManifest(payload, sign(payload), accepted).refusal)
    }

    @Test fun refusesExpiredManifestsAndSignedUrlsOutsideTheBoundary() {
        val expired = manifest(expiry = "2026-12-02T12:00:00Z")
        assertEquals(UpdateRefusal.STALE_MANIFEST, policy.verifyManifest(expired, sign(expired)).refusal)
        for (url in listOf(
            "http://osratech.com/android/osra.apk",
            "https://osratech.com.evil.invalid/android/osra.apk",
            "https://osratech.com@evil.invalid/android/osra.apk",
            "https://osratech.com:443/android/osra.apk",
            "https://osratech.com/android/%2e%2e/osra.apk",
        )) {
            val payload = manifest(url = url)
            assertEquals(url, UpdateRefusal.BAD_URL, policy.verifyManifest(payload, sign(payload)).refusal)
        }
    }

    @Test fun checksManifestAndArchivePackageAndAllInstallProofs() {
        val badPackage = manifest(packageName = "com.osratech.child")
        assertEquals(UpdateRefusal.WRONG_PACKAGE, policy.verifyManifest(badPackage, sign(badPackage)).refusal)
        val payload = manifest()
        val accepted = requireNotNull(policy.verifyManifest(payload, sign(payload)).manifest)
        val evidence = UpdateArchiveEvidence(
            packageName = "com.osratech.child.full",
            versionCode = 8,
            signerTrusted = true,
            size = 100,
            sha256 = "a".repeat(64),
        )
        assertEquals(null, policy.verifyArchive(accepted, evidence))
        assertEquals(UpdateRefusal.WRONG_PACKAGE, policy.verifyArchive(accepted, evidence.copy(packageName = "com.osratech.child")))
        assertEquals(UpdateRefusal.WRONG_SIGNER, policy.verifyArchive(accepted, evidence.copy(signerTrusted = false)))
        assertEquals(UpdateRefusal.NOT_NEWER, policy.verifyArchive(accepted, evidence.copy(versionCode = 7)))
        assertEquals(UpdateRefusal.VERSION_MISMATCH, policy.verifyArchive(accepted, evidence.copy(versionCode = 9)))
        assertEquals(UpdateRefusal.BAD_HASH, policy.verifyArchive(accepted, evidence.copy(sha256 = "b".repeat(64))))
        assertEquals(UpdateRefusal.BAD_HASH, policy.verifyArchive(accepted, evidence.copy(size = 99)))
    }

    @Test fun isolatesStagingKeysAndRedirectsFromProduction() {
        val release = "https://github.com/handfulofluck-lab/osra/releases/download/staging-child-latest"
        val endpoints = FullUpdateEndpoints.staging(release, "release-assets.githubusercontent.com")
        val apk = "$release/osra-child-full-staging.apk"
        val staging = FullUpdatePolicy(
            publicKeys = mapOf("s1" to otherKey.public.encoded.takeLast(32).toByteArray()),
            packageName = "com.osratech.child.full",
            installedVersion = 7,
            sdkVersion = 33,
            now = { Instant.parse("2026-12-03T00:00:00Z") },
            acceptsApkUrl = endpoints::acceptsApk,
        )
        val stagingManifest = manifest(url = apk, keyId = "s1")
        val stagingSignature = sign(stagingManifest, other = true)
        assertNotNull(staging.verifyManifest(stagingManifest, stagingSignature).manifest)
        assertEquals(UpdateRefusal.BAD_SIGNATURE, policy.verifyManifest(stagingManifest, stagingSignature).refusal)
        val prod = manifest()
        assertEquals(UpdateRefusal.BAD_SIGNATURE, staging.verifyManifest(prod, sign(prod)).refusal)

        val redirect = "https://release-assets.githubusercontent.com/github-production-release-asset/id/asset"
        assertEquals(true, endpoints.acceptsRedirect(redirect))
        assertEquals(false, endpoints.acceptsRedirect(redirect.replace(".com/", ".com.invalid/")))
        assertEquals(false, endpoints.acceptsRedirect(redirect.replace("/id/", "/../")))
        assertEquals(false, endpoints.acceptsApk("$release/other.apk"))
        assertEquals(false, FullUpdateEndpoints.production.acceptsRedirect(redirect))
        assertEquals(false, FullUpdateEndpoints.production.acceptsApk(apk))
    }

    @Test fun stagingChannelsRefuseEachOthersSignedAssetsAndShareRollbackPolicy() {
        // Mutants: trust either APK for a staging manifest, or reset the checkpoint when changing channels.
        val host = "https://github.com/handfulofluck-lab/osra/releases/download"
        val stableUrl = "$host/staging-child-latest/osra-child-full-staging.apk"
        val testUrl = "$host/staging-child-test/osra-child-full-staging-test.apk"
        fun verifier(url: String) = FullUpdatePolicy(
            publicKeys = mapOf("s1" to key.public.encoded.takeLast(32).toByteArray()),
            packageName = "com.osratech.child.full",
            installedVersion = 7,
            sdkVersion = 33,
            now = { Instant.parse("2026-12-03T00:00:00Z") },
            acceptsApkUrl = FullUpdateEndpoints.stagingAsset(url, "release-assets.githubusercontent.com")::acceptsApk,
        )
        val stable = manifest(version = 8, url = stableUrl, keyId = "s1")
        val test = manifest(version = 9, url = testUrl, keyId = "s1")
        assertEquals(UpdateRefusal.BAD_URL, verifier(stableUrl).verifyManifest(test, sign(test)).refusal)
        assertEquals(UpdateRefusal.BAD_URL, verifier(testUrl).verifyManifest(stable, sign(stable)).refusal)
        val accepted = requireNotNull(verifier(testUrl).verifyManifest(test, sign(test)).manifest)
        val checkpoint = UpdateCheckpoint(accepted.versionCode, Instant.parse(accepted.releasedAt))
        assertEquals(UpdateRefusal.STALE_MANIFEST, verifier(stableUrl).verifyManifest(stable, sign(stable), checkpoint).refusal)
    }

    private fun sign(bytes: ByteArray, other: Boolean = false): ByteArray =
        Signature.getInstance("Ed25519").run {
            initSign(if (other) otherKey.private else key.private)
            update(bytes)
            sign()
        }

    private fun manifest(
        version: Long = 8,
        url: String = "https://osratech.com/android/osra.apk",
        packageName: String = "com.osratech.child.full",
        keyId: String = "m1",
        expiry: String = "2026-12-31T12:00:00Z",
    ): ByteArray = """
        {"schema":1,"packageName":"$packageName","keyId":"$keyId","versionCode":$version,
         "url":"$url","sha256":"${"a".repeat(64)}","size":100,"minSdk":26,
         "releasedAt":"2026-12-02T09:00:00Z","expiresAt":"$expiry"}
    """.trimIndent().encodeToByteArray()
}
