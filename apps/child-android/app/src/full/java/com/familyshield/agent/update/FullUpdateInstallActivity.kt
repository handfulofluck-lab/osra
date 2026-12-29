package com.familyshield.agent.update

import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Bundle
import android.provider.Settings
import android.util.Log
import androidx.activity.ComponentActivity
import androidx.core.content.FileProvider
import androidx.core.content.IntentCompat
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

/**
 * #1704: foreground installer handoff launched when the child or parent taps the "OSRA needs an
 * update" notification after a background `PackageInstaller.Session.commit()` failure (e.g. MIUI
 * `PKMSImpl: assertCallerAndPackage: Permission denied`).
 *
 * Not exported. Never re-downloads when a verified retained APK is already present: re-verifies
 * exact size, SHA-256, package name, strictly newer versionCode, and matching signing certificate
 * on `Dispatchers.IO`, then launches Android's own system installer (`ACTION_VIEW` with a private
 * `FileProvider` URI and `FLAG_GRANT_READ_URI_PERMISSION`). If the retained APK is missing or fails
 * re-verification, deletes it and requests an immediate `FullUpdateWorker` fetch instead.
 */
class FullUpdateInstallActivity : ComponentActivity() {

    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        val targetVersion = intent.getLongExtra(EXTRA_TARGET_VERSION, 0L)
        if (intent.action == ACTION_SYSTEM_CONFIRMATION) {
            openSystemConfirmation(targetVersion)
            finish()
            return
        }

        if (!packageManager.canRequestPackageInstalls()) {
            Log.i(TAG, "unknown-sources permission missing on manual update tap; opening Settings")
            runCatching {
                startActivity(
                    Intent(
                        Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES,
                        Uri.fromParts("package", packageName, null),
                    ).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK),
                )
            }.onFailure { err ->
                Log.w(TAG, "failed to open unknown-sources Settings", err)
            }
            finish()
            return
        }

        scope.launch {
            val verifiedApk = withContext(Dispatchers.IO) {
                FullUpdater.verifyRetainedApkForInstall(applicationContext, targetVersion)
            }
            if (verifiedApk == null) {
                Log.w(TAG, "retained update APK missing or failed re-verification; requesting fresh check")
                runCatching { ChildUpdateSchedule.requestImmediate(applicationContext) }
                finish()
                return@launch
            }
            runCatching {
                val uri = FileProvider.getUriForFile(
                    this@FullUpdateInstallActivity,
                    "${packageName}$FILE_PROVIDER_AUTHORITY_SUFFIX",
                    verifiedApk,
                )
                val installIntent = Intent(Intent.ACTION_VIEW)
                    .setDataAndType(uri, APK_MIME_TYPE)
                    .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_ACTIVITY_NEW_TASK)
                startActivity(installIntent)
            }.onFailure { err ->
                Log.w(TAG, "failed to open system installer for retained update APK", err)
            }
            finish()
        }
    }

    private fun openSystemConfirmation(targetVersion: Long) {
        val sessionId = intent.getIntExtra(EXTRA_SESSION_ID, -1)
        val state = FullUpdateState(this)
        val session = packageManager.packageInstaller.getSessionInfo(sessionId)
        val confirmation = IntentCompat.getParcelableExtra(intent, EXTRA_SYSTEM_CONFIRMATION, Intent::class.java)
        if (targetVersion != state.pendingVersion() || sessionId < 0 ||
            session?.appPackageName != packageName || confirmation == null
        ) return
        runCatching { startActivity(confirmation) }
            .onSuccess { state.markConfirmationPrompted(sessionId, targetVersion) }
            .onFailure { Log.w(TAG, "failed to open system installer confirmation", it) }
    }

    override fun onDestroy() {
        scope.cancel()
        super.onDestroy()
    }

    companion object {
        private const val TAG = "FullUpdateInstall"
        internal const val FILE_PROVIDER_AUTHORITY_SUFFIX = ".full_update.fileprovider"
        internal const val APK_MIME_TYPE = "application/vnd.android.package-archive"
        const val EXTRA_TARGET_VERSION = "com.osratech.child.full.EXTRA_RETAINED_TARGET_VERSION"
        private const val ACTION_SYSTEM_CONFIRMATION = "com.osratech.child.full.SHOW_UPDATE_CONFIRMATION"
        private const val EXTRA_SESSION_ID = "com.osratech.child.full.UPDATE_CONFIRMATION_SESSION_ID"
        private const val EXTRA_SYSTEM_CONFIRMATION = "com.osratech.child.full.SYSTEM_UPDATE_CONFIRMATION"

        private fun confirmationRoute(context: Context) = Intent(context, FullUpdateInstallActivity::class.java)
            .setAction(ACTION_SYSTEM_CONFIRMATION)
            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)

        fun rememberConfirmation(context: Context, targetVersion: Long, sessionId: Int, confirmation: Intent) {
            if (sessionId < 0 || targetVersion <= 0) return
            val route = confirmationRoute(context)
                .putExtra(EXTRA_TARGET_VERSION, targetVersion)
                .putExtra(EXTRA_SESSION_ID, sessionId)
                .putExtra(EXTRA_SYSTEM_CONFIRMATION, confirmation)
            PendingIntent.getActivity(context, sessionId, route, PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT)
        }

        fun pendingConfirmation(context: Context, sessionId: Int): PendingIntent? {
            if (sessionId < 0) return null
            return PendingIntent.getActivity(context, sessionId, confirmationRoute(context),
                PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_NO_CREATE)
        }

        fun createIntent(context: Context, targetVersion: Long): Intent =
            Intent(context, FullUpdateInstallActivity::class.java)
                .putExtra(EXTRA_TARGET_VERSION, targetVersion)
                .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
    }
}
