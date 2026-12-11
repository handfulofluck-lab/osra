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
                }
            }
        }
    }

    companion object {
        private const val TAG = "FullUpdater"
        private const val RESULT_ACTION = "com.osratech.child.full.UPDATE_SESSION_RESULT"
        internal const val EXTRA_TARGET_VERSION = "com.osratech.child.full.EXTRA_TARGET_VERSION"

        private fun sha256(bytes: ByteArray): ByteArray = MessageDigest.getInstance("SHA-256").digest(bytes)
    }
}
