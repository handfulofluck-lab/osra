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
import com.familyshield.agent.BuildConfig
import com.familyshield.agent.R
import com.familyshield.agent.di.WorkerEntryPoint
import com.familyshield.agent.telemetry.UsageReporter
import dagger.hilt.android.EntryPointAccessors
import java.io.File
import java.io.IOException
import java.io.InputStream
import java.io.OutputStream
import java.security.MessageDigest
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.launch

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
            if (!retainVerifiedArchive(context, archive, manifest)) throw UpdateStageIOException("storage")
            return writeSession(archive, manifest)
        } finally {
            archive.delete()
        }
    }

    fun hasOutstandingSession(state: FullUpdateState, now: Long): Boolean {
        val installer = packages.packageInstaller
        val handoff = state.installHandoff()
        if (handoff?.action == FullUpdateState.FOREGROUND_CONFIRM && handoff.sessionId >= 0) {
            val confirmation = FullUpdateInstallActivity.pendingConfirmation(context, handoff.sessionId)
            val obsolete = handoff.version != state.pendingVersion()
            val session = installer.getSessionInfo(handoff.sessionId)
            // A reboot can discard the confirmation token while the owned installer session survives.
            if (session?.appPackageName == context.packageName && (obsolete || confirmation == null)) {
                runCatching { installer.abandonSession(handoff.sessionId) }.onSuccess {
                    confirmation?.cancel()
                    state.clearForegroundUpdate(handoff.sessionId, FullUpdateState.FOREGROUND_CONFIRM)
                }
            }
        }
        val trackedSession = state.lastInstallSessionId()
        return installer.mySessions.filter { it.appPackageName == context.packageName }.any { session ->
            if (Build.VERSION.SDK_INT < Build.VERSION_CODES.S) {
                return@any session.sessionId == trackedSession
            }
            if (FullUpdateRetryPolicy.isAbandonedSession(session.isCommitted, session.isActive, session.createdMillis, now)) {
                return@any runCatching { installer.abandonSession(session.sessionId) }.isFailure
            }
            session.sessionId == trackedSession || session.isCommitted || session.isActive
        }
    }

    fun findVerifiedRetained(manifest: FullUpdateManifest): File? {
        val retained = FullUpdateState(context).retainedUpdate() ?: return null
        if (!FullUpdateRetryPolicy.matchesRetained(retained, manifest.versionCode, manifest.sha256, manifest.size)) {
            return null
        }
        return verifyRetainedArchive(context, retained, com.familyshield.agent.BuildConfig.VERSION_CODE.toLong())
    }

    fun writeSession(archive: File, manifest: FullUpdateManifest): UpdateRefusal? = try {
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
                val state = FullUpdateState(context)
                if (!state.beginInstallSession(sessionId, manifest.versionCode, System.currentTimeMillis())) {
                    throw java.io.IOException("Could not save the update session")
                }
                state.clearConfirmationPrompted()
                session.commit(callback.intentSender)
                committed = true
            }
        } finally {
            if (!committed) runCatching { installer.abandonSession(sessionId) }
        }
        null
    } catch (error: UpdateTransportRefusal) {
        throw error
    } catch (_: IOException) {
        throw UpdateStageIOException("install_session")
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

    open class ResultReceiver(private val workerEntryPoint: WorkerEntryPoint? = null) : BroadcastReceiver() {
        override fun onReceive(context: Context, intent: Intent) {
            if (intent.action != RESULT_ACTION) return
            val state = FullUpdateState(context)
            val status = intent.getIntExtra(PackageInstaller.EXTRA_STATUS, PackageInstaller.STATUS_FAILURE)
            val sessionId = intent.getIntExtra(PackageInstaller.EXTRA_SESSION_ID, -1)
            val targetVersion = intent.getLongExtra(EXTRA_TARGET_VERSION, state.pendingVersion())
            val latestSession = state.lastInstallSessionId()
            if (!FullUpdateRetryPolicy.isCurrentResult(status == PackageInstaller.STATUS_SUCCESS, sessionId, latestSession)) {
                return
            }
            val now = System.currentTimeMillis()
            val confirmationShown = state.wasConfirmationPrompted(sessionId, targetVersion)
            val verificationRefused = FullUpdateResultPolicy.verifierRefused(
                intent.getStringExtra(PackageInstaller.EXTRA_STATUS_MESSAGE),
            )
            val classification = FullUpdateResultPolicy.classify(
                status,
                confirmationShown = confirmationShown,
                verificationRefused = verificationRefused,
            )
            var reporter: UsageReporter? = null
            // #1860 review: read the stored handoff BEFORE clearing it, so a same-session ordinary
            // failure can't wipe an explicit FOREGROUND_VERIFICATION_REFUSED for this build.
            val priorHandoff = state.foregroundUpdate()
            if (classification.outcome != FullUpdateResultPolicy.Outcome.NEEDS_CONFIRMATION) {
                FullUpdateInstallActivity.pendingConfirmation(context, sessionId)?.cancel()
            }
            if (BackgroundInstallRefusalPolicy.mayClearHandoffOnResult(
                    outcome = classification.outcome,
                    reason = classification.reason,
                    currentForegroundVersion = priorHandoff?.version,
                    currentForegroundAction = priorHandoff?.action,
                    targetVersion = targetVersion,
                )
            ) {
                state.clearForegroundUpdate(sessionId)
            }
            when (classification.outcome) {
                FullUpdateResultPolicy.Outcome.NEEDS_CONFIRMATION -> {
                    val confirmation = IntentCompat.getParcelableExtra(intent, Intent.EXTRA_INTENT, Intent::class.java)
                        ?: return
                    rememberInstallConfirmation(context, targetVersion, sessionId, confirmation)
                    if (!state.recordForegroundUpdate(targetVersion, FullUpdateState.FOREGROUND_CONFIRM, sessionId)) {
                        cancelInstallConfirmation(context, sessionId)
                    }
                    reporter = reportInstallOutcome(context, "prompted")
                    // #1646: always route through the short Play Protect walkthrough right before
                    // the system installer opens (every update that needs a tap, not only the first).
                    val guide = createInstallConfirmationIntent(context, confirmation, targetVersion, sessionId)
                    if (state.mayShowInstallNotice(targetVersion, now) &&
                        showInstallConfirmation(context, guide)
                    ) state.installNoticePosted(targetVersion, now)
                }
                FullUpdateResultPolicy.Outcome.INSTALLED -> {
                    val activeRetained = state.retainedUpdate()
                    val newerPending = activeRetained != null && activeRetained.versionCode > targetVersion
                    if (!newerPending) {
                        FullUpdateNotice.cancel(context)
                    }
                    if (BackgroundInstallRefusalPolicy.shouldClearOnOutcome(classification)) {
                        state.clearBackgroundInstallRefusal()
                    }
                    if (sessionId == latestSession || latestSession < 0) state.clearConfirmationPrompted()
                    state.clearPending(targetVersion)
                    cleanupRetainedUpToVersion(context, targetVersion)
                }
                FullUpdateResultPolicy.Outcome.DECLINED -> {
                    state.clearConfirmationPrompted()
                    reporter = reportInstallOutcome(context, "failed", "install_denied")
                    Log.w(TAG, "update_install_declined")
                    UpdateDeclinedNotifier.reportDeclined(
                        context = context,
                        targetVersion = targetVersion,
                        reason = classification.reason ?: FullUpdateResultPolicy.REASON_ABORTED,
                    )
                }
                FullUpdateResultPolicy.Outcome.SYSTEM_FAILURE -> {
                    state.clearConfirmationPrompted()
                    reporter = reportInstallOutcome(context, "failed", "install_session")
                    val verifierRefused = classification.reason == FullUpdateResultPolicy.REASON_VERIFICATION_REFUSED
                    if (verifierRefused) {
                        Log.w(TAG, "update_install_verification_refused")
                        state.recordForegroundUpdate(targetVersion, FullUpdateState.FOREGROUND_VERIFICATION_REFUSED, sessionId)
                        FullUpdateNotice.cancel(context)
                        UpdateBlockedNotifier.reportBlocked(
                            context, targetVersion, FullUpdateResultPolicy.REASON_VERIFICATION_REFUSED,
                        )
                        reporter?.let { reportCapabilitiesAsync(it) }
                        return
                    }
                    Log.w(TAG, "update_install_failed")
                    if (BackgroundInstallRefusalPolicy.shouldRecordRefusal(
                            status = status,
                            confirmationShown = confirmationShown,
                            verificationRefused = verificationRefused,
                        )
                    ) {
                        val pairingKey = runCatching {
                            EntryPointAccessors.fromApplication(context.applicationContext, WorkerEntryPoint::class.java)
                                .agentSettings().enrollmentKeySync()
                        }.getOrNull()
                        state.recordBackgroundInstallRefusal(pairingKey, Build.FINGERPRINT, targetVersion, now)
                    }
                    if (BackgroundInstallRefusalPolicy.shouldPreserveVerificationRefused(
                            currentForegroundVersion = priorHandoff?.version,
                            currentForegroundAction = priorHandoff?.action,
                            targetVersion = targetVersion,
                        )
                    ) {
                        reporter?.let { reportCapabilitiesAsync(it) }
                        return
                    }
                    state.recordForegroundUpdate(targetVersion, FullUpdateState.FOREGROUND_RETRY, sessionId)
                    // #1704: MIUI/OEM blocked background installation before any prompt. Show a
                    // child install notification pointing at the retained verified APK (no
                    // re-download, never regressing behind a newer retained build) and alert the
                    // parent at once (at most once per target build).
                    val noticeTarget = RetainedUpdatePolicy.effectiveNoticeTargetVersion(
                        callbackTargetVersion = targetVersion,
                        currentRetained = state.retainedUpdate(),
                    )
                    val install = FullUpdateInstallActivity.createIntent(context, noticeTarget)
                    val noticeAvailable = FullUpdateNotice.isAvailable(context)
                    if (noticeAvailable && state.mayShowInstallNotice(noticeTarget, now) &&
                        FullUpdateNotice.show(
                            context = context,
                            action = install,
                            text = R.string.full_update_blocked_body,
                            titleRes = R.string.full_update_blocked_title,
                        )
                    ) state.installNoticePosted(noticeTarget, now)
                    UpdateBlockedNotifier.reportBlocked(
                        context = context,
                        targetVersion = targetVersion,
                        reason = if (noticeAvailable) FullUpdateResultPolicy.REASON_SYSTEM_BLOCKED
                            else FullUpdateResultPolicy.REASON_NOTIFICATIONS_BLOCKED,
                    )
                }
            }
            reporter?.let { reportCapabilitiesAsync(it) }
        }

        private fun reportInstallOutcome(context: Context, result: String, failureCode: String? = null): UsageReporter? {
            val state = FullUpdateState(context)
            val previous = state.updateReport()
            val entry = workerEntryPoint ?: EntryPointAccessors.fromApplication(context, WorkerEntryPoint::class.java)
            val useStagingTestChannel = BuildConfig.STAGING_UPDATE_ROUTING &&
                entry.agentSettings().usesStagingTestUpdateChannel()
            val channel = previous?.channel ?: FullUpdateConfig.channelForBuild(useStagingTestChannel) ?: return null
            val record = state.recordCheckResult(channel, System.currentTimeMillis(), result, failureCode)
            if (record != UpdateRecordResult.WRITTEN) return null
            val next = state.updateReport() ?: return null
            return if (UpdateReportPolicy.shouldReportImmediately(previous, next)) entry.usageReporter() else null
        }

        internal open fun rememberInstallConfirmation(
            context: Context,
            targetVersion: Long,
            sessionId: Int,
            confirmation: Intent,
        ) {
            FullUpdateInstallActivity.rememberConfirmation(context, targetVersion, sessionId, confirmation)
        }

        internal open fun cancelInstallConfirmation(context: Context, sessionId: Int) {
            FullUpdateInstallActivity.pendingConfirmation(context, sessionId)?.cancel()
        }

        internal open fun createInstallConfirmationIntent(
            context: Context,
            confirmation: Intent,
            targetVersion: Long,
            sessionId: Int,
        ): Intent = PlayProtectUpdateGuideActivity.createIntent(context, confirmation, targetVersion, sessionId)

        internal open fun showInstallConfirmation(context: Context, guide: Intent): Boolean =
            FullUpdateNotice.show(context, guide, R.string.full_update_install)

        private fun reportCapabilitiesAsync(reporter: UsageReporter) {
            val pending = goAsync()
            uploadScope.launch {
                try {
                    reporter.reportCapabilitiesIfChanged()
                } finally {
                    pending.finish()
                }
            }
        }
    }

    companion object {
        private const val TAG = "FullUpdater"
        private const val RESULT_ACTION = "com.osratech.child.full.UPDATE_SESSION_RESULT"
        private const val RETAINED_DIR_NAME = "pending-full-update"
        internal const val EXTRA_TARGET_VERSION = "com.osratech.child.full.EXTRA_TARGET_VERSION"
        private val uploadScope = CoroutineScope(SupervisorJob() + Dispatchers.IO)

        private fun sha256(bytes: ByteArray): ByteArray = MessageDigest.getInstance("SHA-256").digest(bytes)

        internal fun retainedDir(context: Context): File = File(context.filesDir, RETAINED_DIR_NAME)

        internal fun retainedApkFile(context: Context, metadata: RetainedUpdateMetadata): File =
            File(retainedDir(context), RetainedUpdatePolicy.archiveFileName(metadata.versionCode, metadata.sha256))

        private fun sha256Hex(file: File): String {
            val digest = MessageDigest.getInstance("SHA-256")
            file.inputStream().use { input ->
                val buffer = ByteArray(DEFAULT_BUFFER_SIZE)
                while (true) {
                    val read = input.read(buffer)
                    if (read < 0) break
                    digest.update(buffer, 0, read)
                }
            }
            return digest.digest().joinToString("") { "%02x".format(it) }
        }

        /**
         * #1704 / osra-security#145 / #1752: atomically publishes a verified APK to its immutable
         * target-and-digest filename without ever overwriting an existing destination in place.
         * - If an existing file already matches exact size and SHA-256, reuses it untouched.
         * - If a corrupt/mismatched file occupies the destination AND is unreferenced (not
         *   [activeRetained]), unlinks that stale file before atomically renaming the freshly
         *   verified temp file into place (#1752 note a).
         * - If the destination IS [activeRetained] or atomic rename fails, cleans up the temp file
         *   and fails closed (`false`) so any published archive stays intact.
         */
        internal fun publishVerifiedArchiveAtomically(
            dir: File,
            verifiedArchive: File,
            candidate: RetainedUpdateMetadata,
            activeRetained: RetainedUpdateMetadata? = null,
            rename: (File, File) -> Boolean = { src, dst -> src.renameTo(dst) },
        ): Boolean {
            if (!RetainedUpdatePolicy.isWellFormed(candidate)) return false
            if (!dir.exists() && !dir.mkdirs()) return false
            val dest = File(dir, RetainedUpdatePolicy.archiveFileName(candidate.versionCode, candidate.sha256))
            if (dest.isFile) {
                val exactMatch = dest.length() == candidate.size &&
                    runCatching { sha256Hex(dest).equals(candidate.sha256, ignoreCase = true) }
                        .getOrDefault(false)
                if (exactMatch) return true
                if (!RetainedUpdatePolicy.canReplaceUnreferencedCorruptDestination(activeRetained, candidate)) {
                    return false
                }
                if (!dest.delete()) return false
            }
            val tmp = File(dir, "tmp-${candidate.versionCode}-${System.nanoTime()}.apk")
            return try {
                verifiedArchive.inputStream().use { input ->
                    tmp.outputStream().use { output -> input.copyTo(output) }
                }
                rename(tmp, dest)
            } finally {
                if (tmp.exists()) tmp.delete()
            }
        }

        private fun retainVerifiedArchive(context: Context, verifiedArchive: File, manifest: FullUpdateManifest): Boolean =
            runCatching {
                val state = FullUpdateState(context)
                val candidate = RetainedUpdateMetadata(
                    versionCode = manifest.versionCode,
                    sha256 = manifest.sha256.lowercase(),
                    size = manifest.size,
                )
                val published = publishVerifiedArchiveAtomically(
                    dir = retainedDir(context),
                    verifiedArchive = verifiedArchive,
                    candidate = candidate,
                    activeRetained = state.retainedUpdate(),
                )
                if (!published) {
                    Log.w(TAG, "atomic retain failed for build=${candidate.versionCode}; preserving previous retained archive")
                    return@runCatching false
                }
                state.saveRetainedUpdateIfNewer(candidate)
            }.onFailure { err ->
                Log.w(TAG, "failed to retain verified update APK for foreground fallback", err)
            }.getOrDefault(false)

        /**
         * Pure directory cleanup helper (JVM-testable): removes only archives at or below
         * [upToVersion] while preserving any newer immutable archive and [activeIdentity] when newer.
         */
        internal fun pruneRetainedArchivesUpTo(
            dir: File,
            upToVersion: Long,
            activeIdentity: RetainedUpdateMetadata?,
        ): Int {
            val files = dir.listFiles() ?: return 0
            var deleted = 0
            for (file in files) {
                if (!file.isFile) continue
                if (RetainedUpdatePolicy.shouldDeleteArchiveOnCleanup(file.name, upToVersion, activeIdentity)) {
                    if (file.delete()) deleted += 1
                }
            }
            return deleted
        }

        /**
         * #1755: prunes orphaned `tmp-<version>-<nanos>.apk` leftovers left behind by a mid-copy
         * process kill once they are older than [RetainedUpdatePolicy.ORPHANED_TMP_MAX_AGE_MS],
         * sparing recent in-flight copies and all immutable retained archives.
         */
        internal fun pruneOrphanedTempFiles(
            dir: File,
            nowMs: Long = System.currentTimeMillis(),
        ): Int {
            val files = dir.listFiles() ?: return 0
            var deleted = 0
            for (file in files) {
                if (!file.isFile) continue
                if (RetainedUpdatePolicy.shouldPruneOrphanedTempFile(file.name, file.lastModified(), nowMs)) {
                    if (file.delete()) deleted += 1
                }
            }
            return deleted
        }

        internal fun cleanupRetainedUpToVersion(context: Context, upToVersion: Long) {
            val state = FullUpdateState(context)
            state.clearRetainedUpdateIfAtOrBelow(upToVersion)
            val remainingActive = state.retainedUpdate()
            val dir = retainedDir(context)
            // #1763 follow-up (Fable): isolate archive pruning and temp pruning so an exception in one
            // never skips the other on the same cleanup pass.
            runCatching { pruneRetainedArchivesUpTo(dir, upToVersion, remainingActive) }
            runCatching { pruneOrphanedTempFiles(dir) }
        }

        internal fun cleanupInstalledRetainedApk(context: Context, installedVersion: Long) {
            val state = FullUpdateState(context)
            val active = state.retainedUpdate()
            if (RetainedUpdatePolicy.shouldDeleteRetained(active, installedVersion)) {
                FullUpdateNotice.cancel(context)
                state.clearPending(installedVersion)
            }
            cleanupRetainedUpToVersion(context, installedVersion)
        }

        /**
         * #1704 / osra-security#145: resolves and re-verifies the immutable retained archive on
         * notification tap. A stale notification tap never deletes a newer build's valid archive:
         * it refreshes the notice to the newer build and verifies that immutable archive instead.
         * Any verification failure deletes only that specific archive file and clears the metadata
         * slot only if the slot still names that exact `(versionCode, sha256)`.
         */
        internal fun verifyRetainedApkForInstall(
            context: Context,
            expectedTargetVersion: Long,
            installedVersion: Long = com.familyshield.agent.BuildConfig.VERSION_CODE.toLong(),
        ): File? {
            val state = FullUpdateState(context)
            val resolution = RetainedUpdatePolicy.resolveForTap(
                current = state.retainedUpdate(),
                expectedTargetVersion = expectedTargetVersion,
                installedVersion = installedVersion,
            )
            if (resolution.clearObsoleteSlot) {
                cleanupRetainedUpToVersion(context, installedVersion)
            }
            val expected = resolution.archiveToVerify ?: return null
            if (resolution.action == RetainedUpdatePolicy.TapAction.REFRESH_NOTICE_FOR_NEWER) {
                val refreshed = FullUpdateInstallActivity.createIntent(context, expected.versionCode)
                FullUpdateNotice.show(
                    context = context,
                    action = refreshed,
                    text = R.string.full_update_blocked_body,
                    titleRes = R.string.full_update_blocked_title,
                )
            }
            return verifyRetainedArchive(context, expected, installedVersion)
        }

        private fun verifyRetainedArchive(
            context: Context,
            expected: RetainedUpdateMetadata,
            installedVersion: Long,
        ): File? {
            val state = FullUpdateState(context)
            val file = retainedApkFile(context, expected)
            if (!RetainedUpdatePolicy.canInstallRetained(
                    metadata = expected,
                    installedVersion = installedVersion,
                    expectedTargetVersion = expected.versionCode,
                    fileExists = file.isFile,
                    fileSize = if (file.isFile) file.length() else -1L,
                )
            ) {
                runCatching { file.delete() }
                state.clearRetainedUpdateIfMatches(expected)
                return null
            }
            if (!FullUpdateRetryPolicy.matchesRetainedBytes(file, expected)) {
                runCatching { file.delete() }
                state.clearRetainedUpdateIfMatches(expected)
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
                runCatching { file.delete() }
                state.clearRetainedUpdateIfMatches(expected)
                return null
            }
            @Suppress("DEPRECATION")
            val archiveVersion = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
                info.longVersionCode
            } else {
                info.versionCode.toLong()
            }
            if (archiveVersion != expected.versionCode || archiveVersion <= installedVersion) {
                runCatching { file.delete() }
                state.clearRetainedUpdateIfMatches(expected)
                return null
            }
            if (!trustsSignerForPackage(context, packages, info)) {
                runCatching { file.delete() }
                state.clearRetainedUpdateIfMatches(expected)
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
