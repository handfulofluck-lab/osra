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
    private val sendTimestamps = ArrayDeque<Long>()
    private val lastAlertAt = HashMap<String, Long>()
    private var flushJob: Job? = null
    private var flushDelayMs: Long = Long.MAX_VALUE
    private var consecutiveTransientFailures: Int = 0
    private var contextExpiryJob: Job? = null

    /** Overridable in JVM tests where WorkManager is not initialized. */
    internal var retryScheduler: (android.content.Context) -> Unit = { ctx ->
        runCatching { ScanFlushWorker.scheduleRetry(ctx) }
    }

    /** Overridable in JVM tests to assert retry cancellation on consent revocation / unpair. */
    internal var retryCanceller: (android.content.Context) -> Unit = { ctx ->
        runCatching { ScanFlushWorker.cancelRetry(ctx) }
    }

    /** Wall-clock source (overridable in JVM tests for deterministic freshness / cutoff checks). */
    internal var wallClock: () -> Long = System::currentTimeMillis

    /** Overridable suspension seam right after context upload dequeue and before transport handoff (JVM tests). */
    internal var beforeContextUploadDispatch: suspend () -> Unit = {}

    /** Overridable wrapper around [MessageContextBuffer.drainExpired] so JVM tests can exercise expiry-tail dispatch on the real timer. */
    internal var drainExpiredContext: (Long) -> List<MessageContextBuffer.ContextUpload> = { now ->
        contextBuffer.drainExpired(now)
    }

    /** Overridable hook right after expiry timer delay and before acquiring [contextLock] (JVM superseded-timer tests). */
    internal var beforeExpiryTimerLock: suspend () -> Unit = {}

    /** Overridable observer invoked when an async cleanup or enqueue coroutine launches (JVM completion-boundary tests). */
    internal var onCleanupJobLaunched: ((Job) -> Unit)? = null
    internal var onEnqueueJobLaunched: ((Job) -> Unit)? = null

    /** Immutable capture-time snapshot bound before any coroutine launch or mutex wait. */
    data class ObservationScope(
        val scanScope: String?,
        val pairingGeneration: String?,
        val consentEpoch: Long,
        val consentPaused: Boolean,
    )

    private var lastObservedScanScope: String? = null

    /** Captures an immutable local scope snapshot synchronously at observation time. */
    fun captureObservationScope(): ObservationScope = ObservationScope(
        scanScope = settings.scanScopeSync(),
        pairingGeneration = settings.pairingGenerationSync(),
        consentEpoch = consent.pauseEpoch(),
        consentPaused = consent.isPaused(),
    )

    /** #1305 item 7 (ADR-0053): strictly in-memory bounded 3-before / 3-after context buffer. */
    internal val contextBuffer = MessageContextBuffer()
    private val contextLock = Any()
    private val contextScopeGeneration = java.util.concurrent.atomic.AtomicLong(0L)

    private data class ContextDispatchOrigin(
        val contextGeneration: Long,
        val consentEpoch: Long,
        val pairingGeneration: String?,
        val pausedAtOrigin: Boolean,
    )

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
            val (uploads, origin) = synchronized(contextLock) {
                val snap = ContextDispatchOrigin(
                    contextGeneration = contextScopeGeneration.get(),
                    consentEpoch = consent.pauseEpoch(),
                    pairingGeneration = settings.pairingGenerationSync(),
                    pausedAtOrigin = consent.isPaused(),
                )
                val out = contextBuffer.recordLine(line)
                rescheduleContextExpiryLocked(line.observedAtElapsedMs)
                out to snap
            }
            if (uploads.isNotEmpty()) {
                scope.launch {
                    beforeContextUploadDispatch()
                    for (upload in uploads) {
                        if (!isContextOriginValid(origin, upload.pairingGeneration)) {
                            onAllContextInvalidated()
                            break
                        }
                        sendContextUpload(
                            upload = upload,
                            originPairingGeneration = origin.pairingGeneration,
                            isAuthorized = { isContextOriginValid(origin, upload.pairingGeneration) },
                        )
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
            val job = scope.launch {
                cleanupAfterScopeTransition()
            }
            onCleanupJobLaunched?.invoke(job)
        }
        consent.addListener { paused ->
            if (paused) {
                onAllContextInvalidated()
                val job = scope.launch {
                    cleanupAfterScopeTransition()
                }
                onCleanupJobLaunched?.invoke(job)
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
                    paired = settings.isPairedSync(),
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
    ) {
        if (text.isBlank()) return
        val observedScope = captureObservationScope()
        val job = scope.launch {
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
                observedScope = observedScope,
            )
        }
        onEnqueueJobLaunched?.invoke(job)
    }

    /**
     * #1435/#1800: suspending durable queue admission under [mutex]. Returns `true` only once the row
     * is durably inserted into Room or its occurrence was already admitted (including after a restart),
     * and `false` if rate-limited, scope-invalidated, or if the Room write failed so callers (such as
     * [com.familyshield.agent.comms.CommsLogger]) can hold their watermark and retry on the next harvest.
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
        isValid: () -> Boolean = { true },
        observedScope: ObservationScope = captureObservationScope(),
    ): Boolean {
        if (text.isBlank()) return true
        return mutex.withLock {
            if (observedScope.consentPaused || consent.isPaused()) return@withLock false
            if (consent.pauseEpoch() != observedScope.consentEpoch) return@withLock false
            if (settings.pairingGenerationSync() != observedScope.pairingGeneration) return@withLock false
            if (!isValid()) return@withLock false
            val activeScope = when (val read = settings.readScanScope()) {
                is AgentSettings.ScanScopeRead.Value -> read.scope
                is AgentSettings.ScanScopeRead.Unpaired -> {
                    clearPendingLocked(purgeAll = true)
                    return@withLock false
                }
                is AgentSettings.ScanScopeRead.ReadFailed -> return@withLock false
            }
            if (observedScope.scanScope != null && observedScope.scanScope != activeScope) return@withLock false
            if (settings.pairingGenerationSync() != observedScope.pairingGeneration) return@withLock false
            val persistedConsent = when (val c = settings.readPersistedConsent()) {
                is AgentSettings.PersistedConsentRead.Value -> c
                is AgentSettings.PersistedConsentRead.ReadFailed -> return@withLock false
            }
            if (persistedConsent.paused ||
                persistedConsent.pauseEpoch != observedScope.consentEpoch ||
                persistedConsent.pauseEpoch != consent.pauseEpoch()
            ) {
                return@withLock false
            }
            if (lastObservedScanScope != null && lastObservedScanScope != activeScope) {
                dedupe.clear()
            }
            lastObservedScanScope = activeScope
            if (!dedupe.canEnqueue(app, contact, text, nowMs, source, occurrenceId, userId = userId, scanScope = activeScope)) {
                return@withLock true
            }
            if (!withinRateLimit(sendTimestamps, nowMs, RATE_WINDOW_MS, MAX_SENDS_PER_MINUTE)) {
                return@withLock false // NOTE: over rate — caller keeps watermark and retries next round.
            }
            pruneLocked(nowMs)
            val entity = com.familyshield.agent.data.db.PendingScanEntity(
                app = app,
                contact = contact,
                text = text,
                source = source,
                createdAt = nowMs,
                contactUncertain = contactUncertain,
                secondCopy = userId > 0,
                direction = directionToScanWire(direction),
                scanScope = activeScope,
                consentEpoch = observedScope.consentEpoch,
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
            dedupe.record(app, contact, text, nowMs, source, occurrenceId, userId = userId, scanScope = activeScope)
            if (newlyInserted) {
                if (contextEnabled && insertedRowId != null && !occurrenceId.isNullOrBlank()) {
                    synchronized(contextLock) {
                        rememberOccurrenceLocked(insertedRowId, occurrenceId)
                    }
                }
                trimToCapacityLocked()
                val baseDelayMs = if (source == ScanQueuePolicy.SOURCE_SCREEN) {
                    OPEN_CHAT_FLUSH_DELAY_MS
                } else {
                    FLUSH_DELAY_MS
                }
                val targetDelayMs = ScanQueuePolicy.transientFlushDelayMs(baseDelayMs, consecutiveTransientFailures)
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
     * A row is deleted when the server answers `ok` (or an immediate-drop refusal), counted down via
     * `attempts + 1` only on permanent rejections (4xx other than 429 or per-item `ok: false`), and
     * retained without burning `attempts` on transient outages (network, 5xx, 429, mismatched reply)
     * until [ScanQueuePolicy.MAX_AGE_MS] expires. Consent revocation and unpair/re-pair always purge
     * queued rows immediately. When rows remain after a transient outage or partial backlog drain,
     * [ScanFlushWorker] is scheduled to follow up.
     */
    suspend fun flush() {
        val contextUploads = mutableListOf<MessageContextBuffer.ContextUpload>()
        var flushScopeCheck: (suspend () -> Boolean)? = null
        mutex.withLock {
            val callerJob = currentCoroutineContext()[Job]
            if (flushJob != null && flushJob !== callerJob) flushJob?.cancel()
            flushJob = null
            flushDelayMs = Long.MAX_VALUE
            if (consent.isPaused()) {
                clearPendingLocked(purgeAll = true)
                return@withLock
            }
            val activeScope = when (val read = settings.readScanScope()) {
                is AgentSettings.ScanScopeRead.Value -> read.scope
                is AgentSettings.ScanScopeRead.Unpaired -> {
                    clearPendingLocked(purgeAll = true)
                    return@withLock
                }
                is AgentSettings.ScanScopeRead.ReadFailed -> {
                    // Storage read failed: fail closed — send nothing and delete nothing.
                    return@withLock
                }
            }
            val childId = runCatching { settings.childId() }
                .onFailure { if (it is CancellationException) throw it }
                .getOrElse { return@withLock }
            val deviceId = runCatching { settings.deviceId() }
                .onFailure { if (it is CancellationException) throw it }
                .getOrElse { return@withLock }
            if (childId == null || deviceId == null) {
                clearPendingLocked(purgeAll = true)
                return@withLock
            }
            val persistedConsent = when (val c = settings.readPersistedConsent()) {
                is AgentSettings.PersistedConsentRead.Value -> c
                is AgentSettings.PersistedConsentRead.ReadFailed -> return@withLock
            }
            val startConsentEpoch = consent.pauseEpoch()
            if (persistedConsent.paused || persistedConsent.pauseEpoch != startConsentEpoch) {
                // Persisted consent does not match an active authorized state (delayed/failed write or
                // out-of-order completion): fail closed with zero transport dispatch.
                return@withLock
            }
            val startPairingGeneration = settings.pairingGenerationSync()
            val isAuthorizedScope: suspend () -> Boolean = {
                !consent.isPaused() &&
                    consent.pauseEpoch() == startConsentEpoch &&
                    settings.pairingGenerationSync() == startPairingGeneration &&
                    settings.childId() == childId &&
                    settings.deviceId() == deviceId &&
                    when (val s = settings.readScanScope()) {
                        is AgentSettings.ScanScopeRead.Value -> s.scope == activeScope
                        else -> false
                    } &&
                    when (val c = settings.readPersistedConsent()) {
                        is AgentSettings.PersistedConsentRead.Value -> !c.paused && c.pauseEpoch == startConsentEpoch
                        else -> false
                    }
            }
            flushScopeCheck = isAuthorizedScope
            if (lastObservedScanScope != null && lastObservedScanScope != activeScope) {
                dedupe.clear()
            }
            lastObservedScanScope = activeScope
            // Delete out-of-scope and pre-v9 migrated rows BEFORE selecting any batch; fail closed if cleanup throws.
            val scopePurge = runCatching { dao.purgeOutsideScope(activeScope, startConsentEpoch) }
            if (scopePurge.isFailure) {
                if (scopePurge.exceptionOrNull() is CancellationException) throw scopePurge.exceptionOrNull()!!
                return@withLock
            }
            val now = wallClock()
            val purgeCutoff = ScanQueuePolicy.purgeCutoffMs(
                nowMs = now,
                consentResumedAtMs = consent.resumedAtMs(),
            )
            val ttlPurge = runCatching { dao.purge(purgeCutoff, ScanQueuePolicy.MAX_ATTEMPTS) }
            if (ttlPurge.isFailure) {
                if (ttlPurge.exceptionOrNull() is CancellationException) throw ttlPurge.exceptionOrNull()!!
                return@withLock
            }
            // Scope selection itself, then verify each row's stamp in memory before dispatch.
            val rawBatch = runCatching { dao.oldestForScope(activeScope, startConsentEpoch, ScanQueuePolicy.BATCH_SIZE) }
                .onFailure { if (it is CancellationException) throw it }
                .getOrNull() ?: return@withLock
            val batch = rawBatch.filter { it.scanScope == activeScope && it.consentEpoch == startConsentEpoch }
            if (batch.isEmpty()) {
                consecutiveTransientFailures = 0
                return@withLock
            }
            if (!isAuthorizedScope()) {
                cleanInvalidatedScopeLocked(batch)
                return@withLock
            }
            // #490: one request per ITEMS_PER_REQUEST rows, not one per row; each row is settled by its
            // own answer, so one bad capture never drops the others. Revalidate consent/pairing scope
            // before every network request so an invalidated scope never begins another request.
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
                    )
                },
                post = { items ->
                    try {
                        api.postSocialScanBatch(SocialScanBatchDto(deviceId = deviceId, items = items)).results
                    } catch (e: retrofit2.HttpException) {
                        if (e.code() == com.familyshield.agent.data.ConsentPolicy.HTTP_PRECONDITION_REQUIRED &&
                            settings.pairingGenerationSync() == startPairingGeneration
                        ) {
                            consent.onPollStatus(e.code())
                        }
                        throw e
                    }
                },
                isPermanentRejection = { e ->
                    e is retrofit2.HttpException &&
                        e.code() in 400..499 &&
                        e.code() != 429 &&
                        e.code() != com.familyshield.agent.data.ConsentPolicy.HTTP_PRECONDITION_REQUIRED
                },
                isImmediateDropReason = { reason -> reason in IMMEDIATE_DROP_REASONS },
                isAuthorizationAborted = { e ->
                    e is retrofit2.HttpException &&
                        e.code() == com.familyshield.agent.data.ConsentPolicy.HTTP_PRECONDITION_REQUIRED
                },
                shouldContinue = isAuthorizedScope,
            ).send(batch)
            // If consent was withdrawn, consent epoch rotated, HTTP 428 arrived, or pairing changed
            // before/during send, purge invalidated rows/context and never schedule a retry for the old scope.
            if (outcome.abortedByScope || !isAuthorizedScope()) {
                contextUploads.clear()
                cleanInvalidatedScopeLocked(batch)
                return@withLock
            }
            val nowElapsed = elapsedClock()
            for ((row, result) in outcome.sentResults) {
                sendTimestamps.addLast(wallClock())
                val occurrenceId = synchronized(contextLock) {
                    pendingOccurrences.remove(row.id)
                }
                runCatching { dao.delete(row.id) }
                // #1435: CommsLogger.persist already runs unknown-contact alerting for SMS rows.
                if (row.app != CommsSmsScanPolicy.APP_KEY) {
                    row.contact?.let { maybeAlertUnknownContact(it, row.app, isAuthorizedScope) }
                }
                if (!isAuthorizedScope()) {
                    contextUploads.clear()
                    cleanInvalidatedScopeLocked(batch)
                    return@withLock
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
            if (!isAuthorizedScope()) {
                contextUploads.clear()
                cleanInvalidatedScopeLocked(batch)
                return@withLock
            }
            // osra-security#113 (#1435): server refused for good (monitoring switch off / invalid SMS source / 403) —
            // delete at once so no second send occurs.
            for (row in outcome.dropped) {
                synchronized(contextLock) {
                    pendingOccurrences.remove(row.id)
                }
                runCatching { dao.delete(row.id) }
            }
            // Permanent rejections only: count them down towards MAX_ATTEMPTS.
            // Transient failures (`outcome.failed`: network, 5xx, 429, mismatched reply) are retained
            // without incrementing `attempts` so outages within MAX_AGE_MS never purge queued captures.
            for (row in outcome.rejected) {
                synchronized(contextLock) {
                    pendingOccurrences.remove(row.id)
                }
                runCatching { dao.bumpAttempts(row.id) }
            }
            if (contextEnabled) {
                synchronized(contextLock) {
                    rescheduleContextExpiryLocked(nowElapsed)
                }
            }
            val networkFailure = outcome.failed.isNotEmpty()
            consecutiveTransientFailures = if (networkFailure) {
                (consecutiveTransientFailures + 1).coerceAtMost(10)
            } else {
                0
            }
            val remaining = runCatching { dao.count() }.getOrDefault(0)
            if (ScanQueuePolicy.shouldScheduleFollowUp(networkFailure, outcome.sent.size, remaining)) {
                retryScheduler(context)
            }
        }
        val scopeCheck = flushScopeCheck ?: return
        val flushPairingGen = settings.pairingGenerationSync()
        for (upload in contextUploads) {
            val uploadAuthorized: suspend () -> Boolean = {
                val liveGen = settings.pairingGenerationSync()
                scopeCheck() && (upload.pairingGeneration.isEmpty() || liveGen == null || liveGen == upload.pairingGeneration)
            }
            if (!uploadAuthorized()) {
                onAllContextInvalidated()
                break
            }
            sendContextUpload(
                upload = upload,
                originPairingGeneration = flushPairingGen,
                isAuthorized = uploadAuthorized,
            )
        }
    }

    /** Rows waiting to be sent (for the status screen and tests). */
    suspend fun pendingCount(): Int = runCatching { dao.count() }.getOrDefault(0)

    internal suspend fun cleanupAfterScopeTransition() {
        mutex.withLock {
            cleanupAfterScopeTransitionLocked()
        }
    }

    private suspend fun cleanupAfterScopeTransitionLocked() {
        if (consent.isPaused()) {
            clearPendingLocked(purgeAll = true)
            return
        }
        when (val liveScope = settings.readScanScope()) {
            is AgentSettings.ScanScopeRead.Unpaired -> clearPendingLocked(purgeAll = true)
            is AgentSettings.ScanScopeRead.ReadFailed -> {
                // Storage read failed: stop active flush/retries and clear transient memory, but delete nothing.
                resetInMemoryStateLocked()
            }
            is AgentSettings.ScanScopeRead.Value -> {
                // Already active under a live scope (e.g. delayed callback from a prior pairing/withdrawal):
                // purge ONLY out-of-scope rows so valid captures belonging to the new scope are preserved.
                resetInMemoryStateLocked()
                lastObservedScanScope = liveScope.scope
                runCatching { dao.purgeOutsideScope(liveScope.scope, consent.pauseEpoch()) }
                    .onFailure { if (it is CancellationException) throw it }
            }
        }
    }

    private suspend fun cleanInvalidatedScopeLocked(batch: List<com.familyshield.agent.data.db.PendingScanEntity>) {
        if (consent.isPaused()) {
            clearPendingLocked(purgeAll = true)
            return
        }
        when (val liveScope = settings.readScanScope()) {
            is AgentSettings.ScanScopeRead.Unpaired -> {
                clearPendingLocked(purgeAll = true)
            }
            is AgentSettings.ScanScopeRead.ReadFailed -> {
                resetInMemoryStateLocked()
            }
            is AgentSettings.ScanScopeRead.Value -> {
                resetInMemoryStateLocked()
                lastObservedScanScope = liveScope.scope
                runCatching { dao.purgeOutsideScope(liveScope.scope, consent.pauseEpoch()) }
                    .onFailure { if (it is CancellationException) throw it }
                for (row in batch) {
                    if (row.scanScope != liveScope.scope || row.consentEpoch != consent.pauseEpoch()) {
                        runCatching { dao.delete(row.id) }
                            .onFailure { if (it is CancellationException) throw it }
                    }
                }
            }
        }
    }

    private suspend fun resetInMemoryStateLocked() {
        val callerJob = currentCoroutineContext()[Job]
        if (flushJob != null && flushJob !== callerJob) flushJob?.cancel()
        flushJob = null
        flushDelayMs = Long.MAX_VALUE
        consecutiveTransientFailures = 0
        dedupe.clear()
        onAllContextInvalidated()
        retryCanceller(context)
    }

    private suspend fun clearPendingLocked(purgeAll: Boolean) {
        resetInMemoryStateLocked()
        if (purgeAll) {
            lastObservedScanScope = null
            runCatching { dao.purge(Long.MAX_VALUE, 0) }
                .onFailure { if (it is CancellationException) throw it }
        }
    }

    private suspend fun trimToCapacityLocked() {
        val total = runCatching { dao.count() }
            .onFailure { if (it is CancellationException) throw it }
            .getOrDefault(0)
        val overflow = total - ScanQueuePolicy.MAX_PENDING_ROWS
        if (overflow <= 0) return
        val evict = runCatching { dao.oldest(overflow) }
            .onFailure { if (it is CancellationException) throw it }
            .getOrDefault(emptyList())
        for (row in evict) {
            synchronized(contextLock) {
                pendingOccurrences.remove(row.id)
            }
            runCatching { dao.delete(row.id) }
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
        contextScopeGeneration.incrementAndGet()
        contextBuffer.onAllInvalidated()
        pendingOccurrences.clear()
        contextExpiryJob?.cancel()
        contextExpiryJob = null
    }

    private suspend fun isContextOriginValid(
        origin: ContextDispatchOrigin,
        uploadPairingGeneration: String,
    ): Boolean {
        if (origin.pausedAtOrigin || consent.isPaused()) return false
        if (contextScopeGeneration.get() != origin.contextGeneration) return false
        if (consent.pauseEpoch() != origin.consentEpoch) return false
        val livePairingGen = settings.pairingGenerationSync()
        if (livePairingGen != origin.pairingGeneration) return false
        if (uploadPairingGeneration.isNotEmpty() && livePairingGen != null && livePairingGen != uploadPairingGeneration) return false
        return settings.childId() != null && settings.deviceId() != null
    }

    private fun rescheduleContextExpiryLocked(nowElapsedMs: Long) {
        contextExpiryJob?.cancel()
        contextExpiryJob = null
        if (!contextEnabled) return
        val delayMs = contextBuffer.nextExpiryDelayMs(nowElapsedMs) ?: return
        contextExpiryJob = scope.launch {
            delay(delayMs)
            beforeExpiryTimerLock()
            val selfJob = currentCoroutineContext()[Job]
            val drainedResult = synchronized(contextLock) {
                if (contextExpiryJob !== selfJob) {
                    // Superseded by a replacement timer or invalidated while waking; leave replacement untouched.
                    null
                } else {
                    // Clear only this owning timer reference by identity before rescheduling so we neither
                    // cancel ourselves nor cancel a replacement timer.
                    contextExpiryJob = null
                    val snap = ContextDispatchOrigin(
                        contextGeneration = contextScopeGeneration.get(),
                        consentEpoch = consent.pauseEpoch(),
                        pairingGeneration = settings.pairingGenerationSync(),
                        pausedAtOrigin = consent.isPaused(),
                    )
                    val now = elapsedClock()
                    val drained = drainExpiredContext(now)
                    rescheduleContextExpiryLocked(now)
                    drained to snap
                }
            } ?: return@launch
            val (expired, origin) = drainedResult
            if (expired.isNotEmpty()) {
                beforeContextUploadDispatch()
                for (upload in expired) {
                    if (!isContextOriginValid(origin, upload.pairingGeneration)) {
                        onAllContextInvalidated()
                        break
                    }
                    sendContextUpload(
                        upload = upload,
                        originPairingGeneration = origin.pairingGeneration,
                        isAuthorized = { isContextOriginValid(origin, upload.pairingGeneration) },
                    )
                }
            }
        }
    }

    private suspend fun sendContextUpload(
        upload: MessageContextBuffer.ContextUpload,
        originPairingGeneration: String? = settings.pairingGenerationSync(),
        isAuthorized: suspend () -> Boolean = { !consent.isPaused() && settings.childId() != null && settings.deviceId() != null },
    ) {
        if (!contextEnabled || (upload.before.isEmpty() && upload.after.isEmpty())) return
        if (!isAuthorized()) {
            onAllContextInvalidated()
            return
        }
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
        }.onFailure { error ->
            if (error is retrofit2.HttpException && error.code() == com.familyshield.agent.data.ConsentPolicy.HTTP_PRECONDITION_REQUIRED) {
                if (settings.pairingGenerationSync() == originPairingGeneration) {
                    consent.onPollStatus(error.code())
                }
                onAllContextInvalidated()
            }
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
    private suspend fun maybeAlertUnknownContact(
        contact: String,
        app: String,
        isAuthorized: suspend () -> Boolean = { !consent.isPaused() && settings.childId() != null && settings.deviceId() != null },
    ) {
        if (!isAuthorized()) return
        val digits = contact.filter { it.isDigit() }
        if (digits.length < Allowlist.MIN_NUMBER_DIGITS) return // a name, not a number
        val allowlist = rules.contactAllowlist()
        if (!Allowlist.isUnknownContact(contact, allowlist)) return
        val now = System.currentTimeMillis()
        val last = lastAlertAt[digits]
        if (last != null && now - last < ALERT_THROTTLE_MS) return
        if (!isAuthorized()) return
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
        }.onFailure { error ->
            if (error is retrofit2.HttpException && error.code() == com.familyshield.agent.data.ConsentPolicy.HTTP_PRECONDITION_REQUIRED) {
                if (isAuthorized()) {
                    consent.onPollStatus(error.code())
                }
                onAllContextInvalidated()
            }
        }
    }

    private fun pruneLocked(nowMs: Long) {
        dedupe.prune(nowMs)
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
