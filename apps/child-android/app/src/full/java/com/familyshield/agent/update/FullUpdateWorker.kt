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
        val canInstall = applicationContext.packageManager.canRequestPackageInstalls()
        if (!store.mayPrompt(manifest.versionCode, now, canInstall)) return

        if (!canInstall) {
            val settings = Intent(
                Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES,
                Uri.fromParts("package", applicationContext.packageName, null),
            )
            FullUpdateNotice.show(applicationContext, settings, R.string.full_update_permission)
            store.prompted(manifest.versionCode, now, installing = false)
            return
        }

        val updater = FullUpdater(applicationContext, policy)
        val transfer = transport.read(manifest.url, manifest.size) { body ->
            val refusal = updater.stage(body, manifest)
            if (refusal != null) refuse(refusal)
            refusal == null
        }
        if (transfer == true) store.prompted(manifest.versionCode, now, installing = true)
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
     * Records that Android delivered `STATUS_PENDING_USER_ACTION` for this session so a
     * subsequent `STATUS_FAILURE_ABORTED` / `STATUS_FAILURE_BLOCKED` can be attributed to
     * user/Play Protect dismissal rather than a pre-prompt OEM refusal (e.g. MIUI `PKMSImpl`).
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

    fun mayPrompt(version: Long, now: Long, installing: Boolean): Boolean {
        val key = if (installing) "last_install" else "last_permission_prompt"
        val previous = prefs.getLong("${key}_at", 0)
        return prefs.getLong("${key}_version", 0) != version || now < previous ||
            now - previous >= PROMPT_INTERVAL_MS
    }

    fun prompted(version: Long, at: Long, installing: Boolean) {
        val key = if (installing) "last_install" else "last_permission_prompt"
        prefs.edit().putLong("${key}_version", version).putLong("${key}_at", at).apply()
    }

    companion object {
        private const val PROMPT_INTERVAL_MS = 6 * 60 * 60 * 1000L
        private val declinedLock = Any()
        private val blockedLock = Any()
        private val retainedLock = Any()
    }
}
