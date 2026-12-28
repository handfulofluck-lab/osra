package com.familyshield.agent.update

import android.content.Context
import android.content.pm.PackageInfo
import android.content.pm.PackageInstaller
import android.content.pm.PackageManager
import android.content.pm.Signature
import java.io.File
import java.io.IOException
import java.nio.file.Files
import java.security.MessageDigest
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import org.mockito.ArgumentMatchers.anyString
import org.mockito.ArgumentMatchers.eq
import org.mockito.Mockito

@Suppress("DEPRECATION")
class UpdateStorageFailureTest {

    @Test
    fun `an APK that cannot be retained reports storage before installer commit`() {
        val root = Files.createTempDirectory("osra-update-storage-test").toFile()
        try {
            val blockedFilesDir = File(root, "files-is-a-file").apply { writeText("blocks mkdirs") }
            val fixture = fixture(root, blockedFilesDir, null)

            val outcome = runCatching { fixture.updater.stage(fixture.payload.inputStream(), fixture.manifest) }

            val error = outcome.exceptionOrNull()
            assertTrue("expected storage failure, outcome=$outcome", error is UpdateStageIOException)
            assertEquals("storage", (error as UpdateStageIOException).failureCode)
            Mockito.verify(fixture.packages, Mockito.never()).packageInstaller
        } finally {
            root.deleteRecursively()
        }
    }

    @Test
    fun `installer session creation failure reports install session`() {
        val root = Files.createTempDirectory("osra-update-install-session-test").toFile()
        try {
            val installer = Mockito.mock(PackageInstaller::class.java)
            val params = PackageInstaller.SessionParams(PackageInstaller.SessionParams.MODE_FULL_INSTALL)
            Mockito.`when`(
                installer.createSession(Mockito.any(PackageInstaller.SessionParams::class.java) ?: params),
            ).thenThrow(IOException("synthetic createSession failure"))
            val files = File(root, "files").apply { mkdirs() }
            val fixture = fixture(root, files, installer)

            val outcome = runCatching { fixture.updater.stage(fixture.payload.inputStream(), fixture.manifest) }

            val error = outcome.exceptionOrNull()
            assertTrue("expected install-session failure, outcome=$outcome", error is UpdateStageIOException)
            assertEquals("install_session", (error as UpdateStageIOException).failureCode)
        } finally {
            root.deleteRecursively()
        }
    }

    private fun fixture(root: File, filesDir: File, installer: PackageInstaller?): Fixture {
        val cache = File(root, "cache").apply { mkdirs() }
        val packages = Mockito.mock(PackageManager::class.java)
        val context = Mockito.mock(Context::class.java)
        Mockito.`when`(context.cacheDir).thenReturn(cache)
        Mockito.`when`(context.filesDir).thenReturn(filesDir)
        Mockito.`when`(context.packageName).thenReturn("com.osratech.child")
        Mockito.`when`(context.packageManager).thenReturn(packages)
        Mockito.`when`(context.getSharedPreferences("full_update_state", Context.MODE_PRIVATE)).thenReturn(FakePreferences())
        if (installer != null) Mockito.`when`(packages.packageInstaller).thenReturn(installer)

        val signer = Signature("synthetic-signer".toByteArray())
        val archive = PackageInfo().apply {
            packageName = "com.osratech.child"
            @Suppress("DEPRECATION")
            versionCode = 3
            longVersionCode = 3
            signatures = arrayOf(signer)
        }
        val installed = PackageInfo().apply { signatures = arrayOf(signer) }
        for (flags in listOf(PackageManager.GET_SIGNATURES, PackageManager.GET_SIGNING_CERTIFICATES)) {
            Mockito.`when`(packages.getPackageArchiveInfo(anyString(), eq(flags))).thenReturn(archive)
            Mockito.`when`(packages.getPackageInfo(eq("com.osratech.child"), eq(flags))).thenReturn(installed)
        }

        val payload = "verified-apk".toByteArray()
        val manifest = FullUpdateManifest(
            schema = 1,
            keyId = "test",
            packageName = "com.osratech.child",
            versionCode = 3,
            url = "https://updates.example.test/child.apk",
            sha256 = MessageDigest.getInstance("SHA-256").digest(payload).joinToString("") { "%02x".format(it) },
            size = payload.size.toLong(),
            minSdk = 26,
            releasedAt = "2026-12-12T00:00:00Z",
            expiresAt = "2026-12-13T00:00:00Z",
        )
        val policy = Mockito.mock(FullUpdatePolicy::class.java)
        Mockito.`when`(
            policy.verifyArchive(
                Mockito.any(FullUpdateManifest::class.java) ?: manifest,
                Mockito.any(UpdateArchiveEvidence::class.java) ?: UpdateArchiveEvidence("", 0, false, 0, ""),
            ),
        ).thenReturn(null)
        return Fixture(FullUpdater(context, policy), packages, manifest, payload)
    }

    private data class Fixture(
        val updater: FullUpdater,
        val packages: PackageManager,
        val manifest: FullUpdateManifest,
        val payload: ByteArray,
    )
}
