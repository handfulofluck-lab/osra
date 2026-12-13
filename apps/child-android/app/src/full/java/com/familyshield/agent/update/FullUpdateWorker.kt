package com.familyshield.agent.update

import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.provider.Settings
import android.util.Log
import androidx.work.Worker
import androidx.work.WorkerParameters
import com.familyshield.agent.BuildConfig
import com.familyshield.agent.R
import com.familyshield.agent.di.WorkerEntryPoint
import dagger.hilt.android.EntryPointAccessors
import java.io.ByteArrayOutputStream
import java.io.IOException
import java.io.InputStream
import java.time.Instant
import java.util.Base64

class FullUpdateWorker(context: Context, params: WorkerParameters) : Worker(context, params) {
    override fun doWork(): Result = synchronized(updateLock) {
        val useStagingTestChannel = BuildConfig.STAGING_UPDATE_ROUTING &&
            EntryPointAccessors.fromApplication(applicationContext, WorkerEntryPoint::class.java)
                .agentSettings().usesStagingTestUpdateChannel()
        val config = FullUpdateConfig.forBuild(useStagingTestChannel) ?: return@synchronized Result.success()
        try {
            checkAndUpdate(config)
            Result.success()
        } catch (error: UpdateTransportRefusal) {
            refuse(error.reason)
            Result.success()
        } catch (_: IOException) {
            if (runAttemptCount < 2) Result.retry() else Result.success()
        } catch (_: SecurityException) {
            Log.w(TAG, "update_install_permission_unavailable")
            Result.success()
        } finally {
            com.familyshield.agent.recovery.WorkerHeartbeat.recordWorkerCompleted()
        }
    }

    private fun checkAndUpdate(config: FullUpdateConfig) {
        FullUpdater.cleanupInstalledRetainedApk(applicationContext, BuildConfig.VERSION_CODE.toLong())
        val transport = FullUpdateTransport(config.endpoints)
        val store = FullUpdateState(applicationContext)
        val bytes = transport.read(config.endpoints.manifestUrl, FullUpdatePolicy.MAX_MANIFEST_BYTES.toLong()) {
            readBounded(it, FullUpdatePolicy.MAX_MANIFEST_BYTES)
        } ?: return
        val signature = transport.read(config.endpoints.signatureUrl, SIGNATURE_BYTES.toLong()) {
            try {
                Base64.getDecoder().decode(readBounded(it, SIGNATURE_BYTES).decodeToString().trim())
            } catch (_: IllegalArgumentException) {
                throw UpdateTransportRefusal(UpdateRefusal.BAD_SIGNATURE)
            }
        } ?: return refuse(UpdateRefusal.BAD_SIGNATURE)
        val policy = FullUpdatePolicy(
            publicKeys = config.keys,
            packageName = applicationContext.packageName,
            installedVersion = BuildConfig.VERSION_CODE.toLong(),
            sdkVersion = Build.VERSION.SDK_INT,
            acceptsApkUrl = config.endpoints::acceptsApk,
        )
        val result = policy.verifyManifest(bytes, signature, store.checkpoint())
        val manifest = result.manifest ?: return refuse(requireNotNull(result.refusal))
        // Do not proceed if the anti-rollback state could not be made durable.
        if (!store.accept(manifest)) throw IOException("Could not save the update checkpoint")
        val now = System.currentTimeMillis()
        if (!applicationContext.packageManager.canRequestPackageInstalls()) {
            store.recordPermissionMissing(manifest.versionCode)
            if (!store.mayShowPermissionNotice(manifest.versionCode, now)) return
            val settings = Intent(
                Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES,
                Uri.fromParts("package", applicationContext.packageName, null),
            )
            if (FullUpdateNotice.show(applicationContext, settings, R.string.full_update_permission)) {
                store.permissionNoticePosted(manifest.versionCode, now)
            }
            return
        }

        val updater = FullUpdater(applicationContext, policy)
        if (!store.mayInstall(manifest.versionCode, now, updater.hasOutstandingSession(store, now))) return
        val pairingKey = runCatching {
            EntryPointAccessors.fromApplication(applicationContext, WorkerEntryPoint::class.java)
                .agentSettings().enrollmentKeySync()
        }.getOrNull()
        val activeRefusal = store.activeBackgroundInstallRefusal(pairingKey, Build.FINGERPRINT)
        val retained = updater.findVerifiedRetained(manifest)
        val refusal = if (retained != null) {
            if (!BackgroundInstallRefusalPolicy.shouldAttemptBackgroundCommit(
                    activeRefusal = activeRefusal,
                    targetVersion = manifest.versionCode,
                    hasVerifiedRetained = true,
                )
            ) {
                surfaceAlreadyRefusedUpdate(store, manifest.versionCode, now)
                null
            } else {
                Log.i(TAG, "update_retry_retained")
                updater.writeSession(retained, manifest)
            }
        } else {
            transport.read(manifest.url, manifest.size) { body -> updater.stage(body, manifest) }
        }
        if (refusal != null) refuse(refusal)
    }

    /**
     * #1799: when the exact same build already hit a pre-prompt OEM refusal on this pairing and
     * ROM fingerprint and its verified APK is already retained on disk, keep the Child Home
     * "Update ready" card live and post the notice if eligible without spamming repeated commits
     * or sending duplicate parent alerts.
     */
    private fun surfaceAlreadyRefusedUpdate(store: FullUpdateState, targetVersion: Long, now: Long) {
        val noticeTarget = RetainedUpdatePolicy.effectiveNoticeTargetVersion(
            callbackTargetVersion = targetVersion,
            currentRetained = store.retainedUpdate(),
        )
        store.recordForegroundUpdate(noticeTarget, FullUpdateState.FOREGROUND_RETRY, -1)
        val install = FullUpdateInstallActivity.createIntent(applicationContext, noticeTarget)
        val noticeAvailable = FullUpdateNotice.isAvailable(applicationContext)
        if (noticeAvailable && store.mayShowInstallNotice(noticeTarget, now) &&
            FullUpdateNotice.show(
                context = applicationContext,
                action = install,
                text = R.string.full_update_blocked_body,
                titleRes = R.string.full_update_blocked_title,
            )
        ) {
            store.installNoticePosted(noticeTarget, now)
        }
        UpdateBlockedNotifier.reportBlocked(
            context = applicationContext,
            targetVersion = noticeTarget,
            reason = if (noticeAvailable) FullUpdateResultPolicy.REASON_SYSTEM_BLOCKED
                else FullUpdateResultPolicy.REASON_NOTIFICATIONS_BLOCKED,
        )
    }

    private fun refuse(reason: UpdateRefusal) {
        val event = if (reason == UpdateRefusal.STALE_MANIFEST) "update_stale" else "update_refused:${reason.name.lowercase()}"
        Log.i(TAG, event)
        if (reason == UpdateRefusal.STALE_MANIFEST) FullUpdateState(applicationContext).stale()
    }

    private fun readBounded(input: InputStream, max: Int): ByteArray {
        val bytes = ByteArrayOutputStream()
        val buffer = ByteArray(DEFAULT_BUFFER_SIZE)
        while (true) {
            val count = input.read(buffer)
            if (count < 0) return bytes.toByteArray()
            if (bytes.size() + count > max) throw UpdateTransportRefusal(UpdateRefusal.BAD_MANIFEST)
            bytes.write(buffer, 0, count)
        }
    }

    companion object {
        private const val TAG = "FullUpdateWorker"
        private const val SIGNATURE_BYTES = 256
        private val updateLock = Any()
    }
}

internal class FullUpdateState(context: Context) {
    private val prefs = context.getSharedPreferences("full_update_state", Context.MODE_PRIVATE)

    fun checkpoint(): UpdateCheckpoint? {
        val version = prefs.getLong("accepted_version", 0)
        if (version <= 0) return null
        return UpdateCheckpoint(version, Instant.ofEpochMilli(prefs.getLong("accepted_released_at", 0)))
    }

    fun accept(manifest: FullUpdateManifest, nowMs: Long = System.currentTimeMillis()): Boolean {
        val previousAccepted = prefs.getLong("accepted_version", 0L)
        val editor = prefs.edit()
            .putLong("accepted_version", manifest.versionCode)
            .putLong("accepted_released_at", Instant.parse(manifest.releasedAt).toEpochMilli())
            .putBoolean("stale", false)
        if (previousAccepted != manifest.versionCode || prefs.getLong("pending_detected_at", 0L) <= 0L) {
            editor.putLong("pending_detected_at", nowMs)
        }
        return editor.commit()
    }

    fun pendingVersion(installedVersion: Long = BuildConfig.VERSION_CODE.toLong()): Long {
        val accepted = prefs.getLong("accepted_version", 0L)
        return if (accepted > installedVersion) accepted else 0L
    }

    fun pendingDetectedAtMs(installedVersion: Long = BuildConfig.VERSION_CODE.toLong()): Long? {
        if (pendingVersion(installedVersion) <= 0L) return null
        val detected = prefs.getLong("pending_detected_at", 0L)
        return detected.takeIf { it > 0L }
    }

    fun clearPending(installedVersion: Long) {
        val accepted = prefs.getLong("accepted_version", 0L)
        if (installedVersion <= 0L || accepted <= installedVersion) {
            prefs.edit()
                .remove("pending_detected_at")
                .remove("confirmation_prompted_session_id")
                .remove("confirmation_prompted_version")
                .apply()
        }
    }

    /**
     * Records that the app opened Android's confirmation for this session. A pending-action
     * callback without a visible confirmation cannot support a dismissal claim.
     */
    fun markConfirmationPrompted(sessionId: Int, targetVersion: Long) {
        prefs.edit()
            .putInt("confirmation_prompted_session_id", sessionId)
            .putLong("confirmation_prompted_version", targetVersion)
            .commit()
    }

    fun wasConfirmationPrompted(sessionId: Int, targetVersion: Long): Boolean =
        FullUpdateResultPolicy.matchesPromptedSession(
            storedSessionId = prefs.getInt("confirmation_prompted_session_id", -1),
            storedVersion = prefs.getLong("confirmation_prompted_version", 0L),
            sessionId = sessionId,
            targetVersion = targetVersion,
        )

    fun clearConfirmationPrompted() {
        prefs.edit()
            .remove("confirmation_prompted_session_id")
            .remove("confirmation_prompted_version")
            .apply()
    }

    fun claimDeclinedAlert(targetVersion: Long): Boolean = synchronized(declinedLock) {
        val previous = prefs.getLong("declined_alerted_version", 0L)
        if (!FullUpdateResultPolicy.shouldAlertDeclined(targetVersion, previous)) return false
        prefs.edit().putLong("declined_alerted_version", targetVersion).commit()
    }

    /**
     * #1704 / osra-security#146: one `update_blocked` parent alert per (enrollment, targetBuild).
     * Scoped to the immutable enrollment key so re-pairing to a new enrollment never suppresses
     * a legitimate blocked-update alert for the same target build.
     */
    fun claimBlockedAlert(enrollmentKey: String, targetVersion: Long): Boolean = synchronized(blockedLock) {
        val nextClaim = FullUpdateResultPolicy.blockedClaimKey(enrollmentKey, targetVersion) ?: return false
        val previous = prefs.getString("blocked_alerted_claim", null)
        if (!FullUpdateResultPolicy.shouldClaimBlockedForEnrollment(enrollmentKey, targetVersion, previous)) {
            return false
        }
        prefs.edit()
            .putString("blocked_alerted_claim", nextClaim)
            .remove("blocked_alerted_version")
            .commit()
    }

    /** Atomically publishes [candidate] as one serialized tuple under [retainedLock], never regressing. */
    fun saveRetainedUpdateIfNewer(candidate: RetainedUpdateMetadata): Boolean = synchronized(retainedLock) {
        val current = readRetainedUnlocked()
        if (!RetainedUpdatePolicy.shouldPublishRetained(current, candidate)) return false
        prefs.edit()
            .putString("retained_update_tuple", RetainedUpdatePolicy.encodeMetadata(candidate))
            .remove("retained_version")
            .remove("retained_sha256")
            .remove("retained_size")
            .commit()
    }

    /** osra-security#145: reads one consistent retained metadata snapshot under [retainedLock]. */
    fun retainedUpdate(): RetainedUpdateMetadata? = synchronized(retainedLock) {
        readRetainedUnlocked()
    }

    private fun readRetainedUnlocked(): RetainedUpdateMetadata? {
        val encoded = prefs.getString("retained_update_tuple", null)
        if (encoded != null) return RetainedUpdatePolicy.decodeMetadata(encoded)
        val version = prefs.getLong("retained_version", 0L)
        val sha256 = prefs.getString("retained_sha256", null)?.trim().orEmpty()
        val size = prefs.getLong("retained_size", 0L)
        if (version <= 0L || sha256.isEmpty() || size <= 0L) return null
        val candidate = RetainedUpdateMetadata(versionCode = version, sha256 = sha256, size = size)
        return if (RetainedUpdatePolicy.isWellFormed(candidate)) candidate else null
    }

    fun clearRetainedUpdateIfAtOrBelow(upToVersion: Long): Boolean = synchronized(retainedLock) {
        if (!RetainedUpdatePolicy.shouldClearMetadataOnCleanup(readRetainedUnlocked(), upToVersion)) return false
        prefs.edit()
            .remove("retained_update_tuple")
            .remove("retained_version")
            .remove("retained_sha256")
            .remove("retained_size")
            .commit()
    }

    fun clearRetainedUpdateIfMatches(failed: RetainedUpdateMetadata): Boolean = synchronized(retainedLock) {
        if (!RetainedUpdatePolicy.shouldClearMetadataOnVerifyFailure(readRetainedUnlocked(), failed)) return false
        prefs.edit()
            .remove("retained_update_tuple")
            .remove("retained_version")
            .remove("retained_sha256")
            .remove("retained_size")
            .commit()
    }

    fun isStale(): Boolean = prefs.getBoolean("stale", false)

    fun stale() {
        prefs.edit().putBoolean("stale", true).apply()
    }

    fun mayInstall(version: Long, now: Long, outstandingSession: Boolean): Boolean {
        val permissionWasMissing = prefs.getLong("install_permission_missing_version", 0L) == version
        val previousVersion = if (permissionWasMissing) 0L else prefs.getLong("last_install_version", 0L)
        return FullUpdateRetryPolicy.mayInstall(
            version, now, previousVersion, prefs.getLong("last_install_at", 0L), outstandingSession,
        )
    }

    fun recordPermissionMissing(version: Long) {
        prefs.edit().putLong("install_permission_missing_version", version).apply()
    }

    fun lastInstallSessionId(): Int = prefs.getInt("last_install_session_id", -1)

    fun recordForegroundUpdate(targetVersion: Long, action: String, sessionId: Int): Boolean {
        if (targetVersion <= 0 || targetVersion != pendingVersion()) return false
        return prefs.edit().putString("foreground_update", "$targetVersion|$action|$sessionId").commit()
    }

    fun foregroundUpdate(): ForegroundUpdate? = installHandoff()?.takeIf { it.version == pendingVersion() }

    fun installHandoff(): ForegroundUpdate? {
        val fields = prefs.getString("foreground_update", null)?.split('|') ?: return null
        if (fields.size != 3) return null
        val version = fields[0].toLongOrNull()?.takeIf { it > 0L } ?: return null
        val sessionId = fields[2].toIntOrNull() ?: return null
        return ForegroundUpdate(version, fields[1], sessionId)
    }

    fun clearForegroundUpdate(sessionId: Int, expectedAction: String? = null) {
        val handoff = installHandoff() ?: return
        if (handoff.sessionId == sessionId && (expectedAction == null || handoff.action == expectedAction)) {
            prefs.edit().remove("foreground_update").commit()
        }
    }

    data class ForegroundUpdate(val version: Long, val action: String, val sessionId: Int)

    fun beginInstallSession(sessionId: Int, version: Long, at: Long): Boolean = prefs.edit()
        .putInt("last_install_session_id", sessionId)
        .putLong("last_install_version", version)
        .putLong("last_install_at", at)
        .remove("install_permission_missing_version")
        .commit()

    fun mayShowPermissionNotice(version: Long, now: Long): Boolean {
        return FullUpdateRetryPolicy.mayNotify(
            version, now, prefs.getLong("last_permission_prompt_version", 0L),
            prefs.getLong("last_permission_prompt_at", 0L),
        )
    }

    fun permissionNoticePosted(version: Long, at: Long) {
        prefs.edit().putLong("last_permission_prompt_version", version)
            .putLong("last_permission_prompt_at", at).apply()
    }

    fun mayShowInstallNotice(version: Long, now: Long): Boolean =
        FullUpdateRetryPolicy.mayNotify(
            version, now, prefs.getLong("last_install_notice_version", 0L),
            prefs.getLong("last_install_notice_at", 0L),
        )

    fun installNoticePosted(version: Long, at: Long) {
        prefs.edit().putLong("last_install_notice_version", version)
            .putLong("last_install_notice_at", at).apply()
    }

    /**
     * #1799: atomically persists a pre-prompt background-install refusal record scoped to
     * `(pairingKey, Build.FINGERPRINT, build, recordedAtMs)`.
     */
    fun recordBackgroundInstallRefusal(
        pairingKey: String?,
        fingerprint: String?,
        build: Long,
        recordedAtMs: Long,
    ): Boolean = synchronized(refusalLock) {
        val key = pairingKey?.trim().orEmpty()
        val fp = fingerprint?.trim().orEmpty()
        val encoded = BackgroundInstallRefusalPolicy.encode(
            BackgroundInstallRefusal(
                pairingKey = key,
                fingerprint = fp,
                build = build,
                recordedAtMs = recordedAtMs,
            ),
        ) ?: return false
        prefs.edit().putString("bg_install_refusal", encoded).commit()
    }

    /**
     * #1799: reads the active refusal record for `(currentPairingKey, currentFingerprint)`,
     * automatically clearing any stale record from an earlier pairing or older ROM fingerprint.
     */
    fun activeBackgroundInstallRefusal(
        currentPairingKey: String?,
        currentFingerprint: String?,
    ): BackgroundInstallRefusal? = synchronized(refusalLock) {
        val stored = BackgroundInstallRefusalPolicy.decode(prefs.getString("bg_install_refusal", null))
        val eval = BackgroundInstallRefusalPolicy.evaluate(stored, currentPairingKey, currentFingerprint)
        if (eval.state == BackgroundInstallRefusalPolicy.ActiveState.STALE_CLEAR) {
            prefs.edit().remove("bg_install_refusal").commit()
        }
        eval.active
    }

    /** #1799: clears refusal memory on successful background install or unpair/re-pair. */
    fun clearBackgroundInstallRefusal() = synchronized(refusalLock) {
        prefs.edit().remove("bg_install_refusal").commit()
    }

    companion object {
        const val FOREGROUND_CONFIRM = "confirm"
        const val FOREGROUND_RETRY = "retry"
        const val FOREGROUND_VERIFICATION_REFUSED = "verification_refused"
        private val declinedLock = Any()
        private val blockedLock = Any()
        private val retainedLock = Any()
        private val refusalLock = Any()
    }
}
