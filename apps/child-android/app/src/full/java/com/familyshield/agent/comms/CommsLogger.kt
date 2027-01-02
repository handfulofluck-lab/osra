package com.familyshield.agent.comms

import android.Manifest
import android.content.Context
import android.content.pm.PackageManager
import android.database.ContentObserver
import android.database.Cursor
import android.provider.CallLog
import android.provider.Telephony
import android.util.Log
import androidx.core.content.ContextCompat
import com.familyshield.agent.BuildConfig
import com.familyshield.agent.data.AgentSettings
import com.familyshield.agent.data.ConsentState
import com.familyshield.agent.data.RowOwner
import com.familyshield.agent.data.RuleRepository
import com.familyshield.agent.data.WaitingClock
import com.familyshield.agent.data.WaitingGate
import com.familyshield.agent.data.db.AgentStateEntity
import com.familyshield.agent.data.db.CommsEventEntity
import com.familyshield.agent.data.db.FamilyShieldDatabase
import com.familyshield.agent.data.ownedBy
import com.familyshield.agent.data.pairingMark
import com.familyshield.agent.network.ApiService
import com.familyshield.agent.network.InParts
import com.familyshield.agent.network.dto.ActivityEventBatchDto
import com.familyshield.agent.network.dto.ActivityEventDto
import com.familyshield.agent.network.dto.AlertDto
import com.familyshield.agent.setup.PairingClassifier
import com.familyshield.agent.setup.ScanScopeDecision
import com.familyshield.agent.social.SocialScanQueue
import com.familyshield.agent.social.WhatsAppCallPolicy
import dagger.hilt.android.qualifiers.ApplicationContext
import javax.inject.Inject
import javax.inject.Singleton
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.delay
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock

/**
 * Feature #6 call + SMS logging. ContentObservers on CallLog.Calls and Telephony.Sms buffer new
 * rows into Room `comms_events`; [flush] uploads them as POST /v1/devices/<id>/activity batches
 * (runs on an in-process 5-min loop plus the 15-min TelemetryWorker as backstop). READ_CALL_LOG /
 * READ_SMS are runtime dangerous permissions — every access is guarded: missing permission logs once
 * at INFO and skips, and [onPermissionsChanged] registers an observer that was refused at start as
 * soon as its grant arrives (issue #229). Collection starts at the grant and never reads older
 * history. NOTE: iOS has no equivalent (no call-log/SMS API); the default-dialer role is intentionally
 * NOT requested — log-only mode. Feature #27: numbers not in the rule contactAllowlist (non-empty)
 * raise a throttled (1/hour/number) unknown_contact info alert.
 */
@Singleton
class CommsLogger @Inject constructor(
    @ApplicationContext private val context: Context,
    private val db: FamilyShieldDatabase,
    private val api: ApiService,
    private val settings: AgentSettings,
    private val rules: RuleRepository,
    private val consent: ConsentState,
    private val usageReporter: dagger.Lazy<com.familyshield.agent.telemetry.UsageReporter>,
    private val scanQueue: SocialScanQueue,
) : CommsCapture {
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)

    /** Test seam. ADR-0094: how old a row may get, and what a pause and an end mean. */
    internal var gate = WaitingGate({ WaitingClock.get(context).now() }, consent::isPaused, consent::removalReleased)
    private val lastAlertAt = HashMap<String, Long>()

    @Volatile private var started = false

    /**
     * Issue #229: one flag per stream, not one for both. `started` used to be set before either
     * registration ran, so a provider that refuses `registerContentObserver` without the permission
     * (Samsung's call log) left the app believing it was watching, and a later grant never retried.
     */
    @Volatile private var callObserverRegistered = false
    @Volatile private var smsObserverRegistered = false

    /**
     * Serialises a harvest against another harvest and against [flush]. Without it, a flush that has
     * read the table can clear a row inserted by a concurrent harvest before that row is uploaded.
     */
    private val commsMutex = Mutex()

    /** Registers the observers that are allowed now and starts the periodic flush loop (idempotent). */
    override fun start() {
        // ADR-0021: the Play artefact declares neither READ_CALL_LOG nor READ_SMS, so it must not
        // register the observers either — nothing to read, and the registration is what a reviewer sees.
        if (!BuildConfig.CAPTURE_CALL_SMS) return
        if (started) return
        started = true
        rules.addRulesChangedListener { onRulesChanged() }
        val initialNewlyRegistered = registerObservers()
        scope.launch {
            if (initialNewlyRegistered) {
                runCatching { usageReporter.get().reportCapabilitiesIfChanged() }
            }
            // Issue #520: a restart must harvest what is already in the table instead of waiting for the
            // next text or an app open. This is the first thing the service does, and it runs **before**
            // the flush that would otherwise upload nothing — the measured case was two SMS sitting
            // unharvested through two 5-minute flushes after a force-stop.
            runCatching { harvestNow() }
            runCatching { flush() }
            while (isActive) {
                delay(FLUSH_PERIOD_MS)
                // Issue #229: a grant made while this process was in the background is picked up
                // here even if no activity resumed and no call arrived. The loop keeps the public entry
                // point (#520 review): only the start path needs the harvest ordered against its flush.
                runCatching { onPermissionsChanged() }
                runCatching { flush() }
            }
        }
    }

    /**
     * Issue #229: the retry the old `start()` lacked. Registers each observer whose permission is
     * granted now, logs once at INFO (no stack — the #91 rule) for one that is still missing, and
     * harvests each registered stream once. Called from `PairingActivity`'s permission result, from
     * `PairingActivity.onResume` (the launcher screen) and from the top of the 5-minute loop.
     */
    override fun onPermissionsChanged() {
        if (!BuildConfig.CAPTURE_CALL_SMS) return
        scope.launch { harvestNow() }
    }

    /**
     * Issue #520: the body of [onPermissionsChanged], suspendable so a caller can order it against the
     * flush it must precede. `start()` awaits this before its first flush; the public entry point keeps
     * launching it, because its callers are synchronous Android callbacks.
     */
    internal suspend fun harvestNow() {
        val newlyRegistered = runCatching { registerObservers() }.getOrDefault(false)
        if (newlyRegistered) {
            // #1454 item 4: report the updated call_sms_log capability immediately when a grant is
            // picked up in the background so the parent does not stay on "Not available" until reopen.
            runCatching { usageReporter.get().reportCapabilitiesIfChanged() }
        }
        runCatching { noteConsentState(db.agentStateDao()) }
        if (consent.isPaused()) return // ADR-0008 §3
        runCatching { commsMutex.withLock { closeListIfOff() } }
        if (callObserverRegistered) runCatching { harvestCalls() }
        if (smsObserverRegistered) runCatching { harvestSms() }
    }

    /** A pause runs, or one came and went since [epoch] was read. */
    private fun pausedSince(epoch: Long): Boolean = consent.isPaused() || consent.pauseEpoch() != epoch

    private fun isPresentPairing(scope: String): Boolean = settings.ownerForNewRowSync()?.scope == scope

    /** Asked right before storing: what was read for [owner] since [epoch] goes in only when nothing changed meanwhile. */
    private fun mayStore(epoch: Long, owner: RowOwner): Boolean =
        !pausedSince(epoch) && !gate.ended() && isPresentPairing(owner.scope)

    /** Right after storing: an end or a new pairing that came during it deleted the rows before these were there. */
    private suspend fun deleteIfEndedMeanwhile() {
        val dao = db.commsEventDao()
        if (gate.ended() || settings.deviceIdSync() == null) dao.clear() else settings.ownerForNewRowSync()?.let { dao.deleteOtherScopes(it.scope) }
    }

    private fun listOn(): Boolean = rules.socialMonitoringEnabled(CallTextListPolicy.KEY)

    /** The two switches as they were last heard, so that other changes of the rules start no extra round. */
    @Volatile private var switchesHeard: Pair<Boolean, Boolean>? = null

    /** A switch counts when the phone hears it, not five minutes later. */
    private fun onRulesChanged() {
        val now = listOn() to rules.socialMonitoringEnabled(CommsSmsScanPolicy.APP_KEY)
        if (now == switchesHeard) return
        switchesHeard = now
        scope.launch { harvestNow() }
    }

    /**
     * #1372: while the list is off, what waited for it is deleted and its beginning is forgotten, so that it begins anew
     * when it goes on. Rules that are not known yet, just after a start, are not "off". Runs under [commsMutex].
     *
     * The first time it is on, what waits is deleted too: only a version from before the switch can have left it there,
     * and it is from before the yes. Everything that adds a row or sends one comes through here first.
     *
     * In a pause every switch can look off, and what waits stays (ADR-0094). So the pause is asked for after the switch was
     * read, and one that has come or gone meanwhile counts too. Returns true when nothing may be added or sent now.
     */
    private suspend fun closeListIfOff(): Boolean {
        if (rules.currentRules() == null) return false
        val epoch = consent.pauseEpoch()
        val on = listOn()
        if (pausedSince(epoch)) return true
        val state = db.agentStateDao()
        if (on) {
            if (state.get(KEY_LIST_BEGUN) != 1L) {
                db.commsEventDao().clear()
                state.set(AgentStateEntity(KEY_LIST_BEGUN, 1L))
            }
            return false
        }
        db.commsEventDao().clear()
        for (key in listOf(KEY_LIST_BEGUN, KEY_CALL_LIST_OPEN, KEY_SMS_LIST_OPEN)) {
            if (state.get(key) != 0L) state.set(AgentStateEntity(key, 0L))
        }
        return true
    }

    // Issue #229: four call sites can now reach this (boot, permission result, resume, the loop), two
    // of them on the main thread; the check-then-set on each flag must not register twice.
    @Synchronized
    private fun registerObservers(): Boolean {
        var newlyRegistered = false
        val resolver = context.contentResolver
        val callGranted = granted(Manifest.permission.READ_CALL_LOG)
        if (CommsObserverPolicy.shouldRegister(callGranted, callObserverRegistered)) {
            runCatching {
                resolver.registerContentObserver(CallLog.Calls.CONTENT_URI, true, callObserver)
            }.onSuccess {
                callObserverRegistered = true
                warnedCallPermission = false
                newlyRegistered = true
                Log.i(TAG, "call log observer registered")
            }.onFailure {
                // The permission is present but the provider refused (an OEM policy, not a missing
                // grant). One INFO line, no stack: the boot log is read on phones without the grant.
                if (!warnedCallPermission) {
                    warnedCallPermission = true
                    Log.i(TAG, "call log observer not registered (${it.javaClass.simpleName}); will retry")
                }
            }
        } else if (!callGranted) {
            reportMissingCallPermission()
        }

        val smsGranted = granted(Manifest.permission.READ_SMS)
        if (CommsObserverPolicy.shouldRegister(smsGranted, smsObserverRegistered)) {
            runCatching {
                resolver.registerContentObserver(Telephony.Sms.CONTENT_URI, true, smsObserver)
            }.onSuccess {
                smsObserverRegistered = true
                warnedSmsPermission = false
                newlyRegistered = true
                Log.i(TAG, "SMS observer registered")
            }.onFailure {
                if (!warnedSmsPermission) {
                    warnedSmsPermission = true
                    Log.i(TAG, "SMS observer not registered (${it.javaClass.simpleName}); will retry")
                }
            }
        } else if (!smsGranted) {
            reportMissingSmsPermission()
        }
        return newlyRegistered
    }

    private val callObserver = object : ContentObserver(null) {
        override fun onChange(selfChange: Boolean) {
            if (consent.isPaused()) return // ADR-0008 §3
            scope.launch { runCatching { harvestCalls() } }
        }
    }

    private val smsObserver = object : ContentObserver(null) {
        override fun onChange(selfChange: Boolean) {
            if (consent.isPaused()) return // ADR-0008 §3
            scope.launch { runCatching { harvestSms() } }
        }
    }

    /**
     * Issue #91: the permission is checked BEFORE the query, not only caught afterwards. The old code
     * relied on the SecurityException and logged a full stack trace, which produced one scare per
     * session on devices without READ_CALL_LOG and trained readers to ignore the tag.
     */
    private fun granted(permission: String): Boolean =
        ContextCompat.checkSelfPermission(context, permission) == PackageManager.PERMISSION_GRANTED

    @Volatile private var warnedCallPermission = false
    @Volatile private var warnedSmsPermission = false

    /** Issue #260: say the clock-back re-anchor once, not every five minutes. */
    @Volatile private var warnedClockBack = false

    /** Issue #229: one INFO line per process, never a stack, when the permission is still missing. */
    private fun reportMissingCallPermission() {
        if (warnedCallPermission) return
        warnedCallPermission = true
        Log.i(TAG, "READ_CALL_LOG not granted; call harvesting stays off until the parent grants it")
    }

    private fun reportMissingSmsPermission() {
        if (warnedSmsPermission) return
        warnedSmsPermission = true
        Log.i(TAG, "READ_SMS not granted; SMS harvesting stays off until the parent grants it")
    }

    /**
     * Restarts the comms watermarks when a consent withdrawal has been observed (issue #257 review).
     *
     * The marker used to be written by *this* function, so a pause that began and ended between two
     * 5-minute ticks was never recorded — while paused, both observers and both harvests return before
     * reaching here — and the paused-window rows were read after the re-grant. Worse, the reset ran at
     * the first harvest after the re-grant, which then read nothing and dropped the call that triggered
     * it.
     *
     * The transition is now recorded where the flag flips (`ConsentState`), and this function only
     * compares epochs. The restart point is [ConsentState.resumedAtMs] — when the phone learned consent
     * came back — so a row created just after the re-grant is still read.
     */
    private suspend fun noteConsentState(dao: com.familyshield.agent.data.db.AgentStateDao) {
        val epoch = consent.pauseEpoch()
        val stored = CommsWatermarkPolicy.normalize(dao.get(KEY_CONSENT_EPOCH))
        if (commsConsentReset(dao, stored, epoch)) return
    }

    /**
     * A new pairing starts its own reading: the waiting rows and the position in the call log and the messages belong
     * to the pairing before, so the rows go and the reading starts again at the moment of the pairing. A stream that
     * was never read keeps its own first start ([harvestCalls], [harvestSms]).
     */
    private suspend fun notePairing(scope: String) {
        val dao = db.agentStateDao()
        val mark = pairingMark(scope)
        val stored = dao.get(KEY_PAIRING)
        if (stored == mark) return
        db.commsEventDao().deleteOtherScopes(scope)
        val pairedAt = settings.pairedAtMs()
        if (stored == null && pairedAt == null) {
            // The first run of this version on a phone that was paired before it: the position is this pairing's own.
            dao.set(AgentStateEntity(KEY_PAIRING, mark))
            return
        }
        val from = minOf(pairedAt ?: Long.MAX_VALUE, System.currentTimeMillis())
        val calls = dao.get(KEY_CALL_SINCE) != null
        val sms = dao.get(KEY_SMS_SINCE) != null
        db.commsEventDao().resetCommsConsentAtomically(
            resetEntries = restartFrom(from).filter { if (it.key in CALL_KEYS) calls else sms },
            consentEpochEntry = AgentStateEntity(KEY_PAIRING, mark),
        )
    }

    /**
     * Pure-in-spirit reset decision, pinned by [CommsConsentPolicy.resetTo]: null means "leave the
     * watermarks alone"; a value is the timestamp every watermark restarts from.
     */
    private suspend fun commsConsentReset(
        dao: com.familyshield.agent.data.db.AgentStateDao,
        storedEpoch: Long?,
        epoch: Long,
    ): Boolean {
        val from = CommsConsentPolicy.resetTo(
            storedEpoch = storedEpoch,
            epoch = epoch,
            paused = consent.isPaused(),
            resumedAtMs = consent.resumedAtMs(),
        ) ?: return false
        // #1435 (osra-security#117, ADR-0008 §3): clear the pending-outbound SMS watch, reset every
        // watermark/floor, and advance KEY_CONSENT_EPOCH last inside ONE Room `@Transaction` so no
        // crash or DB error can acknowledge the new epoch while leaving stale watched IDs behind.
        db.commsEventDao().resetCommsConsentAtomically(
            resetEntries = restartFrom(from),
            consentEpochEntry = AgentStateEntity(KEY_CONSENT_EPOCH, epoch),
        )
        return true
    }

    /** Every position of both streams, starting again at [from]. */
    private fun restartFrom(from: Long): List<AgentStateEntity> = listOf(
        // Issue #260: the call stream is watermarked by `_ID`; a reset clears that key (0 = "set,
        // nothing read yet") and the next harvest anchors at the re-grant with `newestCallIdEndedBy`
        // before it reads anything (#269 review: the old comment claimed the anchor branch handled
        // this, but that branch needs a missing key, not a zero one).
        AgentStateEntity(KEY_CALL_ID_WATERMARK, 0L),
        // Issue #264 review (D2): a withdrawal round trip also re-opens the SMS window, and the read
        // floor is `resumedAtMs` — which can still be on the forward clock. Recording the newest id here
        // is what stops a text that arrived during the withdrawal from being imported as "future".
        AgentStateEntity(KEY_SMS_ID_FLOOR, newestSmsId()),
        AgentStateEntity(KEY_CALL_WATERMARK, from),
        AgentStateEntity(KEY_SMS_WATERMARK, from),
        AgentStateEntity(KEY_CALL_SINCE, from),
        AgentStateEntity(KEY_SMS_SINCE, from),
    )

    /**
     * Reads CallLog rows newer than the stored watermark into Room (guarded by permission checks).
     *
     * Issue #229: with no watermark yet this is the first harvest since the permission was allowed,
     * so it stores "now" as the grant time and the watermark and reads nothing — the phone's earlier
     * history is never imported. [CommsWatermarkPolicy.startFrom] also floors the read at that grant
     * time. Rows the row policy rejects (a numberless app call, a repeat inside this harvest) still
     * advance the watermark, so they are not re-read every five minutes.
     */
    private suspend fun harvestCalls() = commsMutex.withLock {
        val epoch = consent.pauseEpoch()
        if (rules.currentRules() == null || closeListIfOff()) return@withLock
        when (CommsAccessPolicy.decide(granted(Manifest.permission.READ_CALL_LOG), warnedCallPermission)) {
            CommsAccessPolicy.Decision.HARVEST -> Unit
            CommsAccessPolicy.Decision.SKIP_QUIETLY -> return@withLock
            CommsAccessPolicy.Decision.SKIP_AND_REPORT -> {
                reportMissingCallPermission()
                return@withLock
            }
        }
        val dao = db.agentStateDao()
        val owner = settings.ownerForNewRowSync() ?: return@withLock
        notePairing(owner.scope)
        noteConsentState(dao)
        if (consent.isPaused()) return@withLock // ADR-0008 §3
        val now = System.currentTimeMillis()
        if (dao.get(KEY_CALL_LIST_OPEN) != 1L) {
            // #1372: the list was just switched on. Only ids and times are looked at, to know where it begins.
            dao.set(AgentStateEntity(KEY_CALL_ID_WATERMARK, newestCallIdEndedBy(now, now)))
            dao.set(AgentStateEntity(KEY_CALL_WATERMARK, now))
            dao.set(AgentStateEntity(KEY_CALL_SINCE, now))
            dao.set(AgentStateEntity(KEY_CALL_LIST_OPEN, 1L))
            return@withLock
        }
        // Issue #260: the call watermark is `CallLog._ID`, not `DATE`. `DATE` is when a call *started*
        // but the row is written when it *ends*, so a long call that ends after a shorter call answered
        // during it carries the older `DATE`: the short call raised the watermark past it and the long
        // call was never read. `_ID` is monotonic and never reused. `null` means "never set" (a fresh
        // install, or an upgrade from a build with no id watermark); `0` means "set, nothing read yet",
        // which a consent reset writes -- and either state must be anchored before any row is offered,
        // because the query has no `DATE` predicate left to bound it (#269 review).
        val storedId: Long? = dao.get(KEY_CALL_ID_WATERMARK)
        val legacyDate = CommsWatermarkPolicy.normalize(dao.get(KEY_CALL_WATERMARK))
        var grantTime = CommsWatermarkPolicy.normalize(dao.get(KEY_CALL_SINCE))
        // Issue #260 review: a grant time in the future hides every call, permanently. The floor is read
        // twice per harvest and `now` moves, so clamping at read time keeps excluding a call made two
        // minutes ago -- and the id watermark never advances past it. Re-anchor the stored floor once
        // instead. The device can reach this state honestly (a clock set forward, then consent
        // re-granted), so it is repaired rather than treated as tampering.
        if (CommsWatermarkPolicy.isClockBack(grantTime, now)) {
            dao.set(AgentStateEntity(KEY_CALL_SINCE, now))
            grantTime = now
        }
        val dateFloor = grantTime ?: 0L
        if (storedId == null) {
            // First harvest, and the one upgrade path from the `DATE` watermark. The ceiling is the grant
            // when there is one and **now** on a fresh install: with no `DATE` predicate in the query, an
            // anchor of 0 would offer the phone's whole call log to `shouldReadCall`, and every call that
            // ended before the grant counts as "clock set back" and would be read (#269 review, D1).
            val ceiling = maxOf(legacyDate ?: 0L, grantTime ?: now)
            dao.set(AgentStateEntity(KEY_CALL_ID_WATERMARK, newestCallIdEndedBy(ceiling, now)))
            dao.set(AgentStateEntity(KEY_CALL_WATERMARK, ceiling))
            if (grantTime == null) dao.set(AgentStateEntity(KEY_CALL_SINCE, now))
            return@withLock
        }
        // A consent reset writes `0` into the id watermark and keeps a real floor, and so does a phone
        // that stored 0 under the old `DATE` predicate. With no predicate to stop it, `_ID > 0` is the
        // whole log, so anchor at the floor first and then read in the same round — the call that
        // triggered the harvest has to survive (#257).
        var fromId = storedId
        if (fromId == 0L && dateFloor > 0L) {
            fromId = newestCallIdEndedBy(dateFloor, now)
            dao.set(AgentStateEntity(KEY_CALL_ID_WATERMARK, fromId))
        }
        val events = mutableListOf<CommsEventEntity>()
        var newest: Long = fromId
        val seen = HashSet<CommsRowPolicy.Identity>()
        try {
            val cursor: Cursor? = context.contentResolver.query(
                CallLog.Calls.CONTENT_URI,
                arrayOf(
                    CallLog.Calls._ID,
                    CallLog.Calls.NUMBER,
                    CallLog.Calls.DURATION,
                    CallLog.Calls.TYPE,
                    CallLog.Calls.DATE,
                    CallLog.Calls.PHONE_ACCOUNT_COMPONENT_NAME,
                ),
                "${CallLog.Calls._ID} > ?",
                arrayOf(fromId.toString()),
                "${CallLog.Calls._ID} ASC",
            )
            cursor?.use {
                while (it.moveToNext()) {
                    val rowId = it.getLong(0)
                    newest = maxOf(newest, rowId)
                    val number = it.getString(1)
                    val duration = it.getLong(2)
                    val type = it.getInt(3)
                    val ts = it.getLong(4)
                    val component = it.getString(5)
                    // Issue #264 (F2): the floor is applied per row, not in the query, because a call
                    // made with the clock set back has an older `DATE` and a *higher* id -- see
                    // [CommsWatermarkPolicy.shouldReadCall] for which way each case goes.
                    if (!CommsWatermarkPolicy.shouldReadCall(ts, duration, dateFloor)) continue
                    val identity = CommsRowPolicy.Identity(ts, type, duration, component)
                    if (!CommsRowPolicy.shouldImport(number, component, identity, seen)) continue
                    seen.add(identity)
                    events.add(
                        CommsEventEntity(
                            type = "call",
                            number = number ?: "",
                            direction = callDirection(type),
                            durationSec = duration.toInt(),
                            timestamp = ts,
                        ),
                    )
                }
            }
        } catch (e: SecurityException) {
            // Race: the grant was revoked between the check and the query. Say it once, without a stack.
            if (!warnedCallPermission) {
                warnedCallPermission = true
                Log.i(TAG, "READ_CALL_LOG revoked mid-harvest; call harvesting paused")
            }
            return@withLock
        }
        // As with the texts: such a round stores nothing, and the position stays.
        if (!mayStore(epoch, owner)) return@withLock
        persist(events.map { it.ownedBy(owner, gate.now()) }, newest, KEY_CALL_ID_WATERMARK, now)
        deleteIfEndedMeanwhile()
    }

    /**
     * Issue #264 review (D2): the newest `Telephony.Sms._ID`, or -1 when it cannot be read.
     *
     * Recorded when the SMS read floor is set (first harvest, consent reset) so the future branch can
     * tell a text that arrived after collection started from one that was already there. -1 is "not
     * known yet" and the harvest resolves it before its first use; it is never treated as "no floor",
     * because fail-open is what imported the withdrawn window.
     */
    /**
     * Issue #513: the SMS rows dated after [now] and at or before [ceiling] — what the forward clock had
     * already read when it was ahead. Read-only, and tolerant of a revoked permission like its neighbours.
     */
    private fun smsRowsBetween(now: Long, ceiling: Long): List<CommsFutureSmsPolicy.ClockBackRow> {
        val rows = mutableListOf<CommsFutureSmsPolicy.ClockBackRow>()
        return try {
            context.contentResolver.query(
                Telephony.Sms.CONTENT_URI,
                arrayOf(Telephony.Sms._ID, Telephony.Sms.ADDRESS, Telephony.Sms.DATE),
                "${Telephony.Sms.DATE} > ? AND ${Telephony.Sms.DATE} <= ?",
                arrayOf(now.toString(), ceiling.toString()),
                "${Telephony.Sms.DATE} ASC",
            )?.use { cursor ->
                while (cursor.moveToNext()) {
                    rows += CommsFutureSmsPolicy.ClockBackRow(
                        date = cursor.getLong(2),
                        id = cursor.getLong(0),
                        digest = CommsFutureSmsPolicy.digest(cursor.getString(1) ?: ""),
                    )
                }
            }
            rows
        } catch (e: SecurityException) {
            rows
        }
    }

    private fun newestSmsId(): Long {
        return try {
            context.contentResolver.query(
                Telephony.Sms.CONTENT_URI,
                arrayOf(Telephony.Sms._ID),
                null,
                null,
                "${Telephony.Sms._ID} DESC",
            )?.use { if (it.moveToFirst()) it.getLong(0) else 0L } ?: -1L
        } catch (e: SecurityException) {
            -1L
        }
    }

    /**
     * Issue #264 (F2): the newest `CallLog._ID` whose call **ended** at or before [ceilingEnd], or 0.
     *
     * Used by the first harvest after an upgrade or a consent reset, to anchor at what the previous rule
     * already covered so nothing is re-read. Anchoring on `DATE` (as #260 did) was wrong by one direction:
     * rows are written when a call ends, so a call that started before the ceiling and ended after it has
     * a *lower* `DATE` than its position suggests. Iterating ids downwards and stopping at the first row
     * whose span ends by the ceiling puts the anchor where the window really closes.
     */
    /**
     * Issue #264: the id anchor — the newest `_ID` whose call counts as **before** [ceilingEnd].
     *
     * The predicate is [CommsWatermarkPolicy.countsAsBeforeAnchor], not `ended by the ceiling` alone: a
     * call made while consent was withdrawn and the clock was set forward is dated in the future, and
     * counting only "ended by the ceiling" put the anchor below it, so the re-grant read it. The query
     * therefore selects both shapes — `DATE <= ceiling` and the future-dated rows — and the predicate
     * makes the decision, so a single SQL change cannot widen what is anchored without a row going red.
     */
    private fun newestCallIdEndedBy(ceilingEnd: Long, now: Long = System.currentTimeMillis()): Long {
        if (ceilingEnd <= 0L) return 0L
        val futureLimit = now + CommsWatermarkPolicy.CLOCK_SKEW_MS
        return try {
            context.contentResolver.query(
                CallLog.Calls.CONTENT_URI,
                arrayOf(CallLog.Calls._ID, CallLog.Calls.DATE, CallLog.Calls.DURATION),
                "(${CallLog.Calls.DATE} <= ? OR ${CallLog.Calls.DATE} > ?)",
                arrayOf(ceilingEnd.toString(), futureLimit.toString()),
                "${CallLog.Calls._ID} DESC",
            )?.use { cursor ->
                while (cursor.moveToNext()) {
                    if (CommsWatermarkPolicy.countsAsBeforeAnchor(
                            rowDate = cursor.getLong(1),
                            durationSec = cursor.getLong(2),
                            ceiling = ceilingEnd,
                            now = now,
                        )
                    ) {
                        return cursor.getLong(0)
                    }
                }
                0L
            } ?: 0L
        } catch (e: SecurityException) {
            0L
        }
    }

    /**
     * Reads Telephony.Sms rows newer than the stored watermark into Room (permission-guarded).
     *
     * Issue #229: the SMS stream follows the same start rule as calls — no watermark means collection
     * starts now and nothing is read. The `SecurityException` path is the one `harvestCalls()` had:
     * one INFO line, guarded by [warnedSmsPermission], never a stack.
     */
    private suspend fun harvestSms() = commsMutex.withLock {
        if (rules.currentRules() == null) return@withLock
        val epoch = consent.pauseEpoch()
        closeListIfOff()
        val state = db.agentStateDao()
        val listOn = listOn()
        val checkOn = rules.socialMonitoringEnabled(CommsSmsScanPolicy.APP_KEY)
        if (pausedSince(epoch)) return@withLock // in a pause both can look off, and that is nobody's choice
        val round = CallTextListPolicy.textRound(
            listOn = listOn,
            checkOn = checkOn,
            reading = state.get(KEY_SMS_READING)?.let { it == 1L },
            listOpen = state.get(KEY_SMS_LIST_OPEN)?.let { it == 1L },
        )
        if (round == CallTextListPolicy.TextRound.NOTHING) {
            state.set(AgentStateEntity(KEY_SMS_READING, 0L))
            return@withLock
        }
        when (CommsAccessPolicy.decide(granted(Manifest.permission.READ_SMS), warnedSmsPermission)) {
            CommsAccessPolicy.Decision.HARVEST -> Unit
            CommsAccessPolicy.Decision.SKIP_QUIETLY -> return@withLock
            CommsAccessPolicy.Decision.SKIP_AND_REPORT -> {
                reportMissingSmsPermission()
                return@withLock
            }
        }
        val dao = db.agentStateDao()
        val owner = settings.ownerForNewRowSync() ?: return@withLock
        notePairing(owner.scope)
        noteConsentState(dao)
        if (consent.isPaused()) return@withLock // ADR-0008 §3
        val now = System.currentTimeMillis()
        // #1372: from here on every text is newer than the parent's yes.
        suspend fun listBegins() {
            if (listOn) dao.set(AgentStateEntity(KEY_SMS_LIST_OPEN, 1L))
        }
        if (round == CallTextListPolicy.TextRound.BEGIN_HERE) {
            dao.set(AgentStateEntity(KEY_SMS_ID_FLOOR, newestSmsId()))
            dao.set(AgentStateEntity(KEY_SMS_WATERMARK, now))
            dao.set(AgentStateEntity(KEY_SMS_SINCE, now))
            db.commsEventDao().clearPendingOutboundWatch()
            listBegins()
            dao.set(AgentStateEntity(KEY_SMS_READING, 1L))
            return@withLock
        }
        val readAt = scanQueue.readMoment(CommsSmsScanPolicy.APP_KEY)
        val stored = CommsWatermarkPolicy.normalize(dao.get(KEY_SMS_WATERMARK))
        var grantTime = CommsWatermarkPolicy.normalize(dao.get(KEY_SMS_SINCE))
        // Issue #260 review: a grant time in the future hides every message for as long as it is stored,
        // because the floor is re-read with a newer `now` each harvest and never lets the row through.
        // Re-anchor it once, exactly as the watermark below is re-anchored.
        if (CommsWatermarkPolicy.isClockBack(grantTime, now)) {
            dao.set(AgentStateEntity(KEY_SMS_SINCE, now))
            grantTime = now
        }
        // Issue #260: SMS keeps a DATE watermark (the SMS table may reuse ids, and messages are written
        // in time order), so it needs the clock guard the call stream no longer does. A watermark more
        // than the skew in the future means the clock moved back: re-anchor to now and read nothing this
        // round. One window is lost; without this, every message afterwards is lost instead.
        if (CommsWatermarkPolicy.isClockBack(stored, now)) {
            // Issue #513: every row this phone read under the forward clock is dated now < DATE <= stored,
            // and read again it would look like a brand-new future row — which is how the year-ahead SMS
            // reached the parent twice. Remember them first, then re-anchor: a crash between the two costs
            // one duplicate guard at worst, never a message.
            val ceiling = stored ?: now // isClockBack guarantees non-null; the compiler cannot see through it
            val alreadyRead = CommsFutureSmsPolicy.seenOnClockBack(smsRowsBetween(now, ceiling), now, ceiling)
            if (alreadyRead.isNotEmpty()) {
                var remembered = settings.futureSmsSeen()
                alreadyRead.forEach { remembered = CommsFutureSmsPolicy.remember(remembered, it) }
                settings.setFutureSmsSeen(remembered)
            }
            dao.set(AgentStateEntity(KEY_SMS_WATERMARK, now))
            if (!warnedClockBack) {
                warnedClockBack = true
                Log.i(TAG, "SMS watermark was in the future (clock moved back); re-anchored to now")
            }
            return@withLock
        }
        val from = CommsWatermarkPolicy.startFrom(stored, grantTime)
        if (from == null) {
            dao.set(AgentStateEntity(KEY_SMS_WATERMARK, CommsWatermarkPolicy.initialWatermark(stored, now)))
            dao.set(AgentStateEntity(KEY_SMS_SINCE, now))
            // Issue #264 review (D2): the window opens here, so the newest id at this moment is the
            // boundary between "already there" and "arrived after collection was allowed".
            dao.set(AgentStateEntity(KEY_SMS_ID_FLOOR, newestSmsId()))
            listBegins()
            return@withLock
        }
        val harvestedRows = mutableListOf<CommsSmsHarvestCommitter.HarvestedSmsRow>()
        val seenScanIds = HashSet<String>()
        val seenRowIds = HashSet<Long>()
        val pendingWatchToAdd = LinkedHashSet<Long>()
        val pendingWatchToRemove = LinkedHashSet<Long>()
        var newest: Long = from
        // #1435 (Ahmed osra-security#113 Finding 3): load previously observed pending/failed outbound
        // row IDs so we can re-check them by `_ID` even when Android keeps their original `DATE` on
        // transition to `SENT`.
        val watchedFirstSeenMs = db.commsEventDao().pendingOutboundWatch()
            .mapNotNull { entry -> entry.occurrenceId.toLongOrNull()?.let { it to entry.committedAtMs } }
            .toMap()
        // Issue #264 (F1): identities of future-dated rows already imported, pruned to those the
        // watermark has not reached yet. Loaded once per harvest, written back only if it changed.
        val loadedFutureSeen = settings.futureSmsSeen()
        var futureSeen = CommsFutureSmsPolicy.prune(loadedFutureSeen, from)
        var futureSeenChanged = futureSeen != loadedFutureSeen
        // Issue #264 review (D2): the newest SMS id at the moment collection was allowed. -1 means it
        // could not be read then, so it is resolved to the newest id visible now -- before the query,
        // which is what keeps a text that predates the window from being imported.
        var smsIdFloor: Long = dao.get(KEY_SMS_ID_FLOOR) ?: -1L
        if (smsIdFloor < 0L) {
            smsIdFloor = newestSmsId()
            dao.set(AgentStateEntity(KEY_SMS_ID_FLOOR, smsIdFloor))
        }
        fun addCompletedRow(
            rowId: Long,
            address: String,
            rawBody: String,
            smsType: Int,
            ts: Long,
            threadId: Long = -1L,
        ) {
            val candidate = CommsSmsScanPolicy.decide(
                captureCallSmsEnabled = BuildConfig.CAPTURE_CALL_SMS,
                consentPaused = consent.isPaused(),
                monitoringEnabled = rules.socialMonitoringEnabled(CommsSmsScanPolicy.APP_KEY),
                rowId = rowId,
                smsType = smsType,
                address = address,
                rawBody = rawBody,
                timestampMs = ts,
                threadId = threadId,
            )?.takeIf { c -> seenScanIds.add(c.occurrenceId) }
            harvestedRows.add(
                CommsSmsHarvestCommitter.HarvestedSmsRow(
                    dedupeKey = CommsSmsScanPolicy.occurrenceId(rowId, ts, address, rawBody, threadId),
                    event = CommsEventEntity(
                        type = "sms",
                        number = address,
                        direction = smsDirection(smsType),
                        bodyPreview = SmsPreviewPolicy.preview(rawBody),
                        timestamp = ts,
                    ),
                    scanCandidate = candidate,
                ),
            )
        }
        try {
            val cursor: Cursor? = context.contentResolver.query(
                Telephony.Sms.CONTENT_URI,
                arrayOf(
                    Telephony.Sms._ID,
                    Telephony.Sms.ADDRESS,
                    Telephony.Sms.BODY,
                    Telephony.Sms.TYPE,
                    Telephony.Sms.DATE,
                    Telephony.Sms.THREAD_ID,
                ),
                "${Telephony.Sms.DATE} > ?",
                arrayOf(from.toString()),
                "${Telephony.Sms.DATE} ASC",
            )
            cursor?.use {
                while (it.moveToNext()) {
                    val rowId = it.getLong(0)
                    val address = it.getString(1) ?: ""
                    val rawBody = it.getString(2) ?: ""
                    val smsType = it.getInt(3)
                    val ts = it.getLong(4)
                    val threadId = if (it.isNull(5)) -1L else it.getLong(5)
                    // #1435 (Ahmed osra-security#113 Point B): preserve `main`'s existing Insights
                    // recording for every SMS row at first sight, while watching incomplete outbound
                    // rows (`OUTBOX`, `QUEUED`, `FAILED`) by `_ID` so their later transition to `SENT`
                    // (even with an unchanged `DATE`) is scanned once without duplicating Insights.
                    val isWatchableOutbound = CommsSmsScanPolicy.isWatchableOutboundType(smsType)
                    val entry = CommsFutureSmsPolicy.entry(ts, rowId, CommsFutureSmsPolicy.digest(address))
                    val tracked = CommsFutureSmsPolicy.isTracked(futureSeen, entry)
                    // Issue #264 (F1): a row dated beyond the skew is imported **once**, then remembered
                    // by `date|id|digest` until the watermark passes its date. Before this it was skipped
                    // on every harvest and reached the parent when the real date caught up — up to a
                    // year. The watermark still does not move, because that would hide every honest
                    // message behind it; the server bounds the reported time (#263).
                    if (CommsWatermarkPolicy.isFutureRow(ts, now)) {
                        if (tracked) continue
                        // #264 review (D2): a row that existed before collection was allowed is not ours
                        // to import, even though its future date passes the read floor. Remember it
                        // without importing, so the tracked check below keeps it out when its date comes.
                        if (CommsFutureSmsPolicy.shouldImportFuture(rowId, smsIdFloor)) {
                            if (rowId <= 0L || seenRowIds.add(rowId)) {
                                addCompletedRow(rowId, address, rawBody, smsType, ts, threadId)
                            }
                            if (isWatchableOutbound && rowId > 0L) {
                                pendingWatchToAdd.add(rowId)
                            } else if (rowId in watchedFirstSeenMs) {
                                pendingWatchToRemove.add(rowId)
                            }
                        }
                        futureSeen = CommsFutureSmsPolicy.remember(futureSeen, entry)
                        futureSeenChanged = true
                        continue
                    }
                    // #264 review (D1): the set is consulted here too. Without this, a row imported while
                    // its date was ahead was imported again when the real date arrived — a year later, and
                    // `prune` could not prevent it because the watermark only reaches the date by reading
                    // the row. The watermark still advances, so the entry is pruned on the next harvest.
                    newest = maxOf(newest, ts)
                    if (tracked) continue
                    if (rowId <= 0L || seenRowIds.add(rowId)) {
                        addCompletedRow(rowId, address, rawBody, smsType, ts, threadId)
                    }
                    if (isWatchableOutbound && rowId > 0L) {
                        pendingWatchToAdd.add(rowId)
                    } else if (rowId in watchedFirstSeenMs) {
                        pendingWatchToRemove.add(rowId)
                    }
                }
            }
            if (watchedFirstSeenMs.isNotEmpty()) {
                val watchKeys = watchedFirstSeenMs.keys.toList()
                val placeholders = watchKeys.joinToString(",") { "?" }
                // #1435 (Codex 7366406581 & Ahmed 7366404085 Point A): distinguish a null cursor
                // (provider unavailable) from an empty cursor (rows deleted) so a failed lookup
                // never clears the durable pending-outbound watch set.
                val watchCursor: Cursor? = context.contentResolver.query(
                    Telephony.Sms.CONTENT_URI,
                    arrayOf(
                        Telephony.Sms._ID,
                        Telephony.Sms.ADDRESS,
                        Telephony.Sms.BODY,
                        Telephony.Sms.TYPE,
                        Telephony.Sms.DATE,
                        Telephony.Sms.THREAD_ID,
                    ),
                    "${Telephony.Sms._ID} IN ($placeholders)",
                    watchKeys.map { it.toString() }.toTypedArray(),
                    null,
                )
                val queriedById: Map<Long, CommsSmsHarvestCommitter.RawSmsRow>? = watchCursor?.use { cursor ->
                    val found = HashMap<Long, CommsSmsHarvestCommitter.RawSmsRow>(watchKeys.size)
                    while (cursor.moveToNext()) {
                        val rowId = cursor.getLong(0)
                        found[rowId] = CommsSmsHarvestCommitter.RawSmsRow(
                            rowId = rowId,
                            address = cursor.getString(1) ?: "",
                            body = cursor.getString(2) ?: "",
                            smsType = cursor.getInt(3),
                            timestampMs = cursor.getLong(4),
                            threadId = if (cursor.isNull(5)) -1L else cursor.getLong(5),
                        )
                    }
                    found
                }
                val reconciliation = CommsSmsHarvestCommitter.reconcileOutboundWatch(
                    watchedFirstSeenMs = watchedFirstSeenMs,
                    queriedRowsById = queriedById,
                    nowMs = now,
                )
                pendingWatchToRemove.addAll(reconciliation.idsToRemove)
                for (row in reconciliation.resolvedSentRows) {
                    if (!seenRowIds.add(row.rowId)) continue
                    addCompletedRow(row.rowId, row.address, row.body, row.smsType, row.timestampMs, row.threadId)
                }
            }
        } catch (e: SecurityException) {
            // Race: the grant was revoked between the check and the query. Say it once, without a stack.
            if (!warnedSmsPermission) {
                warnedSmsPermission = true
                Log.i(TAG, "READ_SMS revoked mid-harvest; SMS harvesting paused")
            }
            return@withLock
        }
        // A round in which a pause began, protection ended or the pairing changed stores nothing, and the position stays.
        if (!mayStore(epoch, owner)) return@withLock
        val clampedWatermark = CommsWatermarkPolicy.nextWatermark(newest, now)
        val outcome = CommsSmsHarvestCommitter.commit(
            rows = harvestedRows,
            watermarkToCommit = clampedWatermark,
            pendingWatchToAdd = pendingWatchToAdd,
            pendingWatchToRemove = pendingWatchToRemove,
            admitInsightsOnce = { occurrenceId, event ->
                round == CallTextListPolicy.TextRound.LIST && db.commsEventDao().insertSmsOnce(
                    occurrenceId = occurrenceId,
                    event = event.ownedBy(owner, gate.now()),
                    committedAtMs = event.timestamp,
                )
            },
            onInsightsInserted = { maybeAlertUnknownContact(it.number, now, owner.consentPeriod, owner.planVersion) },
            admitScanDurable = { candidate ->
                val admitted = scanQueue.enqueueDurable(
                    app = candidate.app,
                    contact = candidate.contact,
                    text = candidate.text,
                    nowMs = now,
                    source = candidate.source,
                    occurrenceId = candidate.occurrenceId,
                    markerTimestampMs = candidate.timestampMs,
                    contactUncertain = false,
                    direction = candidate.direction,
                    senderIsService = candidate.senderIsService,
                    readAtMs = readAt,
                    readUnder = SocialScanQueue.ReadUnder(owner.consentPeriod, owner.planVersion),
                )
                if (admitted && settings.consentPeriodSync() == owner.consentPeriod) {
                    scanQueue.recordContextLine(
                        appKey = candidate.app,
                        appPackage = CommsSmsScanPolicy.APP_KEY,
                        sourceIdentity = candidate.contact?.let { "sms:$it" },
                        verifiedChatKey = null,
                        direction = candidate.direction,
                        occurrenceId = candidate.occurrenceId,
                        redactedText = candidate.text,
                        consentPaused = consent.isPaused(),
                    )
                }
                admitted
            },
            persistPendingWatch = { ids ->
                val commsDao = db.commsEventDao()
                for (id in ids) {
                    commsDao.insertOccurrenceMarker(
                        com.familyshield.agent.data.db.SmsHarvestOccurrenceEntity(
                            stage = "pending_outbound",
                            occurrenceId = id.toString(),
                            committedAtMs = now,
                        ),
                    )
                }
                commsDao.pruneOccurrenceMarkers(
                    stage = "pending_outbound",
                    keep = CommsSmsScanPolicy.MAX_PENDING_OUTBOUND_WATCH,
                    maxPrunableTs = Long.MAX_VALUE,
                )
            },
            commitWatermark = { watermark ->
                db.agentStateDao().set(AgentStateEntity(KEY_SMS_WATERMARK, watermark))
            },
            removePendingWatch = { ids ->
                db.commsEventDao().removePendingOutboundWatch(ids.map { it.toString() })
            },
            pruneCommittedMarkers = { maxPrunableTs ->
                db.commsEventDao().pruneOccurrenceMarkers(
                    stage = "insights",
                    keep = CommsSmsHarvestCommitter.DEFAULT_MARKER_RETENTION,
                    maxPrunableTs = maxPrunableTs,
                )
                db.pendingScanDao().pruneOccurrenceMarkers(
                    stage = "scan",
                    keep = CommsSmsHarvestCommitter.DEFAULT_MARKER_RETENTION,
                    maxPrunableTs = maxPrunableTs,
                )
            },
        )
        deleteIfEndedMeanwhile()
        // Issue #264 (F1): recording the identities is what makes "import once" true rather than "import
        // every five minutes". Written only after the harvest committed cleanly so a failed scan admission
        // retries future rows too.
        if (outcome.watermarkCommitted && futureSeenChanged) settings.setFutureSmsSeen(futureSeen)
        if (outcome.watermarkCommitted) listBegins()
    }

    private suspend fun persist(events: List<CommsEventEntity>, newest: Long, watermarkKey: String, now: Long) {
        if (events.isEmpty()) {
            if (newest > 0L) db.agentStateDao().set(AgentStateEntity(watermarkKey, newest))
            return
        }
        val dao = db.commsEventDao()
        for (event in events) {
            dao.insert(event)
            maybeAlertUnknownContact(event.number, now, event.consentPeriod, event.planVersion)
        }
        db.agentStateDao().set(AgentStateEntity(watermarkKey, newest))
    }

    /** Uploads all buffered comms events; the Room table is cleared only on success. */
    override suspend fun flush() {
        commsMutex.withLock { if (gate.ended()) db.commsEventDao().clear() else db.commsEventDao().deleteReadUpTo(gate.tooOldAt()) }
        if (gate.ended() || !settings.isSignAndUploadAllowed()) return
        val deviceId = settings.deviceId() ?: return
        // Issue #229: the same mutex as a harvest — otherwise `all()` + `clear()` can drop a row a
        // concurrent harvest inserted between them, and its watermark has already moved past it.
        commsMutex.withLock {
            val dao = db.commsEventDao()
            val scope = (settings.resolveScanScopeDecision() as? ScanScopeDecision.Value)?.scope ?: return@withLock
            if (PairingClassifier.enrollmentScope(settings.childId().orEmpty(), deviceId) != scope) return@withLock
            notePairing(scope)
            noteConsentState(db.agentStateDao())
            dao.deleteOtherScopes(scope)
            if (gate.paused()) return@withLock // ADR-0094 §6: the rows wait, but they keep getting older
            if (closeListIfOff()) return@withLock
            // Rules not loaded yet on a phone that was just updated: whose rows these are is not known yet, so they wait.
            if (db.agentStateDao().get(KEY_LIST_BEGUN) != 1L) return@withLock
            try {
                InParts<CommsEventEntity>(
                    max = MAX_EVENTS_PER_REQUEST,
                    post = { events -> api.postActivityEvents(deviceId, ActivityEventBatchDto(events.map(::toDto)), events.first().planVersion) },
                    settle = { events -> dao.delete(events.map { it.id }) },
                    mayContinue = { gate.maySend() && listOn() && isPresentPairing(scope) },
                    mayGo = { gate.isYoung(it.readAt) },
                    together = { it.planVersion },
                ).send(dao.all())
            } catch (e: CancellationException) {
                throw e // NOTE: never swallow coroutine cancellation
            } catch (e: Exception) {
                Log.w(TAG, "comms flush failed; events kept for next round", e)
            }
        }
    }

    private fun toDto(e: CommsEventEntity) = ActivityEventDto(
        type = e.type,
        // Issue #260: send the row's own time. The server stamps "now" when this is
        // absent, which dated a whole batch to the flush and made an offline phone
        // report hours of calls at the moment it reconnected.
        ts = CommsEventTimestamps.isoUtc(e.timestamp),
        payload = CommsPayloadPolicy.payloadFor(e),
        consentPeriod = e.consentPeriod,
    )

    /**
     * Roadmap 4.5: one WhatsApp call row, buffered in the same table — and behind the same mutex — as the call
     * log, so [flush] uploads it on its next round like any other row.
     *
     * The mutex is not ceremony: [flush] reads the table and then clears it, so a row inserted between those two
     * steps would be deleted before it was uploaded (issue #229). The row is dated to when the call **started**,
     * never to now — a phone that was offline for an hour must not report an hour of calls at reconnection
     * (issue #260). Consent is checked here as well as in the service: a withdrawal that lands between the
     * notification and this write must leave nothing behind (ADR-0008 §3).
     */
    fun recordCall(call: WhatsAppCallPolicy.Call, nowMs: Long) {
        val timestamp = if (call.startMs > 0L) call.startMs else nowMs
        val epoch = consent.pauseEpoch()
        val owner = settings.ownerForNewRowSync() ?: return
        val readAt = gate.now()
        scope.launch {
            commsMutex.withLock {
                if (consent.isPaused() || !listOn() || closeListIfOff() || !mayStore(epoch, owner)) return@withLock
                db.commsEventDao().insert(
                    CommsEventEntity(
                        type = "call",
                        // WhatsApp gives a name and no number; the parent app renders this field as the label.
                        number = call.contact,
                        direction = call.direction,
                        durationSec = call.durationSec?.toInt(),
                        timestamp = timestamp,
                        source = WhatsAppCallPolicy.SOURCE,
                        durationApprox = call.durationApprox,
                    ).ownedBy(owner, readAt),
                )
                deleteIfEndedMeanwhile()
            }
        }
    }

    /** Feature #27: at most one unknown_contact alert per hour per unknown number (allowlist non-empty). */
    private suspend fun maybeAlertUnknownContact(number: String, nowMs: Long, period: String?, planVersion: Int?) {
        if (!listOn()) return
        val digits = Allowlist.normalizeNumber(number)
        if (digits.length < Allowlist.MIN_NUMBER_DIGITS) return
        if (!Allowlist.isUnknownContact(number, rules.contactAllowlist())) return
        val last = lastAlertAt[digits]
        if (last != null && nowMs - last < ALERT_THROTTLE_MS) return
        lastAlertAt[digits] = nowMs
        val childId = settings.childId() ?: return
        runCatching {
            api.postInternalAlert(
                AlertDto(
                    childId = childId,
                    deviceId = settings.deviceId(),
                    severity = "info",
                    category = "unknown_contact",
                    title = "Unknown contact",
                    body = "Child contacted/received from $digits",
                    metadata = mapOf("contact" to digits),
                    consentPeriod = period,
                ),
                planVersion,
            )
        }
    }

    private fun smsDirection(type: Int): String = when (type) {
        Telephony.Sms.MESSAGE_TYPE_INBOX -> "incoming"
        Telephony.Sms.MESSAGE_TYPE_SENT -> "outgoing"
        else -> "other"
    }

    companion object {
        private const val TAG = "CommsLogger"

        internal fun callDirection(type: Int): String = when (type) {
            CallLog.Calls.INCOMING_TYPE -> "incoming"
            CallLog.Calls.OUTGOING_TYPE -> "outgoing"
            CallLog.Calls.MISSED_TYPE -> "missed"
            else -> "other"
        }

        /** In-process flush cadence (the 15-min TelemetryWorker is the reboot-proof backstop). */
        const val FLUSH_PERIOD_MS: Long = 5 * 60_000L

        /** Min delay between unknown_contact alerts for the same number. */
        const val ALERT_THROTTLE_MS: Long = 60 * 60_000L

        /** The newest `CallLog._ID` already read (issue #260); `DATE` is no longer the call watermark. */
        private const val KEY_CALL_ID_WATERMARK = "comms_call_id_watermark"

        /** Kept for the one-time upgrade from the `DATE` watermark and as the consent-reset ceiling. */
        private const val KEY_CALL_WATERMARK = "comms_call_watermark"
        private const val KEY_SMS_WATERMARK = "comms_sms_watermark"

        /** Issue #229: when each stream was first allowed; a read never goes below this. */
        private const val KEY_CALL_SINCE = "comms_call_since"
        private const val KEY_SMS_SINCE = "comms_sms_since"

        /** Issue #264 (F1/D2): the newest SMS id when the SMS window opened, and the future rows seen. */
        private const val KEY_SMS_ID_FLOOR = "comms_sms_id_floor"

        /** #1372: 1 once this version has begun the list, so nothing that waits is from before the yes. */
        private const val KEY_LIST_BEGUN = "comms_list_begun"

        /** #1372: 1 once the parent's list has its beginning, 0 while it is off. One per stream, like the permissions. */
        private const val KEY_CALL_LIST_OPEN = "comms_call_list_open"
        private const val KEY_SMS_LIST_OPEN = "comms_sms_list_open"

        /** #1372: 0 once neither the list nor the check for signs of danger wants the texts. */
        private const val KEY_SMS_READING = "comms_sms_reading"

        /** Issue #229: a withdrawal was observed; the next grant restarts the window at the grant. */
        private const val KEY_CONSENT_EPOCH = "comms_consent_epoch"
        private const val KEY_PAIRING = "comms_pairing"
        private const val MAX_EVENTS_PER_REQUEST = 500
        private val CALL_KEYS = setOf(KEY_CALL_ID_WATERMARK, KEY_CALL_WATERMARK, KEY_CALL_SINCE)
    }
}
