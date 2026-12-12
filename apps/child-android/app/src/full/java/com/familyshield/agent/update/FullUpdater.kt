package com.familyshield.agent.update

import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.pm.PackageInfo
import android.content.pm.PackageInstaller
import android.content.pm.PackageManager
import android.os.Build
import android.util.Log
import androidx.core.content.IntentCompat
import com.familyshield.agent.R
import java.io.File
import java.io.InputStream
import java.io.OutputStream
import java.security.MessageDigest

internal class FullUpdater(private val context: Context, private val policy: FullUpdatePolicy) {
    private val packages = context.packageManager

    fun stage(input: InputStream, manifest: FullUpdateManifest): UpdateRefusal? {
        val archive = File.createTempFile("full-update-", ".apk", context.cacheDir)
        try {
            val downloaded = archive.outputStream().use { copyAndDigest(input, it, manifest.size) }
            if (downloaded.size != manifest.size || !downloaded.hash.equals(manifest.sha256, ignoreCase = true)) {
                return UpdateRefusal.BAD_HASH
            }
            val signingFlags = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
                PackageManager.GET_SIGNING_CERTIFICATES
            } else {
                @Suppress("DEPRECATION")
                PackageManager.GET_SIGNATURES
            }
            @Suppress("DEPRECATION")
            val info = packages.getPackageArchiveInfo(archive.path, signingFlags)
                ?: return UpdateRefusal.WRONG_PACKAGE
            val proof = UpdateArchiveEvidence(
                packageName = info.packageName,
                versionCode = versionCode(info),
                signerTrusted = trustsSigner(info),
                size = downloaded.size,
                sha256 = downloaded.hash,
            )
            policy.verifyArchive(manifest, proof)?.let { return it }
            // #1704: retain the already-verified APK in private app storage BEFORE committing the
            // PackageInstaller session, so a pre-prompt OEM block (MIUI PKMSImpl) can open the
            // phone's own installer on notification tap without downloading the APK again.
            retainVerifiedArchive(context, archive, manifest)
            return writeSession(archive, manifest)
        } finally {
            archive.delete()
        }
    }

    private fun writeSession(archive: File, manifest: FullUpdateManifest): UpdateRefusal? {
        val installer = packages.packageInstaller
        val params = PackageInstaller.SessionParams(PackageInstaller.SessionParams.MODE_FULL_INSTALL)
        params.setAppPackageName(context.packageName)
        params.setSize(manifest.size)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            params.setRequireUserAction(PackageInstaller.SessionParams.USER_ACTION_NOT_REQUIRED)
        }
        val sessionId = installer.createSession(params)
        var committed = false
        try {
            installer.openSession(sessionId).use { session ->
                val staged = session.openWrite("base.apk", 0, manifest.size).use { output ->
                    archive.inputStream().use { copyAndDigest(it, output, manifest.size) }.also {
                        session.fsync(output)
                    }
                }
                // Bind the digest to the actual bytes written to the installer session.
                if (staged.size != manifest.size || !staged.hash.equals(manifest.sha256, ignoreCase = true)) {
                    return UpdateRefusal.BAD_HASH
                }
                val result = Intent(context, ResultReceiver::class.java)
                    .setAction(RESULT_ACTION)
                    .putExtra(EXTRA_TARGET_VERSION, manifest.versionCode)
                val flags = PendingIntent.FLAG_UPDATE_CURRENT or
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) PendingIntent.FLAG_MUTABLE else 0
                val callback = PendingIntent.getBroadcast(context, sessionId, result, flags)
                FullUpdateState(context).clearConfirmationPrompted()
                session.commit(callback.intentSender)
                committed = true
            }
        } finally {
            if (!committed) runCatching { installer.abandonSession(sessionId) }
        }
        return null
    }

    private fun trustsSigner(archive: PackageInfo): Boolean {
        if (archive.packageName != context.packageName) return false
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
            val archived = archive.signingInfo?.apkContentsSigners.orEmpty()
            @Suppress("DEPRECATION")
            val installed = packages.getPackageInfo(context.packageName, PackageManager.GET_SIGNING_CERTIFICATES)
                .signingInfo?.apkContentsSigners.orEmpty()
            if (archived.isEmpty() || archived.size != installed.size) return false
            return archived.all { signer ->
                packages.hasSigningCertificate(
                    context.packageName,
                    sha256(signer.toByteArray()),
                    PackageManager.CERT_INPUT_SHA256,
                )
            }
        }
        // API 26–27 only expose the current signature set; their package manager cannot do rotation.
        @Suppress("DEPRECATION")
        val archived = archive.signatures.orEmpty().toSet()
        @Suppress("DEPRECATION")
        val installed = packages.getPackageInfo(context.packageName, PackageManager.GET_SIGNATURES)
            .signatures.orEmpty().toSet()
        return archived.isNotEmpty() && archived == installed
    }

    @Suppress("DEPRECATION")
    private fun versionCode(info: PackageInfo): Long =
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) info.longVersionCode else info.versionCode.toLong()

    private data class BytesWritten(val size: Long, val hash: String)

    private fun copyAndDigest(input: InputStream, output: OutputStream, sizeLimit: Long): BytesWritten {
        val digest = MessageDigest.getInstance("SHA-256")
        val buffer = ByteArray(DEFAULT_BUFFER_SIZE)
        var size = 0L
        while (true) {
            val count = input.read(buffer)
            if (count < 0) break
            size += count
            if (size > sizeLimit) throw UpdateTransportRefusal(UpdateRefusal.BAD_HASH)
            digest.update(buffer, 0, count)
            output.write(buffer, 0, count)
        }
        return BytesWritten(size, digest.digest().joinToString("") { "%02x".format(it) })
    }

    class ResultReceiver : BroadcastReceiver() {
        override fun onReceive(context: Context, intent: Intent) {
            if (intent.action != RESULT_ACTION) return
            val state = FullUpdateState(context)
            val status = intent.getIntExtra(PackageInstaller.EXTRA_STATUS, PackageInstaller.STATUS_FAILURE)
            val sessionId = intent.getIntExtra(PackageInstaller.EXTRA_SESSION_ID, -1)
            val targetVersion = intent.getLongExtra(EXTRA_TARGET_VERSION, state.pendingVersion())
            val confirmationShown = state.wasConfirmationPrompted(sessionId, targetVersion)
            val classification = FullUpdateResultPolicy.classify(status, confirmationShown = confirmationShown)
            when (classification.outcome) {
                FullUpdateResultPolicy.Outcome.NEEDS_CONFIRMATION -> {
                    val confirmation = IntentCompat.getParcelableExtra(intent, Intent.EXTRA_INTENT, Intent::class.java)
                        ?: return
                    state.markConfirmationPrompted(sessionId, targetVersion)
                    // #1646: always route through the short Play Protect walkthrough right before
                    // the system installer opens (every update that needs a tap, not only the first).
                    val guide = PlayProtectUpdateGuideActivity.createIntent(context, confirmation, targetVersion)
                    FullUpdateNotice.show(context, guide, R.string.full_update_install)
                }
                FullUpdateResultPolicy.Outcome.INSTALLED -> {
                    FullUpdateNotice.cancel(context)
                    state.clearConfirmationPrompted()
                    state.clearPending(targetVersion)
                    deleteRetainedApk(context)
                }
                FullUpdateResultPolicy.Outcome.DECLINED -> {
                    state.clearConfirmationPrompted()
                    Log.w(TAG, "update_install_declined")
                    UpdateDeclinedNotifier.reportDeclined(
                        context = context,
                        targetVersion = targetVersion,
                        reason = classification.reason ?: FullUpdateResultPolicy.REASON_ABORTED,
                    )
                }
                FullUpdateResultPolicy.Outcome.SYSTEM_FAILURE -> {
                    state.clearConfirmationPrompted()
                    Log.w(TAG, "update_install_failed")
                    // #1704: MIUI/OEM blocked background installation before any prompt. Show a
                    // child install notification pointing at the retained verified APK (no
                    // re-download) and alert the parent at once (at most once per target build).
                    val install = FullUpdateInstallActivity.createIntent(context, targetVersion)
                    FullUpdateNotice.show(
                        context = context,
                        action = install,
                        text = R.string.full_update_blocked_body,
                        titleRes = R.string.full_update_blocked_title,
                    )
                    UpdateBlockedNotifier.reportBlocked(
                        context = context,
                        targetVersion = targetVersion,
                    )
                }
            }
        }
    }

    companion object {
        private const val TAG = "FullUpdater"
        private const val RESULT_ACTION = "com.osratech.child.full.UPDATE_SESSION_RESULT"
        private const val RETAINED_DIR_NAME = "pending-full-update"
        private const val RETAINED_APK_NAME = "pending.apk"
        private const val RETAINED_TMP_NAME = "pending.apk.tmp"
        internal const val EXTRA_TARGET_VERSION = "com.osratech.child.full.EXTRA_TARGET_VERSION"

        private fun sha256(bytes: ByteArray): ByteArray = MessageDigest.getInstance("SHA-256").digest(bytes)

        internal fun retainedApkFile(context: Context): File =
            File(File(context.filesDir, RETAINED_DIR_NAME), RETAINED_APK_NAME)

        private fun retainVerifiedArchive(context: Context, verifiedArchive: File, manifest: FullUpdateManifest) {
            runCatching {
                val dir = File(context.filesDir, RETAINED_DIR_NAME)
                if (!dir.exists()) dir.mkdirs()
                val tmp = File(dir, RETAINED_TMP_NAME)
                val dest = File(dir, RETAINED_APK_NAME)
                verifiedArchive.inputStream().use { input ->
                    tmp.outputStream().use { output -> input.copyTo(output) }
                }
                if (dest.exists()) dest.delete()
                if (!tmp.renameTo(dest)) {
                    tmp.copyTo(dest, overwrite = true)
                    tmp.delete()
                }
                FullUpdateState(context).saveRetainedUpdate(
                    versionCode = manifest.versionCode,
                    sha256 = manifest.sha256,
                    size = manifest.size,
                )
            }.onFailure { err ->
                Log.w(TAG, "failed to retain verified update APK for foreground fallback", err)
            }
        }

        internal fun deleteRetainedApk(context: Context) {
            runCatching {
                val dir = File(context.filesDir, RETAINED_DIR_NAME)
                File(dir, RETAINED_APK_NAME).delete()
                File(dir, RETAINED_TMP_NAME).delete()
            }
            FullUpdateState(context).clearRetainedUpdate()
        }

        internal fun cleanupInstalledRetainedApk(context: Context, installedVersion: Long) {
            val state = FullUpdateState(context)
            if (RetainedUpdatePolicy.shouldDeleteRetained(state.retainedUpdate(), installedVersion)) {
                FullUpdateNotice.cancel(context)
                state.clearPending(installedVersion)
                deleteRetainedApk(context)
            }
        }

        /**
         * #1704: re-verifies the retained APK on notification tap (exact size, SHA-256 against the
         * signed manifest metadata, package name, strictly newer versionCode, and matching signing
         * certificate) before handing it to Android's system installer via FileProvider. Deletes
         * any missing/stale/tampered copy and returns null if any check fails.
         */
        internal fun verifyRetainedApkForInstall(
            context: Context,
            expectedTargetVersion: Long,
            installedVersion: Long = com.familyshield.agent.BuildConfig.VERSION_CODE.toLong(),
        ): File? {
            val state = FullUpdateState(context)
            val meta = state.retainedUpdate()
            val file = retainedApkFile(context)
            if (!RetainedUpdatePolicy.canInstallRetained(
                    metadata = meta,
                    installedVersion = installedVersion,
                    expectedTargetVersion = expectedTargetVersion,
                    fileExists = file.isFile,
                    fileSize = if (file.isFile) file.length() else -1L,
                )
            ) {
                deleteRetainedApk(context)
                return null
            }
            val expected = meta ?: return null
            val digest = MessageDigest.getInstance("SHA-256")
            var total = 0L
            val okRead = runCatching {
                file.inputStream().use { input ->
                    val buffer = ByteArray(DEFAULT_BUFFER_SIZE)
                    while (true) {
                        val read = input.read(buffer)
                        if (read < 0) break
                        total += read
                        if (total > expected.size) return@runCatching false
                        digest.update(buffer, 0, read)
                    }
                    true
                }
            }.getOrDefault(false)
            val actualHash = digest.digest().joinToString("") { "%02x".format(it) }
            if (!okRead || total != expected.size || !actualHash.equals(expected.sha256, ignoreCase = true)) {
                deleteRetainedApk(context)
                return null
            }
            val packages = context.packageManager
            val signingFlags = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
                PackageManager.GET_SIGNING_CERTIFICATES
            } else {
                @Suppress("DEPRECATION")
                PackageManager.GET_SIGNATURES
            }
            @Suppress("DEPRECATION")
            val info = packages.getPackageArchiveInfo(file.path, signingFlags)
            if (info == null || info.packageName != context.packageName) {
                deleteRetainedApk(context)
                return null
            }
            @Suppress("DEPRECATION")
            val archiveVersion = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
                info.longVersionCode
            } else {
                info.versionCode.toLong()
            }
            if (archiveVersion != expected.versionCode || archiveVersion <= installedVersion) {
                deleteRetainedApk(context)
                return null
            }
            if (!trustsSignerForPackage(context, packages, info)) {
                deleteRetainedApk(context)
                return null
            }
            return file
        }

        private fun trustsSignerForPackage(
            context: Context,
            packages: PackageManager,
            archive: PackageInfo,
        ): Boolean {
            if (archive.packageName != context.packageName) return false
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
                val archived = archive.signingInfo?.apkContentsSigners.orEmpty()
                @Suppress("DEPRECATION")
                val installed = packages.getPackageInfo(context.packageName, PackageManager.GET_SIGNING_CERTIFICATES)
                    .signingInfo?.apkContentsSigners.orEmpty()
                if (archived.isEmpty() || archived.size != installed.size) return false
                return archived.all { signer ->
                    packages.hasSigningCertificate(
                        context.packageName,
                        sha256(signer.toByteArray()),
                        PackageManager.CERT_INPUT_SHA256,
                    )
                }
            }
            @Suppress("DEPRECATION")
            val archived = archive.signatures.orEmpty().toSet()
            @Suppress("DEPRECATION")
            val installed = packages.getPackageInfo(context.packageName, PackageManager.GET_SIGNATURES)
                .signatures.orEmpty().toSet()
            return archived.isNotEmpty() && archived == installed
        }
    }
}
