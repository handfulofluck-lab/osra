package com.familyshield.agent.social

import android.content.Context
import android.os.SystemClock
import android.util.Log
import com.familyshield.agent.BuildConfig
import com.familyshield.agent.comms.Allowlist
import com.familyshield.agent.comms.CommsSmsScanPolicy
import com.familyshield.agent.data.AgentSettings
import com.familyshield.agent.data.ProtectionEnd
import com.familyshield.agent.data.RuleRepository
import com.familyshield.agent.data.WaitingClock
import com.familyshield.agent.data.WaitingData
import com.familyshield.agent.network.ApiService
import com.familyshield.agent.network.dto.AlertDto
import com.familyshield.agent.network.dto.RuleSetDto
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
import kotlinx.coroutines.cancelAndJoin
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.delay
import kotlinx.coroutines.job
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock

/**
 * Feature #2/#17 social scan queue: batches redacted captures for 3 s, dedupes repeated capture
 * occurrences and matching cross-source lines, and HMAC-POSTs the batch, six captures per request (#490), to
 * POST /v1/social/scan (the server runs the AI scan and raises alerts). Every line is stored first;
 * the sending has a pace of about [MAX_SENDS_PER_MINUTE] new lines a minute, and a started batch goes out whole. On 200
 * nothing extra happens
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
    private val switchOffMarks: SwitchOffMarks = SwitchOffMarks(null, System::currentTimeMillis),
) {
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private val mutex = Mutex()
    private val dedupe = ScanDedupeTracker()

    /** The pairing and the count of pauses that [dedupe] belongs to (ADR-0073). */
    private var dedupeOwner: Pair<String, Long>? = null

    /** When new lines were sent, on the running clock: setting the phone's time must not stop the sending. */
    private val sendTimestamps = ArrayDeque<Long>()

    /** [enqueue] has no caller that waits, so its lines queue up here one by one and are stored in the order they came. */
    private val storeInOrder = Dispatchers.IO.limitedParallelism(1)
    private val lastAlertAt = HashMap<String, Long>()
    private var droppedForRoom = 0
    private var flushJob: Job? = null
    private var flushDelayMs: Long = Long.MAX_VALUE
    private var contextExpiryJob: Job? = null
    private val retry by lazy {
        ScanRetryState(runCatching { context.getSharedPreferences(ScanRetryState.STORE_NAME, Context.MODE_PRIVATE) }.getOrNull())
    }
    private val reconnect = ScanReconnect(context)

    /** #1900: set the moment protection or the pairing ends; every waiting row is deleted before anything else happens. */
    @Volatile
    private var deleteWaiting = false

    /** On the [WaitingClock]: whatever was read up to here belongs to the time before protection or the pairing last ended. */
    @Volatile
    private var endedAtMs = Long.MIN_VALUE

    /** The highest value [readMoment] has given out, for whatever app. Guarded by [readLock]. */
    private var newestReadMs = Long.MIN_VALUE
    private val readLock = Any()

    /** Test seams: the WorkManager retry and the "online again" watch need a real Android context. */
    internal var retryScheduler: () -> Unit = { ScanFlushWorker.scheduleRetry(context) }
    internal var reconnectWatcher: (onReconnect: () -> Unit) -> Unit = reconnect::watch

    /** Test seam: ends this queue as the end of the app does, so nothing of it touches a database that a test closes. */
    internal suspend fun shutDown() = scope.coroutineContext.job.cancelAndJoin()

    /** #1305 item 7 (ADR-0053): strictly in-memory bounded 3-before / 3-after context buffer. */
    internal val contextBuffer = MessageContextBuffer()
    private val contextLock = Any()

    /** The settings period the lines in [contextBuffer] belong to. */
    private var contextPeriod: String? = null
    /** Moves on whenever all context is cleared, so a line that was read before is not added after it. */
    private var contextEpoch = 0L
    private var lastNotificationJob: Job? = null

    /** Staging-only switch (defaults to BuildConfig.SOCIAL_MESSAGE_CONTEXT_ENABLED = false in production). */
    @Volatile
    internal var contextEnabled: Boolean = BuildConfig.SOCIAL_MESSAGE_CONTEXT_ENABLED

    /** Monotonic elapsed clock (overridable in JVM tests where Android SystemClock is mocked). */
    internal var elapsedClock: () -> Long = {
        runCatching { SystemClock.elapsedRealtime() }.getOrElse { System.nanoTime() / 1_000_000L }
    }

    /** ADR-0094: how old a row is, whatever the phone's date says (overridable where Android is mocked). */
    internal var waitingClock: () -> Long = {
        runCatching { WaitingClock.get(context).now() }.getOrElse { System.currentTimeMillis() }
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
            val (period, uploads) = synchronized(contextLock) {
                val period = keepContextOfOnePeriodLocked()
                val out = contextBuffer.recordLine(line)
                rescheduleContextExpiryLocked(line.observedAtElapsedMs)
                period to out
            }
            if (uploads.isNotEmpty()) {
                scope.launch {
                    for (upload in uploads) {
                        sendContextUpload(upload, period)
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
        scope.launch { runCatching { dao.apps().forEach { app -> dao.newestOf(app)?.let { switchOffMarks.stored(app, it) } } } }
        settings.addPairingListener { _, _ ->
            onAllContextInvalidated()
            deleteWaitingRows()
        }
        consent.addListener { paused ->
            // A pause alone deletes nothing: only the server's word "final" does, see the end listener.
            if (paused) onAllContextInvalidated() else sendWithoutOwnWait()
        }
        consent.addEndListener { kind ->
            if (kind == ProtectionEnd.Kind.FINAL) deleteWaitingRows()
        }
        // Learned before a restart, and perhaps not finished then.
        if (consent.removalReleased()) deleteWaitingRows()
        rules.addRulesAppliedListener {
            if (!consent.isPaused()) {
                scope.launch { flush() }
            }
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

    /**
     * #1900: lines from before protection ended for good (consent withdrawn, or monitoring ended for this child), or
     * from another pairing, are never sent. An outage no longer uses rows up, so they have to go here. During any
     * other pause, also one without a known reason, they stay: nothing is sent or stored, and the seven days go on.
     *
     * The flag is set first: a flush or a new line that takes the lock before the launched job does the deleting
     * itself, and a flush under way stops before its next request. It lives in memory only. After a restart the
     * stored end of protection does the same, and lines of an earlier pairing are told by their own scope.
     */
    private fun deleteWaitingRows() {
        // Not the clock alone: a value that was given out can be ahead of it.
        synchronized(readLock) { endedAtMs = maxOf(waitingClock(), newestReadMs, endedAtMs) }
        deleteWaiting = true
        scope.launch { mutex.withLock { deleteWaitingLocked() } }
    }

    /** Returns false while old rows may still be there (the delete failed); nothing is sent or stored until it works. */
    private suspend fun deleteWaitingLocked(): Boolean {
        if (!deleteWaiting && !consent.removalReleased()) return true
        resetTransientQueueStateLocked()
        deleteWaiting = false // before the delete: an event during it sets the flag again
        val marks = switchOffMarks.toDelete()
        val deleted = runCatching { dao.deleteAll() }
        if (deleted.isFailure) {
            deleteWaiting = true
            deleted.exceptionOrNull()?.let { if (it is CancellationException) throw it }
            return false
        }
        retry.reset()
        switchOffMarks.deleted(marks)
        return true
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

    /** ADR-0094: the value on the [WaitingClock] for a line of [app] that is read now; behind the last time the app was switched off and behind the last end. */
    fun readMoment(app: String): Long = synchronized(readLock) {
        switchOffMarks.readMoment(app, maxOf(waitingClock(), endedAtMs + 1)).also { newestReadMs = maxOf(newestReadMs, it) }
    }

    /** The settings period and the plan number a line belongs to: those of the moment it was read (ADR-0099). */
    data class ReadUnder(val consentPeriod: String?, val planVersion: Int?)

    /** For a line that is read now. A line can wait here for a long upload, and a pause can come and go meanwhile. */
    fun readUnder() = ReadUnder(settings.consentPeriodSync(), settings.planVersionSync())

    /**
     * Queues one capture **durably** (plan 2.6: a Room row, so a kill, a reboot or an offline stretch
     * loses nothing) and flushes after [FLUSH_DELAY_MS] of quiet. Dedupe is applied before the row is written, the
     * pace only when it is sent. [source] is where the text came from (screen / notification);
     * [occurrenceId] distinguishes a genuinely new line from a redraw with the same text; null keeps
     * the legacy text-only same-source cooldown for callers without stable occurrence ids.
     * [readAtMs] is the [readMoment], for the age (ADR-0094), and null means now. [admittedAtMs] is the phone's date when
     * it handled the copy, for the dedupe. [nowMs] differs from it for a notification: there it is the time it was posted.
     * [arrivedAfterMs]: see [ScanDedupeTracker.canEnqueue].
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
        senderIsService: Boolean? = null,
        admittedAtMs: Long = nowMs,
        readAtMs: Long? = null,
    ) {
        if (text.isBlank()) return
        val readAt = readAtMs ?: readMoment(app)
        val under = readUnder()
        scope.launch(storeInOrder) {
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
                senderIsService = senderIsService,
                admittedAtMs = admittedAtMs,
                readAtMs = readAt,
                readUnder = under,
            )
        }
    }

    /** One new line of a notification; [redactedText] is what may be kept in memory as context. */
    internal class NotificationLine(
        val app: String,
        val appPackage: String,
        val contact: String?,
        val text: String,
        val redactedText: String,
        val atMs: Long,
        val occurrenceId: String,
        val sourceIdentity: String,
        val continuesTracked: Boolean = false,
        val userId: Int = 0,
        val direction: Direction = Direction.UNKNOWN,
    )

    /**
     * Queues the new lines of one notification update. A line becomes context only after the store confirmed that
     * it is new, so a notification that is read again after a restart adds neither a scan nor context. Updates are
     * handled one after the other: a later one must find the marks of an earlier one.
     */
    internal fun enqueueNotification(lines: List<NotificationLine>, isConsentPaused: () -> Boolean): Job {
        val batch = NotificationLineBatch(
            occurrenceIds = lines.map { it.occurrenceId },
            continued = lines.filter { it.continuesTracked }.mapTo(HashSet()) { it.occurrenceId },
        )
        val observedAtElapsedMs = elapsedClock()
        val admittedAtMs = System.currentTimeMillis()
        val readAt = lines.map { it.app }.distinct().associateWith(::readMoment)
        val under = readUnder()
        return synchronized(contextLock) {
            keepContextOfOnePeriodLocked() // first: a new period clears the context, which moves the epoch on
            val observedEpoch = contextEpoch
            val previous = lastNotificationJob
            scope.launch(storeInOrder) {
                previous?.join()
                for (line in lines) {
                    enqueueDurable(
                        app = line.app,
                        contact = line.contact,
                        text = line.text,
                        nowMs = line.atMs,
                        source = ScanQueuePolicy.SOURCE_NOTIFICATION,
                        occurrenceId = line.occurrenceId,
                        contactUncertain = true,
                        userId = line.userId,
                        direction = line.direction,
                        admittedAtMs = admittedAtMs,
                        readAtMs = readAt.getValue(line.app),
                        readUnder = under,
                        notificationBatch = batch,
                        onNewContextLine = { occurrenceId ->
                            synchronized(contextLock) {
                                if (contextEpoch == observedEpoch) {
                                    recordContextLine(
                                        appKey = line.app,
                                        appPackage = line.appPackage,
                                        sourceIdentity = line.sourceIdentity,
                                        verifiedChatKey = null,
                                        direction = line.direction,
                                        occurrenceId = occurrenceId,
                                        redactedText = line.redactedText,
                                        consentPaused = isConsentPaused(),
                                        observedAtElapsedMs = observedAtElapsedMs,
                                        userId = line.userId,
                                    )
                                }
                            }
                        },
                    )
                }
            }.also { lastNotificationJob = it }
        }
    }

    /**
     * #1435/#1800: suspending durable queue admission under [mutex]. Returns `true` only once the row
     * is durably inserted into Room or its occurrence was already admitted (including after a restart),
     * and `false` during a pause or if the Room write failed so callers (such as [com.familyshield.agent.comms.CommsLogger]) can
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
        senderIsService: Boolean? = null,
        admittedAtMs: Long = nowMs,
        arrivedAfterMs: Long? = null,
        isValid: () -> Boolean = { true },
        readAtMs: Long? = null,
        readUnder: ReadUnder? = null,
        notificationBatch: NotificationLineBatch? = null,
        onNewContextLine: ((occurrenceId: String) -> Unit)? = null,
    ): Boolean {
        if (text.isBlank()) return true
        val readAt = readAtMs ?: readMoment(app)
        val under = readUnder ?: readUnder()
        return mutex.withLock {
            if (!isValid()) return@withLock false
            if (!deleteWaitingLocked()) return@withLock false
            if (consent.isPaused()) {
                dedupe.clear() // the waiting lines stay, what the phone has checked is forgotten (ADR-0073)
                return@withLock false
            }
            val decision = resolveDecisionLocked(app)
            if (decision.scanScopeDecision == com.familyshield.agent.setup.ScanScopeDecision.Unpaired) {
                clearPendingLocked(purgeAll = true)
                return@withLock false
            }
            val activeCollectScope = decision.collectScope?.takeIf { it.isNotBlank() } ?: run {
                resetTransientQueueStateLocked()
                return@withLock false
            }
            // Read before a parent switched the app off, and only now its turn. It is done with: reading it again would bring it back.
            if (switchOffMarks.isBeforeOff(app, readAt)) return@withLock true
            if (readAt <= endedAtMs) return@withLock true // the same for the end of protection or of the pairing
            // The queue may not have run during a pause or between two pairings, so nothing emptied the memory then.
            val owner = activeCollectScope to consent.pauseEpoch()
            if (dedupeOwner != owner) dedupe.clear()
            dedupeOwner = owner
            if (!dedupe.canEnqueue(app, contact, text, admittedAtMs, source, occurrenceId, userId, arrivedAfterMs)) return@withLock true
            dedupe.prune(admittedAtMs)
            val lineDecision = runCatching {
                occurrenceId?.let { id -> notificationBatch?.decide(id) { from, until -> dao.scanMarksBetween(from, until) } }
            }.getOrElse {
                if (it is CancellationException) throw it
                return@withLock false
            }
            // Not recorded as a duplicate: the same text read in the open chat must still be scanned.
            if (lineDecision?.outcome == NotificationLineMarks.Outcome.HELD) return@withLock true
            if (lineDecision?.outcome == NotificationLineMarks.Outcome.SEEN) {
                dedupe.record(app, contact, text, admittedAtMs, source, occurrenceId, userId = userId)
                return@withLock true
            }
            val durableId = lineDecision?.occurrenceId ?: occurrenceId
            val entity = com.familyshield.agent.data.db.PendingScanEntity(
                app = app,
                contact = contact,
                text = text,
                source = source,
                createdAt = readAt,
                contactUncertain = contactUncertain,
                secondCopy = userId > 0,
                direction = directionToScanWire(direction),
                scanScope = activeCollectScope,
                consentPeriod = under.consentPeriod,
                planVersion = under.planVersion,
                eventId = java.util.UUID.randomUUID().toString(),
                senderIsService = senderIsService,
            )
            val insertionResult = runCatching {
                val onceId = durableId.takeIf { ScanQueuePolicy.hasDurableOccurrenceIdentity(source, it) }
                dao.insertAndMakeRoom(entity, onceId, markerTimestampMs, WaitingData.MAX_MESSAGES)
            }
            if (insertionResult.isFailure) {
                if (insertionResult.exceptionOrNull() is CancellationException) throw insertionResult.exceptionOrNull()!!
                return@withLock false
            }
            val (insertedRowId, dropped) = insertionResult.getOrDefault(null to 0)
            val newlyInserted = insertedRowId != null
            if (dropped > 0) {
                droppedForRoom += dropped
                Log.w(TAG, "waiting messages full: $droppedForRoom dropped since the app started")
            }
            dedupe.record(app, contact, text, admittedAtMs, source, occurrenceId, userId = userId)
            // Context is only for lines of the present period.
            val ofPresentPeriod = under.consentPeriod == settings.consentPeriodSync()
            if (newlyInserted && ofPresentPeriod && !durableId.isNullOrBlank() && lineDecision?.outcome != NotificationLineMarks.Outcome.NEW_WITHOUT_CONTEXT) {
                onNewContextLine?.invoke(durableId)
            }
            if (newlyInserted && decision.canSignAndUpload) {
                if (contextEnabled && insertedRowId != null && !durableId.isNullOrBlank()) {
                    synchronized(contextLock) {
                        keepContextOfOnePeriodLocked()
                        rememberOccurrenceLocked(insertedRowId, durableId)
                    }
                }
                val normalDelayMs = if (source == ScanQueuePolicy.SOURCE_SCREEN) {
                    OPEN_CHAT_FLUSH_DELAY_MS
                } else {
                    FLUSH_DELAY_MS
                }
                val targetDelayMs = maxOf(retry.delayMs(normalDelayMs, waitingClock()), paceWaitMsLocked())
                if (flushJob == null || flushJob?.isActive != true || targetDelayMs < flushDelayMs) {
                    armFlushLocked(targetDelayMs)
                }
            }
            true
        }
    }

    private fun armFlushLocked(delayMs: Long) {
        flushJob?.cancel()
        flushDelayMs = delayMs
        flushJob = scope.launch { delay(delayMs); flush() }
    }

    /**
     * Sends the queued rows (serialized; the order is [ScanQueuePolicy.nextBatch]'s), [ScanQueuePolicy.ITEMS_PER_REQUEST] per request (#490).
     * A row is deleted when the server answers `ok` for it and kept with `attempts + 1` when the server refuses it;
     * [ScanQueuePolicy.shouldKeep]'s limits purge the rest. A try that fails on the way (#1900) counts against
     * nobody: the flush stops there, the rows stay as they are, and the retry is [ScanFlushWorker] with a longer
     * wait each time, or the moment the phone is online again ([ScanReconnect]). Until the wait is over no call sends
     * anything, whoever makes it; a timer does it then.
     *
     * Held states (S2/S3/Transition/Unclassified) and a pause stop delivery and delete nothing; the seven days go on.
     * A confirmed unlink (S0) and the server's word "final" delete everything, a verified pairing (S1) deletes the
     * lines of any other pairing.
     */
    suspend fun flush() {
        val contextUploads = mutableListOf<Pair<String?, MessageContextBuffer.ContextUpload>>()
        mutex.withLock {
            val callerJob = currentCoroutineContext()[Job]
            if (flushJob != null && flushJob !== callerJob) flushJob?.cancel()
            flushJob = null
            flushDelayMs = Long.MAX_VALUE
            if (!deleteWaitingLocked()) return@withLock
            val now = waitingClock()
            runCatching { dao.purge(now - WaitingData.MAX_AGE_MS, ScanQueuePolicy.MAX_ATTEMPTS) }
                .onFailure { if (it is CancellationException) throw it }
            // After a start the stored rules may bring a mark along, so nothing goes out before they are read.
            if (rules.storedRulesUnreadable()) {
                retryScheduler()
                return@withLock
            }
            deleteSwitchedOffLocked()
            if (switchOffMarks.toDelete().isNotEmpty()) return@withLock
            if (consent.isPaused()) return@withLock // the lines wait, but they keep getting older

            val decision = resolveDecisionLocked(app = null)
            if (decision.scanScopeDecision == com.familyshield.agent.setup.ScanScopeDecision.Unpaired) {
                clearPendingLocked(purgeAll = true)
                return@withLock
            }
            val valueScope = (decision.scanScopeDecision as? com.familyshield.agent.setup.ScanScopeDecision.Value)?.scope
            if (valueScope == null || !decision.canSignAndUpload) {
                // No purge because of a hold (S2/S3/transition/unclassified).
                // The seven-day / 8-attempt retention expiry above remains unchanged.
                resetTransientQueueStateLocked()
                return@withLock
            }

            // Repeatable post-S1 validation cleanup (F4 / A16-A17 / Claude Row A unstamped rows).
            runCatching { dao.deleteOtherScopes(valueScope) }
                .onFailure { if (it is CancellationException) throw it }

            val restMs = retry.restMs(waitingClock())
            if (restMs > 0L) {
                if (runCatching { dao.count() }.getOrDefault(0) > 0) armFlushLocked(restMs)
                return@withLock
            }

            // The pace is for new lines. What waited longer than a minute goes in any case, so no line waits long.
            val paceWaitMs = paceWaitMsLocked()
            val notAfter = if (paceWaitMs == 0L) Long.MAX_VALUE else now - RATE_WINDOW_MS - 1
            val oldest = runCatching { dao.oldestForScope(valueScope, ScanQueuePolicy.BATCH_SIZE + retry.asideCount) }
                .onFailure { if (it is CancellationException) throw it }
                .getOrDefault(emptyList())
                .filter { it.createdAt <= notAfter }
            // Rows set aside are read as well: the queue has to keep knowing them, or they would go first again.
            val newest = if (oldest.size < ScanQueuePolicy.BATCH_SIZE) emptyList() else {
                runCatching { dao.newestForScope(valueScope, notAfter, ScanQueuePolicy.ITEMS_PER_REQUEST + retry.asideCount) }
                    .onFailure { if (it is CancellationException) throw it }
                    .getOrDefault(emptyList())
            }
            val waiting = (oldest + newest.asReversed()).distinctBy { it.id }
            val ready = retry.order(waiting, waiting.size) { it.id }.filterNot { retry.isResting(it.id, now) }
            val batch = ScanQueuePolicy.nextBatch(ready) { retry.isAside(it.id) }
            if (batch.isEmpty()) {
                val nextMs = if (paceWaitMs > 0L) paceWaitMsLocked() else retry.firstAloneMs(waitingClock())
                if (nextMs != null && runCatching { dao.count() }.getOrDefault(0) > 0) armFlushLocked(nextMs)
                return@withLock
            }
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
                        consentPeriod = row.consentPeriod,
                        eventId = row.eventId,
                        senderIsService = row.senderIsService,
                    )
                },
                post = { items, number -> api.postSocialScanBatch(SocialScanBatchDto(deviceId = deviceId, items = items), number).results },
                isPermanentRejection = { e -> e is retrofit2.HttpException && ScanQueuePolicy.isRefusal(e.code()) },
                isImmediateDropReason = { reason -> reason in IMMEDIATE_DROP_REASONS },
                isPauseReason = { reason -> reason in ScanQueuePolicy.PAUSE_REASONS },
                isServerFault = { e -> e is retrofit2.HttpException && e.code() >= 500 },
                retryAfterMs = ScanRetryState::retryAfterMs,
                isUnfinished = { e ->
                    e is retrofit2.HttpException &&
                        ScanQueuePolicy.isUnfinished(e.code(), runCatching { e.response()?.errorBody()?.string() }.getOrNull())
                },
                mayContinue = { !deleteWaiting && !consent.isPaused() },
                mayGo = ::mayGo,
                planVersion = { it.planVersion },
            ).send(batch, alone = { row -> retry.isAside(row.id) })
            val nowElapsed = elapsedClock()
            for ((row, result) in outcome.sentResults) {
                // #1900: the cap is for the pace of new lines. A backlog sent after an outage must not use it up,
                // or new lines would wait behind it.
                if (now - row.createdAt <= RATE_WINDOW_MS) sendTimestamps.addLast(nowElapsed)
                val occurrenceId = synchronized(contextLock) {
                    pendingOccurrences.remove(row.id)
                }
                runCatching { dao.delete(row.id) }
                // #1435: CommsLogger.persist already runs unknown-contact alerting for SMS rows.
                if (row.app != CommsSmsScanPolicy.APP_KEY) {
                    row.contact?.let { maybeAlertUnknownContact(it, row.app, row.consentPeriod, row.planVersion) }
                }
                // Item 7 trigger (Codex 7254047937): `ok` alone is NEVER permission to send context.
                // Context uploads ONLY with an opaque server receipt issued for a concerning verdict.
                if (contextEnabled && result.flagged && !result.contextReceipt.isNullOrBlank() && occurrenceId != null) {
                    val (period, upload) = synchronized(contextLock) {
                        keepContextOfOnePeriodLocked() to contextBuffer.onConcerningReceipt(
                            occurrenceId = occurrenceId,
                            receipt = result.contextReceipt,
                            nowElapsedMs = nowElapsed,
                            planVersion = row.planVersion,
                        )
                    }
                    if (upload != null) contextUploads += period to upload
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
            for (row in outcome.idTaken) {
                runCatching { dao.setEventId(row.id, java.util.UUID.randomUUID().toString()) }
            }
            val settled = outcome.sent + outcome.dropped
            retry.answered((settled + outcome.rejected).map { it.id })
            val networkFailure = outcome.failed.isNotEmpty()
            if (networkFailure) {
                retry.failed(outcome.failed.map { it.id }, outcome.serverFault, waitingClock(), outcome.retryAfterMs)
            }
            if (outcome.unfinished.isNotEmpty()) {
                retry.unfinished(outcome.unfinished.map { it.id }, waitingClock(), outcome.unfinishedAfterMs, outcome.gaveUp)
            }
            if (contextEnabled) {
                synchronized(contextLock) {
                    rescheduleContextExpiryLocked(nowElapsed)
                }
            }
            val remaining = runCatching { dao.count() }.getOrDefault(0)
            val firstAloneMs = retry.firstAloneMs(waitingClock())
            // The sweep comes in any case, also when the app is gone before its own timer.
            if (outcome.unfinished.isNotEmpty() && !networkFailure) retryScheduler()
            if (ScanQueuePolicy.retryLater(networkFailure, remaining)) {
                retryScheduler()
                reconnectWatcher(::sendWithoutOwnWait)
            } else if (outcome.gaveUp) {
                return@withLock
            } else if (ScanQueuePolicy.continueBacklog(batch.size, settled.size, networkFailure, remaining)) {
                armFlushLocked(FLUSH_DELAY_MS)
            } else if (paceWaitMs > 0L && !networkFailure && remaining > 0) {
                armFlushLocked(paceWaitMsLocked())
            } else if (firstAloneMs != null && !networkFailure && remaining > 0) {
                armFlushLocked(firstAloneMs)
            }
        }
        for ((period, upload) in contextUploads) {
            sendContextUpload(upload, period)
        }
    }

    /** The connection is back or a pause is over: what stopped the tries before is gone. */
    private fun sendWithoutOwnWait() {
        scope.launch {
            mutex.withLock { retry.reconnected() }
            flush()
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
                runCatching { dao.deleteOtherScopes(scopeDecision.scope) }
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

    /** ADR-0094 §5: a parent switched an app off, so what waited of it then goes, before anything else is sent. */
    private suspend fun deleteSwitchedOffLocked() {
        val due = switchOffMarks.toDelete()
        runCatching { due.forEach { (app, upTo) -> dao.deleteForAppUpTo(app, upTo) } }
            .onSuccess { switchOffMarks.deleted(due) }
            .onFailure { if (it is CancellationException) throw it }
    }

    private fun isOn(rules: RuleSetDto, app: String) = RuleRepository.socialMonitoringEnabled(rules.socialMonitoring, app)

    /** Too old, or its app is or was switched off: the row stays out of the request. Unknown rules are not off. */
    private fun mayGo(row: com.familyshield.agent.data.db.PendingScanEntity): Boolean =
        waitingClock() - row.createdAt < WaitingData.MAX_AGE_MS &&
            !switchOffMarks.isBeforeOff(row.app, row.createdAt) &&
            rules.cachedRules()?.let { isOn(it, row.app) } != false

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
            retry.reset()
            val marks = switchOffMarks.toDelete()
            runCatching { dao.deleteAll() }
                .onSuccess { switchOffMarks.deleted(marks) }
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
        contextEpoch += 1
        contextBuffer.onAllInvalidated()
        pendingOccurrences.clear()
        contextExpiryJob?.cancel()
        contextExpiryJob = null
    }

    /**
     * Lines from two settings periods never go out together: the first look after a change drops the older ones. Returns
     * the present period.
     */
    private fun keepContextOfOnePeriodLocked(): String? {
        val present = settings.consentPeriodSync()
        if (present != contextPeriod) {
            clearContextStateLocked()
            contextPeriod = present
        }
        return present
    }

    private fun rescheduleContextExpiryLocked(nowElapsedMs: Long) {
        contextExpiryJob?.cancel()
        contextExpiryJob = null
        if (!contextEnabled) return
        val delayMs = contextBuffer.nextExpiryDelayMs(nowElapsedMs) ?: return
        contextExpiryJob = scope.launch {
            delay(delayMs)
            val (period, expired) = synchronized(contextLock) {
                val period = keepContextOfOnePeriodLocked()
                val now = elapsedClock()
                val drained = contextBuffer.drainExpired(now)
                rescheduleContextExpiryLocked(now)
                period to drained
            }
            for (upload in expired) {
                sendContextUpload(upload, period)
            }
        }
    }

    private suspend fun sendContextUpload(upload: MessageContextBuffer.ContextUpload, period: String?) {
        if (!contextEnabled || (upload.before.isEmpty() && upload.after.isEmpty())) return
        val deviceId = settings.deviceId() ?: return
        runCatching {
            api.postSocialContext(
                SocialContextUploadDto(
                    deviceId = deviceId,
                    receipt = upload.receipt,
                    before = upload.before.takeIf { it.isNotEmpty() }?.map { it.toDto() },
                    after = upload.after.takeIf { it.isNotEmpty() }?.map { it.toDto() },
                    consentPeriod = period,
                ),
                upload.planVersion,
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
    private suspend fun maybeAlertUnknownContact(contact: String, app: String, period: String?, planVersion: Int?) {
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
                    consentPeriod = period,
                ),
                planVersion,
            )
        }
    }

    /** How long new lines still wait for their turn; 0 when they may go now. */
    private fun paceWaitMsLocked(): Long {
        val nowElapsed = elapsedClock()
        while (sendTimestamps.isNotEmpty() && nowElapsed - sendTimestamps.first() >= RATE_WINDOW_MS) sendTimestamps.removeFirst()
        if (withinRateLimit(sendTimestamps, nowElapsed, RATE_WINDOW_MS, MAX_SENDS_PER_MINUTE)) return 0L
        return sendTimestamps[sendTimestamps.size - MAX_SENDS_PER_MINUTE] + RATE_WINDOW_MS - nowElapsed
    }

    companion object {
        private const val TAG = "SocialScanQueue"
        /** osra-security#113 (#1435): batch item refusal reasons that delete the queued row immediately. */
        val IMMEDIATE_DROP_REASONS: Set<String> = setOf(
            "social_monitoring_disabled",
            "invalid_sms_source",
            // The line belongs to a permission that has ended, also when the phone never saw the end.
            "consent_period_ended",
        )

        /** Quiet period before a notification/background batch is flushed. */
        const val FLUSH_DELAY_MS: Long = 3000L

        /** #1453: shorter flush delay for open-chat screen lines so parent alerts do not lag behind live chats. */
        const val OPEN_CHAT_FLUSH_DELAY_MS: Long = 500L

        /** A hash is considered a duplicate within this window. */
        const val DEDUPE_WINDOW_MS: Long = 10 * 60_000L

        /** Send-rate cap window. */
        const val RATE_WINDOW_MS: Long = 60_000L

        /** The pace, not a wall: once this many new lines went out within [RATE_WINDOW_MS], the next batch waits. */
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
