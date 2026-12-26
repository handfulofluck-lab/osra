package com.familyshield.agent.social

import android.os.SystemClock
import com.familyshield.agent.BuildConfig
import com.familyshield.agent.comms.Allowlist
import com.familyshield.agent.comms.CommsSmsScanPolicy
import com.familyshield.agent.data.AgentSettings
import com.familyshield.agent.data.RuleRepository
import com.familyshield.agent.network.ApiService
import com.familyshield.agent.network.dto.AlertDto
import com.familyshield.agent.network.dto.SocialContextLineDto
import com.familyshield.agent.network.dto.SocialContextUploadDto
import com.familyshield.agent.network.dto.SocialScanBatchDto
import com.familyshield.agent.network.dto.SocialScanDto
import java.security.MessageDigest
import java.security.SecureRandom
import java.util.Base64
import javax.crypto.Mac
import javax.crypto.spec.SecretKeySpec
import javax.inject.Inject
import javax.inject.Singleton
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock

/**
 * Feature #2/#17 social scan queue: batches redacted captures for 3 s, dedupes repeated capture
 * occurrences and matching cross-source lines, caps the send rate at [MAX_SENDS_PER_MINUTE] and HMAC-POSTs the batch, six captures per request
 * (#490), to POST /v1/social/scan (the server runs the AI scan and raises alerts). On 200 nothing extra happens
 * here — flagged content surfaces as server-side alerts. A numeric contact (e.g. an unsaved
 * WhatsApp number) is also checked against the Feature #27 allowlist; an unknown number raises a
 * throttled unknown_contact alert (1 per hour per number, allowlist empty = disabled).
 *
 * #1305 item 7 (ADR-0053): exposes [stagedContextSink] ([StagedChatLineSink]) for Item 6's staged
 * conversation capture. Zero context ever rides on `POST /v1/social/scan`; context uploads ONLY via
 * `POST /v1/social/context` after an accepted concerning `contextReceipt` arrives and while staging
 * context is enabled.
 */
@Singleton
class SocialScanQueue @Inject constructor(
    private val api: ApiService,
    private val settings: AgentSettings,
    private val rules: RuleRepository,
    private val dao: com.familyshield.agent.data.db.PendingScanDao,
    @dagger.hilt.android.qualifiers.ApplicationContext private val context: android.content.Context,
    private val consent: com.familyshield.agent.data.ConsentState,
) {
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private val mutex = Mutex()
    private val dedupe = ScanDedupeTracker()

    /** The pairing and the count of pauses that [dedupe] belongs to (ADR-0073). */
    private var dedupeOwner: Pair<String, Long>? = null
    private val sendTimestamps = ArrayDeque<Long>()
    private val lastAlertAt = HashMap<String, Long>()
    private var flushJob: Job? = null
    private var flushDelayMs: Long = Long.MAX_VALUE
    private var contextExpiryJob: Job? = null

    /** #1305 item 7 (ADR-0053): strictly in-memory bounded 3-before / 3-after context buffer. */
    internal val contextBuffer = MessageContextBuffer()
    private val contextLock = Any()

    /** Staging-only switch (defaults to BuildConfig.SOCIAL_MESSAGE_CONTEXT_ENABLED = false in production). */
    @Volatile
    internal var contextEnabled: Boolean = BuildConfig.SOCIAL_MESSAGE_CONTEXT_ENABLED

    /** Monotonic elapsed clock (overridable in JVM tests where Android SystemClock is mocked). */
    internal var elapsedClock: () -> Long = {
        runCatching { SystemClock.elapsedRealtime() }.getOrElse { System.nanoTime() / 1_000_000L }
    }

    private val pendingOccurrences = LinkedHashMap<Long, String>()

    /**
     * #1305 item 6 -> item 7 handoff sink (`StagedChatLine.kt`, Codex `b3ad5ab1`).
     * Verified capture and [recordContextLine] call `onLine` for each admitted occurrence;
     * `onScopeInvalidated` handles opt-out, consent withdrawal, or re-pair. Recording runs
     * synchronously under [contextLock] so rapid burst lines from one accessibility event preserve
     * strict FIFO order; only network uploads run asynchronously on [scope].
     */
    internal val stagedContextSink: StagedChatLineSink = object : StagedChatLineSink {
        override fun onLine(line: StagedChatLine) {
            if (!contextEnabled) return
            val uploads = synchronized(contextLock) {
                val out = contextBuffer.recordLine(line)
                rescheduleContextExpiryLocked(line.observedAtElapsedMs)
                out
            }
            if (uploads.isNotEmpty()) {
                scope.launch {
                    for (upload in uploads) {
                        sendContextUpload(upload)
                    }
                }
            }
        }

        override fun onScopeInvalidated(scope: ConversationScope) {
            synchronized(contextLock) {
                contextBuffer.onScopeInvalidated(scope)
                rescheduleContextExpiryLocked(elapsedClock())
            }
        }
    }

    init {
        settings.addPairingListener { _, _ ->
            onAllContextInvalidated()
            scope.launch { reconcileLifecycle() }
        }
        consent.addListener { paused ->
            if (paused) {
                onAllContextInvalidated()
                scope.launch { clearForConsentWithdrawal() }
            }
        }
        rules.addRulesAppliedListener {
            synchronized(contextLock) {
                contextBuffer.retainOnlyPackages { pkg ->
                    val appKey = MonitoredApps.appKeyFor(pkg) ?: return@retainOnlyPackages false
                    rules.socialMonitoringEnabled(appKey)
                }
                rescheduleContextExpiryLocked(elapsedClock())
            }
        }
    }

    /** Immediately drops all in-memory context buffers and pending windows (consent withdrawal / re-pair). */
    fun onAllContextInvalidated() {
        synchronized(contextLock) {
            clearContextStateLocked()
        }
    }

    private val contextPseudonymKey = lazy(LazyThreadSafetyMode.SYNCHRONIZED) {
        ByteArray(32).also(SecureRandom()::nextBytes)
    }

    /** Best-effort staging context; no recorder failure may escape into the source's scan/alert path. */
    internal fun recordContextLine(
        appKey: String,
        appPackage: String,
        sourceIdentity: String?,
        verifiedChatKey: String?,
        direction: Direction,
        occurrenceId: String,
        redactedText: String,
        consentPaused: Boolean,
        observedAtElapsedMs: Long? = null,
        userId: Int = 0,
    ) {
        runCatching {
            if (!contextEnabled || appPackage.isBlank() || !rules.socialMonitoringEnabled(appKey)) return@runCatching
            if (!StagedCaptureGate.allows(
                    buildDebug = BuildConfig.DEBUG,
                    builtInBaseUrl = BuildConfig.API_BASE,
                    activeBaseUrl = settings.baseUrlSync(),
                    paired = settings.mayCollectSync(
                        consentCurrent = !consentPaused,
                        scopeStillCurrent = !settings.unlinkPendingSync(),
                    ),
                    consentPaused = consentPaused,
                )
            ) return@runCatching
            val generation = settings.pairingGenerationSync()?.takeIf { it.isNotBlank() } ?: return@runCatching
            val verifiedKey = verifiedChatKey?.takeIf { it.isNotBlank() }
            val source = sourceIdentity?.trim()?.takeIf { it.isNotEmpty() }
            if (verifiedKey == null && source == null) return@runCatching
            val scopeKey = verifiedKey ?: run {
                val mac = Mac.getInstance("HmacSHA256")
                mac.init(SecretKeySpec(contextPseudonymKey.value, "HmacSHA256"))
                val payload = buildString {
                    append("osra-context-v1")
                    append('\u0000')
                    append(generation)
                    append('\u0000')
                    append(appPackage)
                    if (userId != 0) {
                        append('\u0000')
                        append("u$userId")
                    }
                    append('\u0000')
                    append(source)
                }
                Base64.getUrlEncoder().withoutPadding().encodeToString(mac.doFinal(payload.toByteArray(Charsets.UTF_8)))
            }
            stagedContextSink.onLine(
                StagedChatLine(
                    scope = ConversationScope(generation, appPackage, scopeKey, profileUserId = userId),
                    occurrenceId = occurrenceId,
                    observedAtElapsedMs = observedAtElapsedMs ?: elapsedClock(),
                    direction = direction,
                    redactedText = redactedText,
                ),
            )
        }
    }

    /**
     * Queues one capture **durably** (plan 2.6: a Room row, so a kill, a reboot or an offline stretch
     * loses nothing) and flushes after [FLUSH_DELAY_MS] of quiet. Dedupe and the send-rate cap are
     * applied before the row is written. [source] is where the text came from (screen / notification);
     * [occurrenceId] distinguishes a genuinely new line from a redraw with the same text; null keeps
     * the legacy text-only same-source cooldown for callers without stable occurrence ids.
     * [admittedAtMs] is when the phone handled the copy, [nowMs] the time the row carries. They differ for a
     * notification, which carries the time it was posted. [arrivedAfterMs]: see [ScanDedupeTracker.canEnqueue].
     * [maybeReadSince]: see [ConversationCapturePolicy.Capture]; the server decides whether the line notifies (ADR-0096).
     */
    fun enqueue(
        app: String,
        contact: String?,
        text: String,
        nowMs: Long = System.currentTimeMillis(),
        source: String = ScanQueuePolicy.SOURCE_SCREEN,
        occurrenceId: String? = null,
        contactUncertain: Boolean = false,
        userId: Int = 0,
        direction: Direction? = null,
        admittedAtMs: Long = nowMs,
    ) {
        if (text.isBlank()) return
        scope.launch {
            enqueueDurable(
                app,
                contact,
                text,
                nowMs,
                source,
                occurrenceId,
                contactUncertain,
                userId = userId,
                direction = direction,
                admittedAtMs = admittedAtMs,
            )
        }
    }

    /**
     * #1435/#1800: suspending durable queue admission under [mutex]. Returns `true` only once the row
     * is durably inserted into Room or its occurrence was already admitted (including after a restart),
     * and `false` if rate-limited or if the Room write failed so callers (such as [com.familyshield.agent.comms.CommsLogger]) can
     * hold their watermark and retry on the next harvest.
     */
    suspend fun enqueueDurable(
        app: String,
        contact: String?,
        text: String,
        nowMs: Long = System.currentTimeMillis(),
        source: String = ScanQueuePolicy.SOURCE_SCREEN,
        occurrenceId: String? = null,
        contactUncertain: Boolean = false,
        markerTimestampMs: Long = nowMs,
        userId: Int = 0,
        direction: Direction? = null,
        admittedAtMs: Long = nowMs,
        arrivedAfterMs: Long? = null,
        maybeReadSince: Long? = null,
        isValid: () -> Boolean = { true },
    ): Boolean {
        if (text.isBlank()) return true
        return mutex.withLock {
            if (!isValid()) return@withLock false
            val decision = resolveDecisionLocked(app)
            if (decision.scanScopeDecision == com.familyshield.agent.setup.ScanScopeDecision.Unpaired || consent.isPaused()) {
                clearPendingLocked(purgeAll = true)
                return@withLock false
            }
            val activeCollectScope = decision.collectScope?.takeIf { it.isNotBlank() } ?: run {
                resetTransientQueueStateLocked()
                return@withLock false
            }
            // The queue may not have run during a pause or between two pairings, so nothing emptied the memory then.
            val owner = activeCollectScope to consent.pauseEpoch()
            if (dedupeOwner != owner) dedupe.clear()
            dedupeOwner = owner
            if (!dedupe.canEnqueue(app, contact, text, admittedAtMs, source, occurrenceId, userId, arrivedAfterMs)) return@withLock true
            if (!withinRateLimit(sendTimestamps, nowMs, RATE_WINDOW_MS, MAX_SENDS_PER_MINUTE)) {
                return@withLock false // NOTE: over rate — caller keeps watermark and retries next round.
            }
            pruneLocked(nowMs, admittedAtMs)
            val entity = com.familyshield.agent.data.db.PendingScanEntity(
                app = app,
                contact = contact,
                text = text,
                source = source,
                createdAt = nowMs,
                contactUncertain = contactUncertain,
                secondCopy = userId > 0,
                direction = directionToScanWire(direction),
                scanScope = activeCollectScope,
                maybeReadSince = maybeReadSince,
            )
            val insertionResult = runCatching {
                if (ScanQueuePolicy.hasDurableOccurrenceIdentity(source, occurrenceId)) {
                    val rowId = dao.insertOnce(occurrenceId = requireNotNull(occurrenceId), scan = entity, committedAtMs = markerTimestampMs)
                    if (rowId == null) false to null else true to rowId
                } else {
                    true to dao.insert(entity)
                }
            }
            if (insertionResult.isFailure) {
                if (insertionResult.exceptionOrNull() is CancellationException) throw insertionResult.exceptionOrNull()!!
                return@withLock false
            }
            val (newlyInserted, insertedRowId) = insertionResult.getOrDefault(false to null)
            dedupe.record(app, contact, text, admittedAtMs, source, occurrenceId, userId = userId)
            if (newlyInserted && decision.canSignAndUpload) {
                if (contextEnabled && insertedRowId != null && !occurrenceId.isNullOrBlank()) {
                    synchronized(contextLock) {
                        rememberOccurrenceLocked(insertedRowId, occurrenceId)
                    }
                }
                val targetDelayMs = if (source == ScanQueuePolicy.SOURCE_SCREEN) {
                    OPEN_CHAT_FLUSH_DELAY_MS
                } else {
                    FLUSH_DELAY_MS
                }
                if (flushJob == null || flushJob?.isActive != true || targetDelayMs < flushDelayMs) {
                    flushJob?.cancel()
                    flushDelayMs = targetDelayMs
                    flushJob = scope.launch { delay(targetDelayMs); flush() }
                }
            }
            true
        }
    }

    /**
     * Sends the oldest queued rows (serialized), [ScanQueuePolicy.ITEMS_PER_REQUEST] per request (#490).
     * Held states (S2/S3/Transition/Unclassified) pause delivery with no purge because of a hold;
     * existing retention expiry ([ScanQueuePolicy.MAX_AGE_MS] 48h / [ScanQueuePolicy.MAX_ATTEMPTS] 8 attempts)
     * continues running unchanged in [flush]. Only S0 confirmed unlink or consent withdrawal purges for
     * scope/consent, and only validated S1 cleans up prior/unstamped scopes.
     */
    suspend fun flush() {
        val contextUploads = mutableListOf<MessageContextBuffer.ContextUpload>()
        mutex.withLock {
            val callerJob = currentCoroutineContext()[Job]
            if (flushJob != null && flushJob !== callerJob) flushJob?.cancel()
            flushJob = null
            flushDelayMs = Long.MAX_VALUE
            val now = System.currentTimeMillis()
            runCatching { dao.purge(now - ScanQueuePolicy.MAX_AGE_MS, ScanQueuePolicy.MAX_ATTEMPTS) }
                .onFailure { if (it is CancellationException) throw it }

            val decision = resolveDecisionLocked(app = null)
            if (decision.scanScopeDecision == com.familyshield.agent.setup.ScanScopeDecision.Unpaired || consent.isPaused()) {
                clearPendingLocked(purgeAll = true)
                return@withLock
            }
            val valueScope = (decision.scanScopeDecision as? com.familyshield.agent.setup.ScanScopeDecision.Value)?.scope
            if (valueScope == null || !decision.canSignAndUpload) {
                // No purge because of a hold (S2/S3/transition/unclassified).
                // Existing 48h / 8-attempt retention expiry above remains unchanged.
                resetTransientQueueStateLocked()
                return@withLock
            }

            // Repeatable post-S1 validation cleanup (F4 / A16-A17 / Claude Row A unstamped rows).
            runCatching { dao.deleteOtherScopes(valueScope) }
                .onFailure { if (it is CancellationException) throw it }

            val batch = runCatching { dao.oldestForScope(valueScope, ScanQueuePolicy.BATCH_SIZE) }
                .onFailure { if (it is CancellationException) throw it }
                .getOrDefault(emptyList())
            if (batch.isEmpty()) return@withLock
            val childId = settings.childId()
            val deviceId = settings.deviceId()
            if (childId == null || deviceId == null ||
                com.familyshield.agent.setup.PairingClassifier.enrollmentScope(childId, deviceId) != valueScope
            ) {
                resetTransientQueueStateLocked()
                return@withLock
            }
            // #490: one request per ITEMS_PER_REQUEST rows, not one per row; each row is settled by its
            // own answer, so one bad capture never drops the others.
            val outcome = ScanBatchSender<com.familyshield.agent.data.db.PendingScanEntity>(
                toDto = { row ->
                    SocialScanDto(
                        childId = childId,
                        deviceId = deviceId,
                        app = row.app,
                        contact = row.contact,
                        text = row.text,
                        source = row.source,
                        contactUncertain = row.contactUncertain,
                        secondCopy = if (row.secondCopy) true else null,
                        direction = row.direction,
                        maybeReadSince = row.maybeReadSince,
                    )
                },
                post = { items -> api.postSocialScanBatch(SocialScanBatchDto(deviceId = deviceId, items = items)).results },
                isPermanentRejection = { e -> e is retrofit2.HttpException && e.code() in 400..499 && e.code() != 429 },
                isImmediateDropReason = { reason -> reason in IMMEDIATE_DROP_REASONS },
            ).send(batch)
            val nowElapsed = elapsedClock()
            for ((row, result) in outcome.sentResults) {
                sendTimestamps.addLast(System.currentTimeMillis())
                val occurrenceId = synchronized(contextLock) {
                    pendingOccurrences.remove(row.id)
                }
                runCatching { dao.delete(row.id) }
                // #1435: CommsLogger.persist already runs unknown-contact alerting for SMS rows.
                if (row.app != CommsSmsScanPolicy.APP_KEY) {
                    row.contact?.let { maybeAlertUnknownContact(it, row.app) }
                }
                // Item 7 trigger (Codex 7254047937): `ok` alone is NEVER permission to send context.
                // Context uploads ONLY with an opaque server receipt issued for a concerning verdict.
                if (contextEnabled && result.flagged && !result.contextReceipt.isNullOrBlank() && occurrenceId != null) {
                    val upload = synchronized(contextLock) {
                        contextBuffer.onConcerningReceipt(
                            occurrenceId = occurrenceId,
                            receipt = result.contextReceipt,
                            nowElapsedMs = nowElapsed,
                        )
                    }
                    if (upload != null) contextUploads += upload
                }
            }
            // osra-security#113 (#1435): server refused for good (monitoring switch off / invalid SMS source / 403) —
            // delete at once so no second send occurs.
            for (row in outcome.dropped) {
                synchronized(contextLock) {
                    pendingOccurrences.remove(row.id)
                }
                runCatching { dao.delete(row.id) }
            }
            // The server will never take these: count them down to the drop.
            for (row in outcome.rejected) {
                synchronized(contextLock) {
                    pendingOccurrences.remove(row.id)
                }
                runCatching { dao.bumpAttempts(row.id) }
            }
            for (row in outcome.failed) runCatching { dao.bumpAttempts(row.id) }
            if (contextEnabled) {
                synchronized(contextLock) {
                    rescheduleContextExpiryLocked(nowElapsed)
                }
            }
            val networkFailure = outcome.failed.isNotEmpty()
            val remaining = runCatching { dao.count() }.getOrDefault(0)
            if (ScanQueuePolicy.retryLater(networkFailure, remaining)) ScanFlushWorker.scheduleRetry(context)
        }
        for (upload in contextUploads) {
            sendContextUpload(upload)
        }
    }

    /** Rows waiting to be sent (non-destructive; never purges on hold states). */
    suspend fun pendingCount(): Int = runCatching { dao.count() }.getOrDefault(0)

    /**
     * Entry point 3: aligns durable queue lifecycle with verified pairing state.
     * Purges ALL only on confirmed S0 (`Unpaired`), purges foreign/unstamped scopes only on
     * verified S1 (`Value`), and leaves held rows completely intact on S2/S3/Transition/Unclassified.
     */
    suspend fun reconcileLifecycle(): com.familyshield.agent.setup.ScanScopeDecision = mutex.withLock {
        val decision = resolveDecisionLocked(app = null)
        when (val scopeDecision = decision.scanScopeDecision) {
            com.familyshield.agent.setup.ScanScopeDecision.Unpaired -> {
                clearPendingLocked(purgeAll = true)
            }
            is com.familyshield.agent.setup.ScanScopeDecision.Value -> {
                if (consent.isPaused()) {
                    clearPendingLocked(purgeAll = true)
                } else {
                    runCatching { dao.deleteOtherScopes(scopeDecision.scope) }
                }
            }
            com.familyshield.agent.setup.ScanScopeDecision.HoldUnclassified,
            com.familyshield.agent.setup.ScanScopeDecision.HoldUnavailable,
            com.familyshield.agent.setup.ScanScopeDecision.HoldPairingRequired,
            com.familyshield.agent.setup.ScanScopeDecision.HoldTransition -> {
                resetTransientQueueStateLocked()
            }
        }
        decision.scanScopeDecision
    }

    /** Entry point 4: scope-aware count query (never purges on hold states). */
    suspend fun pendingCountForCurrentScope(): Int = mutex.withLock {
        val decision = resolveDecisionLocked(app = null)
        when (val scopeDecision = decision.scanScopeDecision) {
            com.familyshield.agent.setup.ScanScopeDecision.Unpaired -> {
                clearPendingLocked(purgeAll = true)
                0
            }
            is com.familyshield.agent.setup.ScanScopeDecision.Value ->
                runCatching { dao.countForScope(scopeDecision.scope) }.getOrDefault(0)
            com.familyshield.agent.setup.ScanScopeDecision.HoldUnclassified,
            com.familyshield.agent.setup.ScanScopeDecision.HoldUnavailable,
            com.familyshield.agent.setup.ScanScopeDecision.HoldPairingRequired,
            com.familyshield.agent.setup.ScanScopeDecision.HoldTransition -> {
                resetTransientQueueStateLocked()
                runCatching { dao.count() }.getOrDefault(0)
            }
        }
    }

    /** A20: deletes all queued rows when parent withdraws consent. */
    suspend fun clearForConsentWithdrawal() {
        mutex.withLock {
            if (consent.isPaused()) {
                clearPendingLocked(purgeAll = true)
            }
        }
    }

    /** A20: deletes queued rows for an app whose monitoring was explicitly turned off. */
    suspend fun clearForMonitoringDisabled(app: String) {
        mutex.withLock {
            if (!rules.socialMonitoringEnabled(app)) {
                runCatching { dao.deleteForApp(app) }
            }
        }
    }

    private suspend fun resolveDecisionLocked(app: String?): com.familyshield.agent.setup.PairingDecision {
        val consentOk = !consent.isPaused()
        val scopeOk = !settings.unlinkPendingSync() && (app == null || rules.socialMonitoringEnabled(app))
        return runCatching {
            settings.classifyPairingState(consentCurrent = consentOk, scopeStillCurrent = scopeOk)
        }.getOrNull() ?: com.familyshield.agent.setup.PairingClassifier.classify(
            com.familyshield.agent.setup.PairingSnapshot(
                initialized = false,
                settingsReadable = false,
                secureReadable = false,
            ),
        )
    }

    private fun resetTransientQueueStateLocked() {
        flushJob?.cancel()
        flushJob = null
        flushDelayMs = Long.MAX_VALUE
        dedupe.clear()
        if (contextEnabled) synchronized(contextLock) { clearContextStateLocked() }
    }

    private suspend fun clearPendingLocked(purgeAll: Boolean) {
        resetTransientQueueStateLocked()
        if (purgeAll) {
            runCatching { dao.deleteAll() }
                .onFailure { if (it is CancellationException) throw it }
        }
    }

    private fun rememberOccurrenceLocked(rowId: Long, occurrenceId: String) {
        pendingOccurrences.remove(rowId)
        pendingOccurrences[rowId] = occurrenceId
        while (pendingOccurrences.size > MAX_PENDING_OCCURRENCES) {
            val oldest = pendingOccurrences.keys.firstOrNull() ?: break
            pendingOccurrences.remove(oldest)
        }
    }

    private fun clearContextStateLocked() {
        contextBuffer.onAllInvalidated()
        pendingOccurrences.clear()
        contextExpiryJob?.cancel()
        contextExpiryJob = null
    }

    private fun rescheduleContextExpiryLocked(nowElapsedMs: Long) {
        contextExpiryJob?.cancel()
        contextExpiryJob = null
        if (!contextEnabled) return
        val delayMs = contextBuffer.nextExpiryDelayMs(nowElapsedMs) ?: return
        contextExpiryJob = scope.launch {
            delay(delayMs)
            val expired = synchronized(contextLock) {
                val now = elapsedClock()
                val drained = contextBuffer.drainExpired(now)
                rescheduleContextExpiryLocked(now)
                drained
            }
            for (upload in expired) {
                sendContextUpload(upload)
            }
        }
    }

    private suspend fun sendContextUpload(upload: MessageContextBuffer.ContextUpload) {
        if (!contextEnabled || (upload.before.isEmpty() && upload.after.isEmpty())) return
        val deviceId = settings.deviceId() ?: return
        runCatching {
            api.postSocialContext(
                SocialContextUploadDto(
                    deviceId = deviceId,
                    receipt = upload.receipt,
                    before = upload.before.takeIf { it.isNotEmpty() }?.map { it.toDto() },
                    after = upload.after.takeIf { it.isNotEmpty() }?.map { it.toDto() },
                ),
            )
        }
    }

    private fun MessageContextBuffer.ContextLine.toDto(): SocialContextLineDto =
        SocialContextLineDto(
            text = text,
            direction = when (direction) {
                Direction.INBOUND -> "inbound"
                Direction.OUTBOUND -> "outbound"
                Direction.UNKNOWN -> "unknown"
            },
        )

    /** Raises at most one unknown_contact alert per hour for a numeric contact not in the allowlist. */
    private suspend fun maybeAlertUnknownContact(contact: String, app: String) {
        val digits = contact.filter { it.isDigit() }
        if (digits.length < Allowlist.MIN_NUMBER_DIGITS) return // a name, not a number
        val allowlist = rules.contactAllowlist()
        if (!Allowlist.isUnknownContact(contact, allowlist)) return
        val now = System.currentTimeMillis()
        val last = lastAlertAt[digits]
        if (last != null && now - last < ALERT_THROTTLE_MS) return
        lastAlertAt[digits] = now
        val childId = settings.childId() ?: return
        runCatching {
            api.postInternalAlert(
                AlertDto(
                    childId = childId,
                    deviceId = settings.deviceId(),
                    severity = "info",
                    category = "unknown_contact",
                    title = "Unknown contact",
                    body = "Child contacted/received from $digits via $app",
                    metadata = mapOf("contact" to digits),
                ),
            )
        }
    }

    private fun pruneLocked(nowMs: Long, admittedAtMs: Long) {
        dedupe.prune(admittedAtMs)
        while (sendTimestamps.isNotEmpty() && nowMs - sendTimestamps.first() > RATE_WINDOW_MS) {
            sendTimestamps.removeFirst()
        }
    }

    companion object {
        /** osra-security#113 (#1435): batch item refusal reasons that delete the queued row immediately. */
        val IMMEDIATE_DROP_REASONS: Set<String> = setOf("social_monitoring_disabled", "invalid_sms_source")

        /** Quiet period before a notification/background batch is flushed. */
        const val FLUSH_DELAY_MS: Long = 3000L

        /** #1453: shorter flush delay for open-chat screen lines so parent alerts do not lag behind live chats. */
        const val OPEN_CHAT_FLUSH_DELAY_MS: Long = 500L

        /** A hash is considered a duplicate within this window. */
        const val DEDUPE_WINDOW_MS: Long = 10 * 60_000L

        /** Send-rate cap window. */
        const val RATE_WINDOW_MS: Long = 60_000L

        /** Max POST /v1/social/scan calls per [RATE_WINDOW_MS]. */
        const val MAX_SENDS_PER_MINUTE: Int = 30

        /** Min delay between unknown_contact alerts for the same number. */
        const val ALERT_THROTTLE_MS: Long = 60 * 60_000L

        /** Max in-memory occurrence mappings held between enqueue and batch flush. */
        private const val MAX_PENDING_OCCURRENCES: Int = 128

        /** #1708: wire encoding for `POST /v1/social/scan` (`"inbound"` | `"outbound"` | `null` when unknown). */
        fun directionToScanWire(direction: Direction?): String? = when (direction) {
            Direction.INBOUND -> "inbound"
            Direction.OUTBOUND -> "outbound"
            Direction.UNKNOWN, null -> null
        }

        /** Content hash used for dedupe (SHA-256, first 16 hex chars — collisions only drop a scan). */
        fun dedupeHash(app: String, contact: String?, text: String, userId: Int = 0): String {
            val profileSuffix = if (userId == 0) "" else "\u0000u$userId"
            val digest = MessageDigest.getInstance("SHA-256")
                .digest("$app\u0000${contact ?: ""}\u0000$text$profileSuffix".toByteArray(Charsets.UTF_8))
            val sb = StringBuilder(16)
            for (i in 0 until 8) sb.append(String.format("%02x", digest[i]))
            return sb.toString()
        }

        /**
         * Pure rate-limit check: true when fewer than [max] of [timestamps] (ascending, millis)
         * fall within ([nowMs] - [windowMs], [nowMs]].
         */
        fun withinRateLimit(timestamps: List<Long>, nowMs: Long, windowMs: Long, max: Int): Boolean {
            val cutoff = nowMs - windowMs
            return timestamps.count { it > cutoff } < max
        }
    }
}
