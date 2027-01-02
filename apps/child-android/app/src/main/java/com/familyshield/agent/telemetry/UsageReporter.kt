package com.familyshield.agent.telemetry

import android.Manifest
import android.app.usage.UsageStatsManager
import android.content.Context
import android.content.pm.PackageManager
import android.os.BatteryManager
import android.os.Build
import android.os.PowerManager
import android.os.SystemClock
import android.util.Log
import androidx.core.content.ContextCompat
import com.familyshield.agent.capabilities.CapabilityReporter
import com.familyshield.agent.capabilities.CapabilityUploadPolicy
import com.familyshield.agent.comms.CommsConsentPolicy
import com.familyshield.agent.comms.CommsWatermarkPolicy
import com.familyshield.agent.data.AgentSettings
import com.familyshield.agent.data.ConsentPolicy
import com.familyshield.agent.data.ConsentState
import com.familyshield.agent.data.RowOwner
import com.familyshield.agent.data.WaitingClock
import com.familyshield.agent.data.WaitingGate
import com.familyshield.agent.data.RuleRepository
import com.familyshield.agent.data.db.AgentStateEntity
import com.familyshield.agent.data.db.FamilyShieldDatabase
import com.familyshield.agent.data.db.UsageEventEntity
import com.familyshield.agent.data.ownedBy
import com.familyshield.agent.data.pairingMark
import com.familyshield.agent.network.ApiService
import com.familyshield.agent.network.dto.ActivityEventBatchDto
import com.familyshield.agent.network.dto.AlertDto
import com.familyshield.agent.network.dto.AppUsageDto
import com.familyshield.agent.network.dto.TelemetryDto
import com.familyshield.agent.setup.AppInfoSharing
import com.familyshield.agent.setup.PairingClassifier
import com.familyshield.agent.setup.ScanScopeDecision
import dagger.hilt.android.qualifiers.ApplicationContext
import java.time.LocalDate
import java.time.ZoneId
import java.util.concurrent.ConcurrentLinkedQueue
import javax.inject.Inject
import javax.inject.Singleton
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock

/**
 * Records foreground-app transitions (Room `usage_events`) and periodically aggregates
 * per-app minutes, total minutes and an unlock counter into POST /v1/devices/<id>/telemetry.
 * Minutes are computed from consecutive event gaps accumulated in milliseconds, capped at 5 min
 * per gap, with the sub-minute remainder carried into the next window (#276). A UsageStatsManager
 * backfill runs behind try/catch because the PACKAGE_USAGE_STATS permission is not guaranteed.
 * Also posts the Feature #29 live-activity app_usage event from the LocationService 60 s loop.
 */
@Singleton
class UsageReporter @Inject constructor(
    @ApplicationContext private val context: Context,
    private val db: FamilyShieldDatabase,
    private val api: ApiService,
    private val settings: AgentSettings,
    private val rules: RuleRepository,
    private val consent: ConsentState,
    private val capabilities: CapabilityReporter,
) {
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)

    /** Test seam, see [WaitingClock]. */
    internal var waitingClock: () -> Long = { WaitingClock.get(context).now() }
    private val gate = WaitingGate({ waitingClock() }, { consent.isPaused() }, { consent.removalReleased() })
    private val waiting = WaitingUsage(db, settings, gate)
    private val uploadMutex = Mutex()

    /** The newest mark of a pause or its end on its way to the database, after the ones before it. */
    @Volatile private var marking: Job? = null

    @Volatile private var lastPkg: String? = null
    @Volatile private var lastTs: Long = 0L
    @Volatile private var activeForegroundPkg: String? = null
    @Volatile private var lastUploadElapsedMs: Long = 0L
    /** When each opening of the phone was read, on the waiting clock: they wait no longer than the rest (ADR-0094). */
    private val unlocks = ConcurrentLinkedQueue<Long>()

    init {
        // Karim 23 Nov test: a parent's rule change showed "pending on the phone" long after the phone had
        // applied it, because the applied version only rode the 15-minute periodic upload (which WorkManager
        // can defer further). Every successful refresh — a `rules_updated` command, the worker, a consent
        // re-grant — now tells the server at once, one request per new version.
        rules.addRulesChangedListener { scope.launch { reportAppliedRulesIfChanged() } }
        // #1554: the moment a free enforcement screen (block, lock, ...) resumes, end the open interval, so an
        // accessibility event that raced ahead of onResume can't leave the bucket running behind the block screen.
        EnforcementScreenTracker.setOnFreeScreenShown { ts -> recordOwnWindow(ts) }
        consent.addListener { paused ->
            val atMs = if (paused) System.currentTimeMillis() else consent.resumedAtMs()
            val before = marking
            marking = scope.launch {
                before?.join()
                runCatching { waiting.mark(paused, atMs) }
            }
        }
    }

    /** Records one foreground transition at [ts] (epoch millis); safe to call on the main thread. */
    fun recordForeground(pkg: String, ts: Long) {
        if (!ScreenOnUsagePolicy.shouldCountScreenTime(isScreenInteractive(), isKeyguardLocked())) {
            // #1442 (Ahmed 7369995060, Claude 7370842824): screen-off or lock-screen events
            // (e.g. `com.android.systemui` wakes) must close any open interval and never open a new one.
            activeForegroundPkg = null
            recordOwnWindow(ts)
            return
        }
        val prevPkg = lastPkg
        val prevTs = lastTs
        lastPkg = pkg
        lastTs = ts
        activeForegroundPkg = pkg
        // Issue #265: the foreground package is still tracked while paused -- the lock overlay's "what
        // is open now" and the live-activity payload read it, and that is not collection.
        if (consent.isPaused()) return
        // `rules.onForegroundEvent` is NOT enforcement: `RuleRepository.decide` returns ALLOW while
        // consent is paused, so it only feeds the daily minute counter (`UsageCounters`, which saves to
        // settings). Calling it while paused credited the withdrawn window to the app that was open, and
        // the first live-activity post after a re-grant then reported those minutes as today's total
        // (#266 review, D1). The most that can still leak is one open gap, capped at
        // `UsageCounters.MAX_GAP_MINUTES` (5).
        rules.onForegroundEvent(pkg, ts)
        // NOTE: the accessibility stream has no screen-on/off events, so a "new session"
        // (counted as an unlock) is a package change or the first event after a >60 s gap.
        if (prevPkg == null || prevPkg != pkg || ts - prevTs > 60_000L) {
            unlocks += waitingClock()
        }
        val owner = settings.ownerForNewRowSync() ?: return
        scope.launch {
            db.usageEventDao().insert(UsageEventEntity(packageId = pkg, timestamp = ts).ownedBy(owner, waitingClock()))
            if (shouldFlushActiveSession(SystemClock.elapsedRealtime(), lastUploadElapsedMs)) {
                aggregateAndUpload()
            }
            // #1066 B: after the accounting, so a slow alert POST cannot delay the upload that the
            // parent's screen-time view depends on.
            reportFirstUseIfNeeded(pkg, owner.consentPeriod)
        }
    }

    /**
     * #1066 B: the first foreground use of a package the agent has never seen raises one
     * `app_first_used` alert, once per package for the life of the install.
     *
     * The decision is [AppFirstUsedPolicy]; this is the Android edge. The package joins the seen set
     * only after the POST was accepted, so a failed alert is retried on the next foreground instead of
     * being lost — the package-keyed dedupe key keeps a retried observation to one server-side row.
     */
    private suspend fun reportFirstUseIfNeeded(packageId: String, period: String?) {
        if (!settings.appInfoShared()) {
            // #442: remembered on the phone, so it is not reported as new after a later Agree.
            if (settings.firstUseSeeded() && packageId !in settings.firstUseSeen()) settings.addFirstUseSeen(packageId)
            return
        }
        val action = AppFirstUsedPolicy.decide(
            packageId = packageId,
            selfPackage = context.packageName,
            seeded = settings.firstUseSeeded(),
            alreadySeen = packageId in settings.firstUseSeen(),
            // #1066 (Fable QA 7626097326 / ADR-0021): the seed reads `getInstalledPackages(0)`, which returns
            // launcher-visible apps, while the foreground stream also sees the permission dialog, the share
            // sheet, the package installer and OEM overlays. Those have no launcher entry, so they are not an
            // app the child opened — remember them silently instead of paging the parent with no name to show.
            launchable = AppFirstUsedPolicy.isLaunchable(
                runCatching { context.packageManager.getLaunchIntentForPackage(packageId) }.getOrNull(),
            ),
        )
        if (action == AppFirstUsedPolicy.FirstUseAction.REMEMBER_SILENTLY) {
            // Nothing to post and nothing can fail, so remembering here cannot lose an alert.
            settings.addFirstUseSeen(packageId)
            return
        }
        if (action != AppFirstUsedPolicy.FirstUseAction.ALERT) return
        val childId = settings.childId() ?: return
        // #1066 E blocker (Neon, adcfca98 finding 2): the label, or nothing. PackageManager returns the
        // package id for an APK with no `android:label`, and a lookup error used to fall back to it — which
        // defeats the server's NoName sentence and puts a package id in front of the parent. The Bureau's
        // rule is that `{app}` is the label, never the package id, so an unusable label is dropped here and
        // the server sends the NoName line instead.
        val appLabel = AppLabelPolicy.labelOrNull(
            raw = runCatching {
                val info = context.packageManager.getApplicationInfo(packageId, 0)
                context.packageManager.getApplicationLabel(info).toString()
            }.getOrNull(),
            packageId = packageId,
        )
        runCatching {
            api.postInternalAlert(
                AlertDto(
                    childId = childId,
                    deviceId = settings.deviceId(),
                    severity = "info",
                    category = "app_first_used",
                    title = "New app used for the first time",
                    body = if (appLabel != null) {
                        "$appLabel was opened for the first time on this device"
                    } else {
                        "A new app was opened for the first time on this device"
                    },
                    metadata = buildMap {
                        put("packageId", packageId)
                        if (appLabel != null) put("appName", appLabel)
                    },
                    dedupeKey = AppFirstUsedPolicy.dedupeKey(packageId),
                    consentPeriod = period,
                ),
            )
        }.onSuccess {
            // Only on success: a failed POST must leave the package unseen so the next foreground retries.
            settings.addFirstUseSeen(packageId)
        }.onFailure {
            Log.w(TAG, "first-use alert failed for $packageId")
        }
    }

    /**
     * Records that the agent's own window is in front at [ts] (issue #284).
     *
     * `AccessibilityMonitorService` drops our own package on purpose — deciding from it is how the
     * overlay ended up over the launcher (#165) — so before this nothing closed the blocked app's
     * interval. The next recorded event charged the whole stay on "This app is blocked by your parent"
     * to the app behind it, capped at 5 min per gap, in both counters a parent sees: the daily limits
     * and the screen-time report. Measured on the Flip4: 103 s on a bedtime screen charged My Files
     * 103 s, and a 1-minute limit fired 0.9 s after the app was opened, on minutes it never had.
     *
     * [lastPkg] and the unlock counter are deliberately untouched: the lock overlay's "what is open
     * now" and the live-activity payload must keep naming the app behind the overlay. Only the
     * accounting learns that the blocked app has stopped being used.
     */
    fun recordOwnWindow(ts: Long) {
        activeForegroundPkg = null
        // Same gate as [recordForeground]: a withdrawn window is not collected, and the counters are
        // not advanced while paused (ADR-0008 §3, #266 review D1).
        if (consent.isPaused()) return
        rules.onForegroundEnded(ts)
        val own = context.packageName
        // The event is what closes the gap in the upload path: without a row there, the blocked app's
        // next event would still own the whole stay in `computePerAppMinutes`.
        val owner = settings.ownerForNewRowSync() ?: return
        scope.launch { db.usageEventDao().insert(UsageEventEntity(packageId = own, timestamp = ts).ownedBy(owner, waitingClock())) }
    }

    /** Aggregates the usage since the last successful run and uploads the delta; no-op without a device id. */
    suspend fun aggregateAndUpload(): Unit = uploadMutex.withLock {
        marking?.join()
        waiting.deleteTooOld() // whatever stops the upload below
        unlocks.removeIf { gate.ended() || !gate.isYoung(it) }
        if (!settings.isSignAndUploadAllowed()) return@withLock
        val pairing = (settings.resolveScanScopeDecision() as? ScanScopeDecision.Value)?.scope ?: return@withLock
        val deviceId = settings.deviceId() ?: return@withLock
        if (PairingClassifier.enrollmentScope(settings.childId().orEmpty(), deviceId) != pairing) return@withLock
        val dao = db.usageEventDao()
        val stateDao = db.agentStateDao()
        if (stateDao.get(KEY_PAIRING) != pairingMark(pairing)) {
            // The first upload of this pairing: what was counted before belongs to an earlier one, or nobody knows to whom.
            dao.deleteOtherScopes(pairing)
            val now = System.currentTimeMillis()
            dropUsageBefore(minOf(settings.pairedAtMs() ?: now, now))
            stateDao.set(AgentStateEntity(KEY_PAIRING, pairingMark(pairing))) // last, so a stop before it repeats this
        }
        // Issue #265: the same epoch rule the comms streams use (#257), not a copy of it. While consent
        // is withdrawn this returns null and nothing moves; at the first upload after a re-grant it
        // returns the moment the phone learned consent came back. What was counted before the pause waits on
        // (ADR-0094) and goes out below, apart from what came after it; the pause itself is counted for nobody.
        val epoch = consent.pauseEpoch()
        val storedEpoch = CommsWatermarkPolicy.normalize(stateDao.get(KEY_CONSENT_EPOCH))
        CommsConsentPolicy.resetTo(
            storedEpoch = storedEpoch,
            epoch = epoch,
            paused = consent.isPaused(),
            resumedAtMs = consent.resumedAtMs(),
        )?.let { restartFrom ->
            waiting.markResumeIfMissing(restartFrom)
            // Issue #267: a re-grant establishes a UsageStats baseline instead of adding anything, so the
            // withdrawn window and the morning before the grant are excluded rather than uploaded — this
            // replaces the "skip the backfill on a re-grant day" rule from #266.
            restartUsageStats()
            // Without a settings period nothing tells whether consent was given anew, see `deferredBackfillState`.
            if (settings.consentPeriodSync() == null) settings.setDeferredBackfill(null, emptyMap())
            stateDao.set(AgentStateEntity(KEY_CONSENT_EPOCH, epoch)) // last, so a stop before it repeats this
        }
        if (consent.isPaused()) return@withLock // ADR-0008 §3: no telemetry while consent is withdrawn
        if (!settings.appInfoShared()) {
            // #442: no Agree, no usage. What was counted is dropped here, and the check-in goes on without it.
            dropUsageBefore(System.currentTimeMillis())
            postCheckInWithoutUsage(deviceId)
            return@withLock
        }
        val agreedAt = AppInfoSharing.agreedAtMs(context)
        if ((stateDao.get(KEY_WATERMARK) ?: 0L) < agreedAt) dropUsageBefore(agreedAt)
        // Consent was withdrawn and given again, and the phone never saw the withdrawal: the server counts nothing from
        // before it, so it must not share a window with what came after.
        settings.consentPeriodSync()?.let { dao.newestOfOtherPeriod(it) }?.let { dropUsageBefore(it + 1) }
        val windowEnd = System.currentTimeMillis()
        val watermark = stateDao.get(KEY_WATERMARK) ?: dao.oldestTimestamp() ?: windowEnd.also {
            stateDao.set(AgentStateEntity(KEY_WATERMARK, it))
        }
        val zoneId = ZoneId.systemDefault()
        val owner = RowOwner(pairing, settings.consentPeriodSync(), settings.planVersionSync())
        val opened = generateSequence { unlocks.poll() }.toList()
        var lastEvents: List<UsageEventEntity> = emptyList()
        var beforePause = false
        var unlocksDelivered = false
        var stagedBackfillCommit: PendingBackfillCommit? = null

        val coordinator = UsageTelemetryBatchCoordinator(
            zoneIdProvider = { zoneId },
            ownPackage = context.packageName,
            readEvents = { fromMs, endMs ->
                waiting.read(fromMs, endMs, context.packageName).also { lastEvents = it }
            },
            readPendingBatchJson = { settings.pendingUsageBatchJson() },
            writePendingBatchJson = { settings.setPendingUsageBatchJson(it) },
            buildBatchOverride = { events, fromMs, endMs, tz, carried, carriedDay ->
                stagedBackfillCommit = null
                // Only when it is the same for every event; else the server goes by the window's own time.
                val period = events.map { it.consentPeriod }.distinct().singleOrNull()
                val split = splitUsageAcrossMidnight(
                    events,
                    windowStartMs = fromMs,
                    windowEndMs = endMs,
                    zoneId = tz,
                    ownPackage = context.packageName,
                    carriedMs = carried,
                    carriedRemainderDay = carriedDay,
                )
                val batch = if (!split.hasMoreWindows && !beforePause) {
                    val todayDate = java.time.Instant.ofEpochMilli(endMs).atZone(tz).toLocalDate().toString()
                    val hasTodayEventWindow = split.windows.any { it.childLocalDate == todayDate }
                    val backfillMap = HashMap<String, Int>()
                    var snapshotBucket: Long? = null
                    var snapshotTotals: Map<String, Int>? = null
                    backfillFromUsageStats(
                        perApp = backfillMap,
                        eventPackages = split.eventPackages,
                        persistSnapshot = false,
                        onSnapshotReady = { bucket, totals ->
                            snapshotBucket = bucket
                            snapshotTotals = totals
                        },
                    )
                    val (storedDeferredDay, storedDeferred) = settings.deferredBackfillState()
                    val resolved = UsageStatsDelta.resolveDeferredBackfill(
                        existingDay = storedDeferredDay,
                        existingDeferred = storedDeferred,
                        todayLocalDate = todayDate,
                        freshBackfill = backfillMap,
                        hasTodayEventWindow = hasTodayEventWindow,
                        eventPackages = split.eventPackages,
                    )
                    stagedBackfillCommit = PendingBackfillCommit(
                        snapshotBucket = snapshotBucket,
                        snapshotTotals = snapshotTotals,
                        deferredDay = resolved.nextDeferredDay,
                        deferredPerApp = resolved.nextDeferredPerApp,
                    )
                    appendTodayBackfill(split, fromMs, endMs, todayDate, resolved.attachedPerApp, resolved.attachedMinutes)
                } else {
                    split
                }
                waiting.withReadTimes(
                    batch.copy(
                        windows = batch.windows.map { it.copy(consentPeriod = period) },
                        planVersion = waiting.planVersionOf(events, owner.planVersion),
                    ),
                    events, carried.isNotEmpty(),
                )
            },
            persistBuiltBatch = { _, encodedPendingJson ->
                val commit = stagedBackfillCommit
                stagedBackfillCommit = null
                settings.commitUsageBatchTransition(
                    pendingBatchJson = encodedPendingJson,
                    snapshotBucket = commit?.snapshotBucket,
                    snapshotTotals = commit?.snapshotTotals,
                    deferredDay = commit?.deferredDay,
                    deferredPerApp = commit?.deferredPerApp,
                )
            },
            postBatch = { batch, currentChildLocalDate ->
                if (!waiting.mayGo(batch) || settings.ownerForNewRowSync()?.scope != pairing) throw NotNow()
                val grant = currentLocationGrant()
                // Issue #475: the applied rules version rides every telemetry upload, beside the grant report.
                val appliedRules = settings.appliedRulesVersion()
                val report = capabilities.report()
                val legacyAppUsage = batch.legacyAppUsage
                    .filter { dto ->
                        val pkg = dto.packageId
                        dto.minutes > 0 &&
                            pkg != com.familyshield.agent.enforcement.EssentialPackages.SCREEN_ON_HOME_BUCKET &&
                            pkg != TOTAL_USAGE_REMAINDER_KEY
                    }
                // Always POST: even idle, batteryPct is the device heartbeat that keeps lastSeen/battery fresh.
                // #1729 Q3: send BOTH usageWindows and legacy top-level fields so older APIs keep working
                // while upgraded APIs ingest exclusively from usageWindows when non-empty.
                api.postTelemetry(
                    deviceId,
                    TelemetryDto(
                        appUsage = legacyAppUsage,
                        totalMinutes = batch.legacyTotalMinutes,
                        unlockCount = if (unlocksDelivered) 0 else opened.size,
                        batteryPct = currentBatteryPct(),
                        locationGrant = grant,
                        appliedRulesVersion = appliedRules,
                        capabilities = report,
                        bootedAt = BootClock.bootedAtIsoNow(),
                        bootCount = BootClock.bootCountNow(context),
                        childLocalDate = currentChildLocalDate,
                        usageWindows = batch.windows.takeIf { it.isNotEmpty() },
                        appInfoShared = true,
                    ),
                    batch.planVersion,
                )
                Log.i(
                    TAG,
                    UsageUploadLogFormatter.format(
                        uploadedAt = java.time.Instant.now(),
                        childLocalDate = currentChildLocalDate,
                        eventMinutes = batch.eventTotalMinutes,
                        backfillMinutes = batch.backfillMinutes,
                        uploadedTotalMinutes = batch.legacyTotalMinutes,
                        handsetCounterMinutes = rules.totalMinutesUsedToday(),
                        windowCount = batch.windows.size,
                    ),
                )
                unlocksDelivered = true
                lastUploadElapsedMs = SystemClock.elapsedRealtime()
                // Issue #221: the periodic upload also counts as a report, so the expedited path does not
                // re-send the same value on the next resume.
                settings.recordReportedLocationGrant(grant)
                // #535 review (point 5): and so does the capability report — otherwise a change this upload just
                // carried is uploaded a second time by the next resume.
                recordCapabilities(report)
                // Karim 23 Nov: the periodic upload carried the applied version, so an immediate report of the
                // same version is not needed.
                appliedRules?.let { settings.recordReportedAppliedRulesVersion(it) }
            },
            onBatchCommitted = { batch ->
                // NOTE: watermark moves only on 2xx success...
                dao.deleteOlderThan(batch.batchEndMs)
                if (batch.hasMoreWindows) {
                    batch.continuationPkgAtBatchEnd?.let { pkg ->
                        if (dao.since(batch.batchEndMs).none { it.timestamp == batch.batchEndMs }) {
                            dao.insert(UsageEventEntity(packageId = pkg, timestamp = batch.batchEndMs).ownedBy(owner, waitingClock()))
                        }
                    }
                } else if (!beforePause && dao.since(batch.batchEndMs).isEmpty()) {
                    continuationPackage(
                        events = lastEvents,
                        ownPackage = context.packageName,
                        activeForegroundPkg = activeForegroundPkg,
                        screenInteractive = isScreenInteractive(),
                        consentPaused = consent.isPaused(),
                    )?.let { pkg ->
                        dao.insert(UsageEventEntity(packageId = pkg, timestamp = batch.batchEndMs).ownedBy(owner, waitingClock()))
                    }
                }
                stateDao.set(AgentStateEntity(KEY_WATERMARK, batch.batchEndMs))
                // Issue #276 / #1442 / #1729: sub-minute remainders move with the watermark and carry their day
                // so a local midnight boundary resets carried sub-minute remainders cleanly.
                waiting.rememberRemainder(batch)
                settings.setUsageRemainderMs(batch.finalRemainderMap, batch.finalRemainderDay)
            },
        )

        try {
            while (true) {
                val pause = waiting.firstPause() ?: break
                beforePause = true
                if (pause.hasUsage) {
                    coordinator.flush(
                        windowStartMs = pause.startMs,
                        nowMs = windowEnd,
                        carriedMs = settings.usageRemainderMs(),
                        carriedRemainderDay = settings.usageRemainderDay(),
                        endMs = pause.endMs,
                    )
                    // More days than one flush sends: the rest goes with the next upload.
                    if ((stateDao.get(KEY_WATERMARK) ?: 0L) < pause.endMs) return@withLock
                }
                waiting.goOnAfter(pause)
            }
            beforePause = false
            coordinator.flush(
                windowStartMs = stateDao.get(KEY_WATERMARK) ?: watermark,
                nowMs = windowEnd,
                carriedMs = settings.usageRemainderMs(),
                carriedRemainderDay = settings.usageRemainderDay(),
            )
        } catch (e: CancellationException) {
            if (!unlocksDelivered) {
                unlocks += opened // ...and the unlock counter is restored on failure
            }
            throw e // NOTE: never swallow coroutine cancellation
        } catch (e: Exception) {
            if (!unlocksDelivered) {
                unlocks += opened // re-count on the next cycle
            }
        }
    }

    /** #442: forgets usage from before [startMs], with every carry that could bring it back into a later upload. */
    private suspend fun dropUsageBefore(startMs: Long) {
        settings.forgetWaitingUsage()
        restartUsageStats()
        unlocks.clear()
        // Last, because they are what the callers ask: a stop before them repeats this.
        db.usageEventDao().deleteOlderThan(startMs)
        db.agentStateDao().set(AgentStateEntity(KEY_WATERMARK, startMs))
    }

    /** What Android has counted until now is never added to an upload. */
    private suspend fun restartUsageStats() {
        // Android gave no answer: without a snapshot the next upload only records one and adds nothing. The old one
        // would credit the minutes since the last check-in.
        val totals = usageStatsTotals()
        if (totals == null) settings.clearUsageStatsSnapshot() else settings.setUsageStatsSnapshot(totals.first, totals.second)
    }

    /** A pause, an end or a new pairing came up during the upload, or a window ran out of time: it stays off the wire. */
    private class NotNow : Exception()

    /** #442: the regular check-in (battery, permissions, rules version) while app information is switched off. */
    private suspend fun postCheckInWithoutUsage(deviceId: String) {
        try {
            val grant = currentLocationGrant()
            val applied = settings.appliedRulesVersion()
            val report = capabilities.report()
            api.postTelemetry(
                deviceId,
                TelemetryDto(
                    appUsage = emptyList(),
                    totalMinutes = 0,
                    unlockCount = 0,
                    batteryPct = currentBatteryPct(),
                    locationGrant = grant,
                    appliedRulesVersion = applied,
                    capabilities = report,
                    bootedAt = BootClock.bootedAtIsoNow(),
                    bootCount = BootClock.bootCountNow(context),
                    appInfoShared = false,
                ),
            )
            lastUploadElapsedMs = SystemClock.elapsedRealtime()
            settings.recordReportedLocationGrant(grant)
            recordCapabilities(report)
            applied?.let { settings.recordReportedAppliedRulesVersion(it) }
        } catch (e: CancellationException) {
            throw e // NOTE: never swallow coroutine cancellation
        } catch (e: Exception) {
            Log.w(TAG, "check-in without usage failed", e)
        }
    }

    /**
     * Posts a live-activity snapshot (Feature #29) to POST /v1/devices/<id>/activity every ~60 s
     * from the LocationService flush loop: one app_usage event with the foreground package (or
     * "idle") and today's total minutes across apps. Failures are logged and swallowed.
     *
     * Roadmap 5.8 (#353): the loop calls this only while the screen is on, plus once with
     * [screenOn] false on the tick after it turns off. That last snapshot reports "idle": with the
     * screen off nothing is in front of the child, whatever the accessibility stream saw last.
     */
    suspend fun postLiveActivity(screenOn: Boolean = true) {
        val deviceId = settings.deviceId() ?: return
        // Issue #265: this had no consent check while its siblings did, so a withdrawn phone kept
        // posting the foreground app every 60 s, the server answered 428, and the stack was logged
        // once a minute. ADR-0008 decision 3 pauses collection, not just enforcement.
        if (consent.isPaused()) return
        if (!settings.appInfoShared()) return // #442: it names the open app and today's minutes
        val period = settings.consentPeriodSync()
        val event = liveActivityPayload(
            rules.minutesSnapshot(),
            if (screenOn) currentForeground() else null,
            totalMinutesOverride = AppInfoSharing.liveMinutes(context, rules.totalMinutesUsedToday()),
        )
        val liveEvent = event.copy(payload = event.payload + ("live" to true), consentPeriod = period)
        try {
            api.postActivityEvents(deviceId, ActivityEventBatchDto(listOf(liveEvent)))
        } catch (e: CancellationException) {
            throw e // NOTE: never swallow coroutine cancellation
        } catch (e: Exception) {
            // A withdrawal between the check above and the post is still the expected answer, not a
            // warning: one line at INFO, no stack, the same rule the command poll follows (#263).
            if (ConsentPolicy.httpStatusOf(e) == 428) return
            Log.w(TAG, "live activity post failed", e)
        }
    }

    /** Last foreground package recorded by the accessibility stream, or null before the first transition. */
    fun currentForeground(): String? = lastPkg

    /**
     * Local 4-minute foreground heartbeat while the screen is interactive (#830 row 5). Keeps continuous
     * video/reading sessions under [MAX_GAP_MS] without counting new unlocks, and flushes every 5 min while active.
     */
    fun recordActiveHeartbeat(ts: Long) {
        if (consent.isPaused() || !isScreenInteractive() || isKeyguardLocked()) return
        val pkg = activeForegroundPkg?.takeIf { it.isNotEmpty() && it != context.packageName } ?: return
        rules.onForegroundEvent(pkg, ts)
        val owner = settings.ownerForNewRowSync() ?: return
        scope.launch {
            db.usageEventDao().insert(UsageEventEntity(packageId = pkg, timestamp = ts).ownedBy(owner, waitingClock()))
            if (shouldFlushActiveSession(SystemClock.elapsedRealtime(), lastUploadElapsedMs)) {
                aggregateAndUpload()
            }
        }
    }

    /**
     * #1442: records unlocked screen-on time while the child is viewing OSRA Home (not an
     * enforcement overlay). Credits [com.familyshield.agent.enforcement.EssentialPackages.SCREEN_ON_HOME_BUCKET]
     * so the daily timer counts down live on OSRA Home and syncs with Parent `totalMinutes`
     * without attributing time to any blocked app (#284) or polluting Parent per-app lists.
     */
    fun recordOwnHome(ts: Long) {
        if (!ScreenOnUsagePolicy.shouldCountOwnWindow(
                className = ScreenOnUsagePolicy.CHILD_HOME_CLASS,
                paired = settings.isManagedWhenAlreadyActiveSync(),
                screenInteractive = isScreenInteractive(),
                keyguardLocked = isKeyguardLocked(),
            )
        ) {
            return
        }
        val bucket = com.familyshield.agent.enforcement.EssentialPackages.SCREEN_ON_HOME_BUCKET
        activeForegroundPkg = bucket
        if (consent.isPaused()) return
        rules.onForegroundEvent(bucket, ts)
        val owner = settings.ownerForNewRowSync() ?: return
        scope.launch {
            db.usageEventDao().insert(UsageEventEntity(packageId = bucket, timestamp = ts).ownedBy(owner, waitingClock()))
            if (shouldFlushActiveSession(SystemClock.elapsedRealtime(), lastUploadElapsedMs)) {
                aggregateAndUpload()
            }
        }
    }

    /**
     * #1442 (Ahmed's 1499 fail 4): one entry point for "an OSRA window is in front". On a paired, unlocked,
     * interactive phone it credits the device-level screen-time bucket ([recordOwnHome]); otherwise it only
     * ends the open interval ([recordOwnWindow]). Either way the app behind an overlay is not charged (#284).
     * Repeats while the bucket is already open (System UI ticks over OSRA) are dropped for [OWN_SCREEN_REPEAT_MS]:
     * the open interval keeps running, and the 4-minute heartbeat keeps it under the 5-minute gap cap.
     */
    fun recordOwnScreen(ts: Long) {
        val count = ScreenOnUsagePolicy.shouldCountOwnScreen(
            paired = settings.isManagedWhenAlreadyActiveSync(),
            screenInteractive = isScreenInteractive(),
            keyguardLocked = isKeyguardLocked(),
            freeScreenVisible = EnforcementScreenTracker.isFreeScreenVisible(),
        )
        if (count != lastOwnScreenCounted) {
            lastOwnScreenCounted = count
            Log.i(TAG, "screen-time: OSRA screen in front, counted=$count (#1442)")
        }
        if (!count) {
            recordOwnWindow(ts)
            return
        }
        val bucket = com.familyshield.agent.enforcement.EssentialPackages.SCREEN_ON_HOME_BUCKET
        if (activeForegroundPkg == bucket && (ts - lastOwnScreenCreditMs) in 0L until OWN_SCREEN_REPEAT_MS) return
        lastOwnScreenCreditMs = ts
        recordOwnHome(ts)
    }

    @Volatile private var lastOwnScreenCounted: Boolean? = null
    @Volatile private var lastOwnScreenCreditMs: Long = 0L

    /** Closes the active foreground interval at screen-off and flushes the completed session immediately (#830 row 5). */
    suspend fun onScreenOff(ts: Long) {
        activeForegroundPkg = null
        if (consent.isPaused()) return
        rules.onForegroundEnded(ts)
        db.usageEventDao().insert(UsageEventEntity(packageId = context.packageName, timestamp = ts))
        aggregateAndUpload()
    }

    private fun isScreenInteractive(): Boolean = runCatching {
        (context.getSystemService(Context.POWER_SERVICE) as? PowerManager)?.isInteractive ?: true
    }.getOrDefault(true)

    private fun isKeyguardLocked(): Boolean = runCatching {
        (context.getSystemService(Context.KEYGUARD_SERVICE) as? android.app.KeyguardManager)?.isKeyguardLocked ?: false
    }.getOrDefault(false)

    /** Current battery percentage from the system BatteryManager, or null when unknown. */
    private fun currentBatteryPct(): Int? {
        return try {
            val bm = context.getSystemService(Context.BATTERY_SERVICE) as BatteryManager
            bm.getIntProperty(BatteryManager.BATTERY_PROPERTY_CAPACITY).takeIf { it in 0..100 }
        } catch (e: Exception) {
            null
        }
    }

    /**
     * #535 review (point 5): any upload that carried a report records its fingerprint, so the change-triggered
     * path does not send the same report again on the next resume.
     *
     * Called only after the POST returned, for the same reason the change-triggered path records after its
     * POST: a failed upload must be retried, never remembered as covered.
     */
    private suspend fun recordCapabilities(report: Map<String, Any?>?) {
        report ?: return
        settings.recordReportedCapabilities(CapabilityUploadPolicy.fingerprint(report))
    }

    /**
     * ADR-0034 A2: a grant change reaches the server now, not at the next period — **one request per change**.
     *
     * A resume with nothing changed costs nothing: the fingerprint of the report is compared with the one the
     * server last accepted, and only a difference uploads. The fingerprint is recorded after a successful POST
     * for the same reason the location grant is: a failed request must be retried, not remembered as covered.
     *
     * #1108: an unchanged report is sent again only when the last accepted one is about to be too old for the server
     * to act on ([CapabilityUploadPolicy.REFRESH_AFTER_MS]).
     */
    suspend fun reportCapabilitiesIfChanged() {
        if (!settings.isSignAndUploadAllowed()) return
        val deviceId = settings.deviceId() ?: return
        if (consent.isPaused()) return // ADR-0008 §3: no telemetry while consent is withdrawn
        val report = capabilities.report() ?: return
        val fingerprint = CapabilityUploadPolicy.fingerprint(report)
        if (!CapabilityUploadPolicy.shouldUploadOnResume(
                fingerprint = fingerprint,
                lastFingerprint = settings.reportedCapabilities(),
                lastAcceptedAtMs = settings.reportedCapabilitiesAtMs(),
                nowMs = System.currentTimeMillis(),
            )
        ) {
            return
        }
        postCapabilities(deviceId, report)
    }

    /**
     * ADR-0098: the same report, sent also when nothing changed since the last one. The server leaves Device admin out for
     * 10 minutes while a parent sets the battery, and looks at it again only when a report arrives. False means: try again.
     */
    suspend fun reportCapabilities(): Boolean {
        if (!settings.isSignAndUploadAllowed()) return true
        val deviceId = settings.deviceId() ?: return true
        if (consent.isPaused()) return true
        return postCapabilities(deviceId, capabilities.report() ?: return true)
    }

    private suspend fun postCapabilities(deviceId: String, report: Map<String, Any?>): Boolean {
        val fingerprint = CapabilityUploadPolicy.fingerprint(report)
        return try {
            api.postTelemetry(
                deviceId,
                TelemetryDto(
                    appUsage = emptyList(),
                    totalMinutes = 0,
                    unlockCount = 0,
                    batteryPct = currentBatteryPct(),
                    locationGrant = currentLocationGrant(),
                    appliedRulesVersion = settings.appliedRulesVersion(),
                    capabilities = report,
                    bootedAt = BootClock.bootedAtIsoNow(),
                    bootCount = BootClock.bootCountNow(context),
                    appInfoShared = settings.appInfoShared(),
                ),
            )
            settings.recordReportedCapabilities(fingerprint)
            true
        } catch (e: CancellationException) {
            throw e // NOTE: never swallow coroutine cancellation
        } catch (e: Exception) {
            // Left unrecorded on purpose: the next resume retries with the same report.
            Log.w(TAG, "capability report failed", e)
            false
        }
    }

    /**
     * Karim 23 Nov: report the applied rules version as soon as it changes, so the parent's "pending on the
     * phone" banner clears within seconds of the phone applying the rules instead of at the next periodic
     * upload. Recorded only after a successful POST: a failed request is retried by the next refresh or by the
     * periodic upload, which carries the version too.
     */
    suspend fun reportAppliedRulesIfChanged() {
        if (!settings.isSignAndUploadAllowed()) return
        val deviceId = settings.deviceId() ?: return
        if (consent.isPaused()) return // ADR-0008 §3: no telemetry while consent is withdrawn
        val applied = settings.appliedRulesVersion()
        if (!AppliedRulesReportPolicy.shouldReport(applied, settings.reportedAppliedRulesVersion())) return
        try {
            val report = capabilities.report()
            api.postTelemetry(
                deviceId,
                TelemetryDto(
                    appUsage = emptyList(),
                    totalMinutes = 0,
                    unlockCount = 0,
                    batteryPct = currentBatteryPct(),
                    locationGrant = currentLocationGrant(),
                    appliedRulesVersion = applied,
                    capabilities = report,
                    bootedAt = BootClock.bootedAtIsoNow(),
                    bootCount = BootClock.bootCountNow(context),
                    appInfoShared = settings.appInfoShared(),
                ),
            )
            settings.recordReportedAppliedRulesVersion(applied!!)
            recordCapabilities(report)
        } catch (e: CancellationException) {
            throw e // NOTE: never swallow coroutine cancellation
        } catch (e: Exception) {
            // Left unrecorded on purpose: the next refresh or periodic upload retries.
            Log.w(TAG, "applied rules report failed", e)
        }
    }

    /**
     * Issue #221 (D1 follow-up): upload the grant immediately when it changed, independent of usage.
     *
     * The periodic path ([aggregateAndUpload]) returns early while there are no usage events, so on a
     * phone without accessibility the server could go a long time without learning that location was
     * granted — and refuse a Locate the phone could have answered. Called from the pairing screen's
     * resume and from the location-permission callbacks.
     */
    suspend fun reportLocationGrantIfChanged() {
        if (!settings.isSignAndUploadAllowed()) return
        val deviceId = settings.deviceId() ?: return
        if (consent.isPaused()) return // ADR-0008 §3: no telemetry while consent is withdrawn
        val reporter = LocationGrantReporter(
            lastReported = { settings.reportedLocationGrant() },
            recordReported = { settings.recordReportedLocationGrant(it) },
            upload = { grant ->
                val report = capabilities.report()
                api.postTelemetry(
                    deviceId,
                    TelemetryDto(
                        appUsage = emptyList(),
                        totalMinutes = 0,
                        unlockCount = 0,
                        batteryPct = currentBatteryPct(),
                        locationGrant = grant,
                        appliedRulesVersion = settings.appliedRulesVersion(),
                        capabilities = report,
                        bootedAt = BootClock.bootedAtIsoNow(),
                        bootCount = BootClock.bootCountNow(context),
                        appInfoShared = settings.appInfoShared(),
                    ),
                )
                recordCapabilities(report)
            },
        )
        try {
            reporter.reportIfChanged(currentLocationGrant())
        } catch (e: CancellationException) {
            throw e // NOTE: never swallow coroutine cancellation
        } catch (e: Exception) {
            // Left unrecorded on purpose: the next resume retries with the same value.
            Log.w(TAG, "location grant report failed", e)
        }
    }

    /**
     * Issue #221 (D1): the location grant the server stores so it can answer a `locate_now` at once.
     * Read fresh on every tick — the parent can change the grant while the process runs, and a cached
     * value would make the server refuse (or accept) the wrong state.
     */
    private fun currentLocationGrant(): String = LocationGrantState.classify(
        hasFineLocation = granted(Manifest.permission.ACCESS_FINE_LOCATION),
        hasCoarseLocation = granted(Manifest.permission.ACCESS_COARSE_LOCATION),
        hasBackgroundLocation = granted(Manifest.permission.ACCESS_BACKGROUND_LOCATION),
        apiLevel = Build.VERSION.SDK_INT,
    )

    private fun granted(permission: String): Boolean =
        ContextCompat.checkSelfPermission(context, permission) == PackageManager.PERMISSION_GRANTED

    /**
     * Adds UsageStatsManager totals for packages missing from the event stream (best effort).
     *
     * Issue #266 review (D2): `queryUsageStats(INTERVAL_DAILY, start, now)` returns **whole buckets** —
     * the platform includes the interval a timestamp falls in, so a floor in the middle of the day does
     * not exclude the morning. And since a paused device writes no Room rows, an app used only during the
     * withdrawal looks "missing from the event stream" and its whole-day total would be added back. Both
     * are the withdrawn window reaching the parent, so the backfill is skipped entirely on a re-grant day.
     * The cost: apps the accessibility stream missed go uncounted until the next day. That is the right
     * trade — an under-count a parent can see is better than a leak they cannot.
     */
    /**
     * Issue #267: Android's per-package totals **for the current bucket**, or null without usage access.
     *
     * `INTERVAL_DAILY` returns whole buckets and rolls them at a time the device picks — measured at
     * 20:07 on the Flip4, not local midnight — so the query can return the old bucket and the new one
     * side by side. Keeping the entry with the greatest `firstTimeStamp` (the bucket's start, per `UsageStats`) per package is what makes the
     * bucket identity below correct; `associate` would keep whichever came last.
     */
    private fun usageStatsTotals(): Pair<Long, Map<String, Int>>? {
        return try {
        val startOfDay = LocalDate.now().atStartOfDay(ZoneId.systemDefault()).toInstant().toEpochMilli()
        val usm = context.getSystemService(Context.USAGE_STATS_SERVICE) as UsageStatsManager
        val stats = usm.queryUsageStats(UsageStatsManager.INTERVAL_DAILY, startOfDay, System.currentTimeMillis())
            ?: emptyList()
        // An empty result must not record a snapshot keyed 0 with no totals: the next upload would then
        // have a snapshot with no baseline for any package and send whole totals — D2 through a side door.
        if (stats.isEmpty()) return null
        val newestBegin = stats.maxOfOrNull { it.firstTimeStamp } ?: 0L
        val bucket = stats.filter { it.firstTimeStamp == newestBegin }
        newestBegin to bucket.associate { it.packageName to (it.totalTimeInForeground / 60_000L).toInt() }
        } catch (t: Throwable) {
            // Stats permission not granted (or OEM restriction) — event-based numbers only.
            null
        }
    }

    /**
     * Adds UsageStatsManager totals for packages the event stream missed — as a **delta** (#267).
     *
     * The upload is a delta and the server adds every upload to the day, so adding Android's whole-day
     * total for an app that this window's events did not mention added that app's morning again on every
     * later upload. The totals are now treated as running counters: what is sent is the increase since the
     * last snapshot, and every package's total is recorded so a later window without it adds only its
     * increase. A total below the snapshot means the day rolled over, and the whole total is new.
     */
    private data class PendingBackfillCommit(
        val snapshotBucket: Long?,
        val snapshotTotals: Map<String, Int>?,
        val deferredDay: String?,
        val deferredPerApp: Map<String, Int>,
    )

    private suspend fun backfillFromUsageStats(
        perApp: MutableMap<String, Int>,
        eventPackages: Set<String> = emptySet(),
        persistSnapshot: Boolean = true,
        onSnapshotReady: ((Long, Map<String, Int>) -> Unit)? = null,
    ): Int {
        val (bucketBegin, totals) = usageStatsTotals() ?: return 0
        val (storedBucket, lastSeen) = settings.usageStatsSnapshot()
        val hasSnapshot = storedBucket != null
        // D3: a moved bucket key is not a rollover on its own — the counters decide, because a clock
        // change shifts the key and leaves the totals alone.
        val rollover = UsageStatsDelta.isRollover(storedBucket, bucketBegin, lastSeen, totals)
        var addedMinutes = 0
        for ((pkg, total) in totals) {
            // R1 on #281: skip a package this window's events mentioned even when it produced no whole
            // minute. Its time is counted here — as a minute now or as a carry next window — and the
            // backfill adding Android's increase on top of it reported 1.5x the real time for an app
            // used in short bursts. A package with only a carried remainder is not in the set: the
            // previous upload's snapshot covered that time, so Android's increase since is real.
            // #284: our own package is skipped by name, not by that set. Android counts the block
            // screen as foreground time like any activity, and the parent's report is about the
            // child's apps — its total is still recorded below, so the running counter stays right.
            if (pkg == context.packageName ||
                com.familyshield.agent.enforcement.EssentialPackages.isExcludedFromDailyBudget(pkg) ||
                pkg in eventPackages ||
                perApp.containsKey(pkg)
            ) continue
            val delta = UsageStatsDelta.deltaForUpload(total, lastSeen[pkg], rollover, hasSnapshot)
            if (delta > 0) {
                perApp[pkg] = (perApp[pkg] ?: 0) + delta
                addedMinutes += delta
            }
        }
        // Recorded for every package, including those the events covered: a later window without one of
        // them must add only what Android saw after this upload. With no snapshot this is the baseline
        // and nothing was added, which is #229's rule for the first upload after a pairing.
        onSnapshotReady?.invoke(bucketBegin, totals)
        if (persistSnapshot) {
            settings.setUsageStatsSnapshot(bucketBegin, totals)
        }
        return addedMinutes
    }

    companion object {
        /** Unique work name for the 15-min aggregation job. */
        const val WORK_NAME: String = "telemetry_upload"

        internal const val KEY_WATERMARK = "telemetry_watermark"

        /** Issue #265: the consent epoch last applied to this stream, separate from the comms ones. */
        private const val KEY_CONSENT_EPOCH = "telemetry_consent_epoch"
        private const val KEY_PAIRING = "telemetry_pairing"

        private const val TAG = "UsageReporter"

        /** #1442: a repeat own-screen credit inside this window only re-writes what is already open. */
        internal const val OWN_SCREEN_REPEAT_MS: Long = 60_000L
    }
}
