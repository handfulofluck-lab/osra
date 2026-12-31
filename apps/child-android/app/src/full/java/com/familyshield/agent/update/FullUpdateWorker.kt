package com.familyshield.agent.update

import android.content.Context
import android.content.Intent
import android.content.SharedPreferences
import android.net.Uri
import android.os.Build
import android.provider.Settings
import android.util.Log
import androidx.work.Worker
import androidx.work.WorkerParameters
import com.familyshield.agent.BuildConfig
import com.familyshield.agent.R
import com.familyshield.agent.di.WorkerEntryPoint
import com.familyshield.agent.setup.SetupCompletionStore
import dagger.hilt.android.EntryPointAccessors
import java.io.ByteArrayOutputStream
import java.io.IOException
import java.io.InputStream
import java.time.Instant
import java.util.Base64

/** Android's page where this app is allowed to install its own updates. */
internal fun installPermissionSettings(context: Context): Intent = Intent(
    Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES,
    Uri.fromParts("package", context.packageName, null),
)

class FullUpdateWorker(context: Context, params: WorkerParameters) : Worker(context, params) {
    override fun doWork(): Result {
        try {
            if (FullUpdateConfig.channelForBuild() == null) return Result.success()
            return synchronized(updateLock) {
                val entry = EntryPointAccessors.fromApplication(applicationContext, WorkerEntryPoint::class.java)
                val useStagingTestChannel = BuildConfig.STAGING_UPDATE_ROUTING &&
                    entry.agentSettings().usesStagingTestUpdateChannel()
                val channel = FullUpdateConfig.channelForBuild(useStagingTestChannel)
                    ?: return@synchronized Result.success()
                val state = FullUpdateState(applicationContext)
                val previous = state.updateReport()
                val checkStartedAt = System.currentTimeMillis()
                val outcome = try {
                    val config = FullUpdateConfig.forBuild(useStagingTestChannel)
                    if (config == null) UpdateCheckOutcome("failed", "other") else checkAndUpdate(config)
                } catch (error: UpdateTransportRefusal) {
                    refuse(error.reason)
                } catch (error: UpdateStageIOException) {
                    UpdateCheckOutcome("failed", error.failureCode, retry = error.failureCode == "network" && runAttemptCount < 2)
                } catch (_: IOException) {
                    UpdateCheckOutcome("failed", "network", retry = runAttemptCount < 2)
                } catch (_: SecurityException) {
                    Log.w(TAG, "update_install_permission_unavailable")
                    UpdateCheckOutcome("failed", "install_denied")
                }
                val checkedAt = System.currentTimeMillis()
                val record = state.recordCheckResult(
                    channel = channel,
                    checkedAtMs = checkedAt,
                    result = outcome.result,
                    failureCode = outcome.failureCode,
                    onlyIfPreviousBeforeMs = checkStartedAt.takeIf { outcome.result == "downloaded" },
                )
                when (record) {
                    UpdateRecordResult.WRITTEN -> {
                        val next = state.updateReport() ?: return@synchronized Result.failure()
                        if (UpdateReportPolicy.shouldReportImmediately(previous, next)) {
                            kotlinx.coroutines.runBlocking { entry.usageReporter().reportCapabilitiesIfChanged() }
                        }
                    }
                    UpdateRecordResult.FAILED -> {
                        return@synchronized if (runAttemptCount < 2) Result.retry() else Result.failure()
                    }
                    UpdateRecordResult.SKIPPED -> Unit
                }
                if (outcome.retry) Result.retry() else Result.success()
            }
        } finally {
            com.familyshield.agent.recovery.WorkerHeartbeat.recordWorkerCompleted()
        }
    }

    internal fun checkAndUpdate(config: FullUpdateConfig): UpdateCheckOutcome {
        FullUpdater.cleanupInstalledRetainedApk(applicationContext, BuildConfig.VERSION_CODE.toLong())
        val transport = FullUpdateTransport(config.endpoints)
        val store = FullUpdateState(applicationContext)
        val bytes = transport.read(config.endpoints.manifestUrl, FullUpdatePolicy.MAX_MANIFEST_BYTES.toLong()) {
            readBounded(it, FullUpdatePolicy.MAX_MANIFEST_BYTES)
        } ?: return refuse(UpdateRefusal.BAD_MANIFEST)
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
        if (!store.accept(manifest)) throw UpdateStageIOException("storage")
        val now = System.currentTimeMillis()
        val canInstall = applicationContext.packageManager.canRequestPackageInstalls()
        if (!canInstall) {
            store.recordPermissionMissing(manifest.versionCode)
            // The parent hears it within the hour (#2647), not only from the server's 24 h check. During setup the item is still on
            // the list of steps, so nothing is sent before setup is complete.
            val deviceId = EntryPointAccessors.fromApplication(applicationContext, WorkerEntryPoint::class.java)
                .agentSettings().deviceIdSync()
            if (SetupCompletionStore.isCompletedForDevice(applicationContext, deviceId)) {
                UpdateBlockedNotifier.reportBlocked(
                    context = applicationContext,
                    targetVersion = manifest.versionCode,
                    reason = FullUpdateResultPolicy.blockedReason(FullUpdateNotice.isAvailable(applicationContext)),
                )
            }
            if (!store.mayShowPermissionNotice(manifest.versionCode, now)) {
                val previous = store.updateReport()
                return UpdateCheckOutcome(previous?.lastResult ?: "prompted", previous?.failureCode)
            }
            val settings = installPermissionSettings(applicationContext)
            if (FullUpdateNotice.show(applicationContext, settings, R.string.full_update_permission)) {
                store.permissionNoticePosted(manifest.versionCode, now)
            }
            return UpdateCheckOutcome("prompted")
        }

        val updater = FullUpdater(applicationContext, policy)
        if (!store.mayInstall(manifest.versionCode, now, updater.hasOutstandingSession(store, now))) {
            val previous = store.updateReport()
            return UpdateCheckOutcome(previous?.lastResult ?: "prompted", previous?.failureCode)
        }
        val pairingKey = runCatching {
            EntryPointAccessors.fromApplication(applicationContext, WorkerEntryPoint::class.java)
                .agentSettings().enrollmentKeySync()
        }.getOrNull()
        // #1799: auto-clear stale refusal memory if pairing or ROM fingerprint changed; never skip commit.
        store.activeBackgroundInstallRefusal(pairingKey, Build.FINGERPRINT)
        val currentForeground = store.foregroundUpdate()
        if (BackgroundInstallRefusalPolicy.shouldPreserveVerificationRefused(
                currentForegroundVersion = currentForeground?.version,
                currentForegroundAction = currentForeground?.action,
                targetVersion = manifest.versionCode,
            )
        ) {
            val previous = store.updateReport()
            return UpdateCheckOutcome(previous?.lastResult ?: "prompted", previous?.failureCode)
        }
        val retained = updater.findVerifiedRetained(manifest)
        var refusal: UpdateRefusal? = null
        val transfer = if (retained != null) {
            Log.i(TAG, "update_retry_retained")
            refusal = updater.writeSession(retained, manifest)
            true
        } else {
            try {
                transport.read(manifest.url, manifest.size) { body ->
                    refusal = updater.stage(body, manifest)
                    refusal == null
                }
            } catch (error: UpdateStageIOException) {
                throw error
            } catch (error: UpdateTransportRefusal) {
                throw error
            } catch (_: IOException) {
                throw UpdateStageIOException("download")
            }
        }
        if (refusal != null) return refuse(requireNotNull(refusal))
        if (transfer != true) return UpdateCheckOutcome("failed", "download")
        return UpdateCheckOutcome("downloaded")
    }

    private fun refuse(reason: UpdateRefusal): UpdateCheckOutcome {
        val event = if (reason == UpdateRefusal.STALE_MANIFEST) "update_stale" else "update_refused:${reason.name.lowercase()}"
        Log.i(TAG, event)
        if (reason == UpdateRefusal.STALE_MANIFEST) FullUpdateState(applicationContext).stale()
        return if (reason == UpdateRefusal.NOT_NEWER) {
            UpdateCheckOutcome("up_to_date")
        } else {
            UpdateCheckOutcome("failed", UpdateReportPolicy.refusalCode(reason))
        }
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

internal data class UpdateCheckOutcome(val result: String, val failureCode: String? = null, val retry: Boolean = false)

internal class UpdateStageIOException(val failureCode: String) : IOException()

internal enum class UpdateRecordResult { WRITTEN, SKIPPED, FAILED }

internal class FullUpdateState internal constructor(private val prefs: SharedPreferences) {
    constructor(context: Context) : this(context.getSharedPreferences("full_update_state", Context.MODE_PRIVATE))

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

    /** #2647: the claimed alert is planned for later. */
    fun startBlockedAlertWait(enrollmentKey: String, targetVersion: Long) = synchronized(blockedLock) {
        prefs.edit()
            .putString("blocked_alert_waits", FullUpdateResultPolicy.blockedClaimKey(enrollmentKey, targetVersion))
            .commit()
    }

    /** True for the one caller that ends the wait of exactly this alert. */
    fun endBlockedAlertWait(enrollmentKey: String, targetVersion: Long): Boolean = synchronized(blockedLock) {
        val claim = FullUpdateResultPolicy.blockedClaimKey(enrollmentKey, targetVersion) ?: return false
        if (prefs.getString("blocked_alert_waits", null) != claim) return false
        prefs.edit().remove("blocked_alert_waits").commit()
    }

    fun declinedAlertedVersion(): Long = prefs.getLong("declined_alerted_version", 0L)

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

    fun updateReport(): UpdateProgressReport? = synchronized(reportLock) {
        readUpdateReport(prefs.all)
    }

    private fun readUpdateReport(values: Map<String?, *>): UpdateProgressReport? {
        val channel = values["update_channel"] as? String ?: return null
        val lastCheckAt = values["update_last_check_at"] as? String ?: return null
        val lastResult = values["update_last_result"] as? String ?: return null
        return UpdateProgressReport(
            channel = channel,
            lastCheckAt = lastCheckAt,
            lastResult = lastResult,
            failureCode = values["update_failure_code"] as? String,
        )
    }

    fun recordCheckResult(
        channel: String,
        checkedAtMs: Long,
        result: String,
        failureCode: String? = null,
        onlyIfPreviousBeforeMs: Long? = null,
    ): UpdateRecordResult = synchronized(reportLock) {
        require(channel in UpdateReportPolicy.CHANNELS)
        require(result in UpdateReportPolicy.RESULTS)
        require(if (result == "failed") failureCode in UpdateReportPolicy.FAILURE_CODES else failureCode == null)
        if (onlyIfPreviousBeforeMs != null) {
            val previous = readUpdateReport(prefs.all)
            val previousMs = previous?.let {
                runCatching { Instant.parse(it.lastCheckAt).toEpochMilli() }.getOrNull()
            }
            if (previousMs != null && previousMs >= onlyIfPreviousBeforeMs) {
                return UpdateRecordResult.SKIPPED
            }
        }
        val committed = prefs.edit()
            .putString("update_channel", channel)
            .putString("update_last_check_at", UpdateReportPolicy.checkedAt(checkedAtMs))
            .putString("update_last_result", result)
            .putString("update_failure_code", failureCode)
            .commit()
        if (committed) UpdateRecordResult.WRITTEN else UpdateRecordResult.FAILED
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

    /** True while the waiting build could not be installed because the install permission is off. */
    fun waitsForInstallPermission(): Boolean =
        pendingVersion().let { it > 0L && it == prefs.getLong("install_permission_missing_version", 0L) }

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
        private val reportLock = Any()
        private val refusalLock = Any()
    }
}
