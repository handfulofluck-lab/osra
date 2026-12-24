package com.familyshield.agent.services

import android.Manifest
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Intent
import android.content.pm.PackageManager
import android.content.pm.ServiceInfo
import android.location.Location
import android.net.ConnectivityManager
import android.os.Build
import android.os.IBinder
import android.os.Looper
import android.os.PowerManager
import android.os.SystemClock
import android.util.Log
import androidx.core.app.NotificationCompat
import androidx.core.app.ServiceCompat
import androidx.core.content.ContextCompat
import com.familyshield.agent.R
import com.familyshield.agent.data.AgentSettings
import com.familyshield.agent.data.WorkScheduler
import com.familyshield.agent.data.db.FamilyShieldDatabase
import com.familyshield.agent.data.db.PendingPingEntity
import com.familyshield.agent.commands.CommandDispatcher
import com.familyshield.agent.commands.CommandPoller
import com.familyshield.agent.push.PushTokenUploadPolicy
import com.familyshield.agent.commands.LocateFix
import com.familyshield.agent.data.ConsentPolicy
import com.familyshield.agent.data.ConsentState
import com.familyshield.agent.enforcement.LockState
import com.familyshield.agent.location.FixPoint
import com.familyshield.agent.location.LocationFreshnessPolicy
import com.familyshield.agent.location.MotionTracker
import com.familyshield.agent.network.ApiService
import com.familyshield.agent.security.TamperAlertDedupe
import com.familyshield.agent.security.TamperState
import com.familyshield.agent.network.dto.AlertDto
import com.familyshield.agent.network.dto.LocationPingDto
import com.familyshield.agent.receivers.AccessibilityOffReceiver
import com.familyshield.agent.receivers.AlertThrottlePolicy
import com.familyshield.agent.receivers.VpnDetectPolicy
import com.familyshield.agent.security.PermissionObservationPolicy
import com.familyshield.agent.telemetry.UsageReporter
import com.google.android.gms.location.CurrentLocationRequest
import com.google.android.gms.location.LocationCallback
import com.google.android.gms.location.LocationRequest
import com.google.android.gms.location.LocationResult
import com.google.android.gms.location.LocationServices
import com.google.android.gms.location.Priority
import dagger.hilt.android.AndroidEntryPoint
import java.time.Instant
import javax.inject.Inject
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.delay
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import retrofit2.HttpException

/**
 * Foreground location service: FusedLocationProviderClient with PRIORITY_BALANCED_POWER_ACCURACY
 * and an adaptive interval (30 s while moving, walking included, 5 min stationary). Pings are batched in
 * memory and flushed to POST /v1/location/ping from a 60 s loop; on failure they are persisted in
 * Room and re-uploaded by PendingPingWorker when the network is back. The same 60 s loop posts the
 * Feature #29 live-activity snapshot (foreground app + today's total minutes) and runs the
 * Feature #19/#20 tamper checks (accessibility-disabled, VPN routing).
 *
 * Roadmap 5.8 (#353): a foreground service keeps its network in Doze, so these loops are what an
 * idle phone costs the server. [IdleCadence] decides when each one actually sends: the commands
 * poll follows the server's `X-Poll-After` (at most 60 s apart while the screen is on), live
 * activity goes up only while the screen is on, and a stationary batch waits until its oldest ping
 * or the last upload is 10 minutes old.
 *
 * #1867: a fix that is not newer than the last one is never sent again, and when no newer one comes the
 * service asks for a fresh one ([LocationFreshnessPolicy]). One log line per fix and per upload, with
 * ages and counts and never a coordinate.
 */
@AndroidEntryPoint
class LocationService : Service() {

    @Inject lateinit var api: ApiService
    @Inject lateinit var settings: AgentSettings
    @Inject lateinit var db: FamilyShieldDatabase
    @Inject lateinit var dispatcher: CommandDispatcher
    @Inject lateinit var consentState: ConsentState
    // #383: the service's own poll is the one that runs while the app is foregrounded, so the token
    // step has to happen here too — the worker skips its poll while this service runs.
    @Inject lateinit var commandPoller: CommandPoller
    @Inject lateinit var usage: UsageReporter

    private val serviceScope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private lateinit var fused: com.google.android.gms.location.FusedLocationProviderClient
    private val pingLock = Any()
    private val memoryPings = ArrayList<LocationPingDto>()
    private val accessibilityOffReceiver = AccessibilityOffReceiver()

    /** #1658 Part B (item 4): foreground stall-watchdog monotonic timestamps. */
    @Volatile private var serviceStartedElapsedMs: Long = 0L
    @Volatile private var lastSuccessfulHttpElapsedMs: Long? = null
    @Volatile private var lastWatchdogRecoveryElapsedMs: Long? = null

    /** #1066 A: this service hears PACKAGE_ADDED at runtime, because the manifest receiver cannot. */
    @Volatile private var installReceiverRegistered = false
    private val installAddedReceiver = object : android.content.BroadcastReceiver() {
        override fun onReceive(context: android.content.Context?, intent: Intent?) {
            if (intent?.action != Intent.ACTION_PACKAGE_ADDED) return
            val packageId = intent.data?.schemeSpecificPart ?: return
            val replacing = intent.getBooleanExtra(Intent.EXTRA_REPLACING, false)
            val appContext = applicationContext
            serviceScope.launch {
                com.familyshield.agent.receivers.InstallAlertDelivery(appContext, api, settings)
                    .deliverFromBroadcast(packageId, replacing)
            }
        }
    }
    private var locationModeReceiverRegistered = false
    private val locationModeReceiver = object : android.content.BroadcastReceiver() {
        override fun onReceive(context: android.content.Context?, intent: Intent?) {
            val action = intent?.action ?: return
            if (action == android.location.LocationManager.MODE_CHANGED_ACTION ||
                action == android.location.LocationManager.PROVIDERS_CHANGED_ACTION
            ) {
                com.familyshield.agent.location.LocationOffController.evaluate(
                    context = applicationContext,
                    paired = settings.isPairedSync(),
                    deviceId = settings.deviceIdSync(),
                    consentPaused = consentState.isPaused(),
                    launchBlockIfOff = true,
                )
            }
        }
    }

    @Volatile private var intervalMs = STATIONARY_INTERVAL_MS
    @Volatile private var flushLoopStarted = false
    @Volatile private var commandLoopStarted = false
    @Volatile private var explicitStopRequested = false

    /** #353: the server's poll interval from the last answer; [IdleCadence.DEFAULT_POLL_MS] until then. */
    @Volatile private var serverPollMs = IdleCadence.DEFAULT_POLL_MS

    /** #353: when the oldest ping now in [memoryPings] was buffered (elapsedRealtime); guarded by [pingLock]. */
    private var bufferedSinceMs: Long? = null

    /** #1867: when the newest fix we queued was taken (ms since boot); guarded by [pingLock]. */
    private var newestFixTakenMs: Long? = null

    /** #1867: every fix taken up to here is on the server; guarded by [pingLock]. */
    private var uploadedThroughMs: Long? = null

    /** #1867: guarded by [pingLock]. */
    private val motion = MotionTracker()

    /** #1867: when a ping upload last succeeded (elapsedRealtime). */
    @Volatile private var lastPingUploadElapsedMs: Long? = null

    /** #1867: the service's own requests for a fresh fix; only the flush loop starts one. */
    @Volatile private var lastFreshAskElapsedMs: Long? = null
    @Volatile private var failedFreshAsks = 0
    @Volatile private var freshAskRunning = false

    private val callback = object : LocationCallback() {
        override fun onLocationResult(result: LocationResult) {
            for (location in result.locations) onLocation(location)
        }
    }

    override fun onCreate() {
        super.onCreate()
        fused = LocationServices.getFusedLocationProviderClient(this)
        createNotificationChannel()
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        if (intent?.action == ACTION_STOP) {
            explicitStopRequested = true
            stopRequestedFromCaller = true
            isServiceRunning = false
            stopSelf()
            return START_NOT_STICKY
        }
        val fgsStarted = startForegroundCompat()
        if (!fgsStarted) {
            explicitStopRequested = true
            isServiceRunning = false
            stopSelf()
            return START_NOT_STICKY
        }
        explicitStopRequested = false
        stopRequestedFromCaller = false
        isServiceRunning = true
        if (!locationModeReceiverRegistered) {
            val locationFilter = android.content.IntentFilter().apply {
                addAction(android.location.LocationManager.MODE_CHANGED_ACTION)
                addAction(android.location.LocationManager.PROVIDERS_CHANGED_ACTION)
            }
            runCatching {
                androidx.core.content.ContextCompat.registerReceiver(
                    this,
                    locationModeReceiver,
                    locationFilter,
                    androidx.core.content.ContextCompat.RECEIVER_EXPORTED,
                )
                locationModeReceiverRegistered = true
            }
        }
        // #1066 A: the agent's foreground service also hears PACKAGE_ADDED, so the install alert fires
        // even while the accessibility service is unbound. Same delivery object as every other producer.
        if (!installReceiverRegistered) {
            val installFilter = android.content.IntentFilter().apply {
                addAction(Intent.ACTION_PACKAGE_ADDED)
                addDataScheme("package")
            }
            runCatching {
                androidx.core.content.ContextCompat.registerReceiver(
                    this,
                    installAddedReceiver,
                    installFilter,
                    androidx.core.content.ContextCompat.RECEIVER_EXPORTED,
                )
                installReceiverRegistered = true
            }
        }
        runCatching {
            com.familyshield.agent.location.LocationOffController.evaluate(
                context = applicationContext,
                paired = settings.isPairedSync(),
                deviceId = settings.deviceIdSync(),
                consentPaused = consentState.isPaused(),
                launchBlockIfOff = true,
            )
        }
        com.familyshield.agent.security.UnboundTamperWatch.ensureStarted(applicationContext)
        runCatching {
            com.familyshield.agent.recovery.ServiceRevivalScheduler.armStandingWatchdogIfNeeded(
                context = applicationContext,
                paired = settings.isPairedSync(),
                consentPaused = consentState.isPaused(),
                unlinkPending = settings.unlinkPendingSync(),
            )
        }
        // #1151: a recreated foreground service must refresh rules immediately after process death.
        WorkScheduler.syncNowAtStartup(this)
        // #1867: keep the current interval. Every command and every revival comes through here, and going back
        // to 5 minutes each time slowed down a phone that is on the move.
        startUpdates(intervalMs)
        if (!flushLoopStarted) {
            flushLoopStarted = true
            serviceStartedElapsedMs = SystemClock.elapsedRealtime()
            serviceScope.launch {
                var wasInteractive = isInteractive()
                while (isActive) {
                    delay(FLUSH_INTERVAL_MS)
                    val interactive = isInteractive()
                    // #1867: in its own coroutine, because a fix may take 30 s and the checks below must not wait.
                    runCatching { askForFreshFixIfStale() }
                    // #353: a stationary batch waits until its oldest ping or the last upload is 10 minutes old.
                    runCatching { if (shouldFlushNow()) flushPings() }
                    // Feature #29: live-activity heartbeat (foreground app + total minutes), only while
                    // the screen is on, plus one "idle" snapshot on the tick after it turns off (#353).
                    if (IdleCadence.shouldPostLiveActivity(interactive, wasInteractive)) {
                        runCatching { usage.postLiveActivity(screenOn = interactive) }
                    }
                    wasInteractive = interactive
                    // Features #19/#20: 60 s tamper checks (accessibility disabled, VPN routing).
                    runCatching { tamperChecksOnce() }
                    // #1658 Part B (item 4): 30-min foreground worker-stall watchdog.
                    runCatching { checkWorkerStallWatchdog() }
                }
            }
        }
        if (!commandLoopStarted) {
            commandLoopStarted = true
            // Foreground-service poll loop: WorkManager periodic work is OS-clamped to
            // 15 min, so device commands (rules_updated, ring, lock...) are polled here while the
            // service runs. #353: the interval is the server's X-Poll-After (600 s when it can wake
            // this phone by push, else 60 s), capped at 60 s while the screen is on; the loop
            // ticks every 15 s so turning the screen on brings the next poll forward.
            // #673: while a lock or a pause is up the interval is 10 s, and the tick is taken after the
            // poll so a state the poll itself set (a `lock` it just dispatched) shortens the next wait.
            // A pending revocation caps the in-service interval at 65 s so its first answer cannot age
            // past UnlinkPolicy's stale window while the confirmation worker is delayed.
            serviceScope.launch {
                var lastPollAtMs: Long? = null
                while (isActive) {
                    val now = SystemClock.elapsedRealtime()
                    val restricted = LockState.isActive(this@LocationService)
                    val revocationPending = commandPoller.revocationPending()
                    if (IdleCadence.pollDue(lastPollAtMs, now, serverPollMs, isInteractive(), restricted, revocationPending)) {
                        lastPollAtMs = now
                        pollCommandsOnce()
                    }
                    delay(IdleCadence.pollTickMs(LockState.isActive(this@LocationService)))
                }
            }
        }
        if (intent?.action == ACTION_PING_NOW) {
            // Issue #231: the row id travels with the intent so this service can ack `locate_now`
            // once it knows whether a fix exists — the dispatcher deliberately does not.
            val commandId = intent.getStringExtra(EXTRA_COMMAND_ID)
            serviceScope.launch { locateNowOnce(commandId) }
        }
        return START_STICKY
    }

    override fun onTaskRemoved(rootIntent: Intent?) {
        val wasExplicitStop = explicitStopRequested || stopRequestedFromCaller
        runCatching {
            com.familyshield.agent.recovery.ServiceRevivalScheduler.scheduleIfNeeded(
                context = applicationContext,
                paired = settings.isPairedSync(),
                consentPaused = consentState.isPaused(),
                unlinkPending = settings.unlinkPendingSync(),
                explicitlyStopping = wasExplicitStop,
            )
        }.onFailure { Log.w(TAG, "could not schedule revival on task removal", it) }
        super.onTaskRemoved(rootIntent)
    }

    override fun onDestroy() {
        val wasExplicitStop = explicitStopRequested || stopRequestedFromCaller
        stopRequestedFromCaller = false
        isServiceRunning = false
        if (locationModeReceiverRegistered) {
            runCatching { unregisterReceiver(locationModeReceiver) }
            locationModeReceiverRegistered = false
        }
        if (installReceiverRegistered) {
            runCatching { unregisterReceiver(installAddedReceiver) }
            installReceiverRegistered = false
        }
        com.familyshield.agent.security.UnboundTamperWatch.stopIfNoHostRunning()
        runCatching {
            com.familyshield.agent.recovery.ServiceRevivalScheduler.scheduleIfNeeded(
                context = applicationContext,
                paired = settings.isPairedSync(),
                consentPaused = consentState.isPaused(),
                unlinkPending = settings.unlinkPendingSync(),
                explicitlyStopping = wasExplicitStop,
            )
        }.onFailure { Log.w(TAG, "could not schedule revival on location service destroy", it) }
        fused.removeLocationUpdates(callback)
        serviceScope.cancel()
        super.onDestroy()
    }

    override fun onBind(intent: Intent?): IBinder? = null

    /**
     * Plan 1.7: `locate_now` asks the fused provider for a **fresh high-accuracy fix** and waits up to
     * [com.familyshield.agent.commands.LocatePolicy.FRESH_FIX_TIMEOUT_MS] for it; only if that fails is
     * the last known fix used, and only while it is recent ([LocatePolicy.MAX_CACHED_AGE_MS]). Either way
     * the ping is flushed at once so the parent's map moves within the timeout, not at the next batch.
     *
     * Issue #231: [commandId] is the durable row from the poll (null on the FCM path, which has no
     * row). The ack is sent after the flush attempt and says whether a fix was obtained — a started
     * service is not an effect the parent can see, so the dispatcher defers this ack to here.
     */
    private suspend fun locateNowOnce(commandId: String?) {
        if (!isSystemLocationEnabled(this)) {
            Log.w(TAG, "locate_now: system location services are disabled; acking failed immediately")
            dispatcher.ackLocateNow(commandId, null, uploaded = false, locationServicesEnabled = false)
            return
        }
        val fresh: Location? = try {
            kotlinx.coroutines.withTimeoutOrNull(com.familyshield.agent.commands.LocatePolicy.FRESH_FIX_TIMEOUT_MS) {
                kotlinx.coroutines.suspendCancellableCoroutine { cont ->
                    val cts = com.google.android.gms.tasks.CancellationTokenSource()
                    cont.invokeOnCancellation { cts.cancel() }
                    try {
                        fused.getCurrentLocation(Priority.PRIORITY_HIGH_ACCURACY, cts.token)
                            .addOnSuccessListener { if (cont.isActive) cont.resume(it) {} }
                            .addOnFailureListener { if (cont.isActive) cont.resume(null) {} }
                    } catch (e: SecurityException) {
                        if (cont.isActive) cont.resume(null) {}
                    }
                }
            }
        } catch (e: Exception) {
            null
        }
        val cached: Location? = if (fresh == null) {
            try {
                kotlinx.coroutines.suspendCancellableCoroutine { cont ->
                    try {
                        fused.lastLocation
                            .addOnSuccessListener { if (cont.isActive) cont.resume(it) {} }
                            .addOnFailureListener { if (cont.isActive) cont.resume(null) {} }
                    } catch (e: SecurityException) { if (cont.isActive) cont.resume(null) {} }
                }
            } catch (e: Exception) { null }
        } else null
        val now = System.currentTimeMillis()
        val fix: LocateFix? = when (com.familyshield.agent.commands.LocatePolicy.choose(fresh != null, cached?.time, now)) {
            com.familyshield.agent.commands.LocatePolicy.Choice.FRESH -> {
                onLocation(fresh!!)
                LocateFix.FRESH
            }
            com.familyshield.agent.commands.LocatePolicy.Choice.CACHED -> {
                onLocation(cached!!)
                LocateFix.CACHED
            }
            com.familyshield.agent.commands.LocatePolicy.Choice.NONE -> {
                Log.w(TAG, "locate_now: no fix within the timeout and nothing recent cached")
                null
            }
        }
        // Issue #231 review: the ack may only claim a point the server has. An upload failure keeps
        // the ping buffered, so no ack goes out and the row is re-offered at 120 s.
        // #1867: a fix the server already has (a cached one we sent before) is not sent twice, and counts.
        val flushed = runCatching { flushPings() }.getOrDefault(false)
        val uploaded = flushed || (fresh ?: cached)?.let(::isOnServer) == true
        if (fix != null && !uploaded) {
            Log.w(TAG, "locate_now: fix obtained but not uploaded; no ack, the command is re-offered at 120 s")
        }
        dispatcher.ackLocateNow(commandId, fix, uploaded)
    }

    /** When [location] was taken, in ms since boot. */
    private fun takenAtMs(location: Location): Long = LocationFreshnessPolicy.takenAtMs(
        fixElapsedNanos = location.elapsedRealtimeNanos,
        fixWallMs = location.time,
        nowMs = SystemClock.elapsedRealtime(),
        nowWallMs = System.currentTimeMillis(),
    )

    /** #1867: true when an upload that succeeded covered this fix. */
    private fun isOnServer(location: Location): Boolean {
        val takenAt = takenAtMs(location)
        return synchronized(pingLock) { uploadedThroughMs?.let { takenAt <= it } == true }
    }

    /**
     * Queues one ping and adapts the update interval to whether the phone moves. Returns false for a fix
     * that is not newer than the last one (#1867): one cached fix used to be sent up to ten times.
     */
    private fun onLocation(location: Location): Boolean {
        val takenAt = takenAtMs(location)
        val ping = LocationPingDto(
            lat = location.latitude,
            lng = location.longitude,
            accuracyM = location.accuracy,
            timestamp = Instant.ofEpochMilli(location.time).toString(),
        )
        var moving = false
        val queued = synchronized(pingLock) {
            if (!LocationFreshnessPolicy.isNewer(newestFixTakenMs, takenAt)) return@synchronized false
            newestFixTakenMs = takenAt
            if (memoryPings.isEmpty()) bufferedSinceMs = SystemClock.elapsedRealtime()
            memoryPings.add(ping)
            moving = motion.onFix(
                FixPoint(
                    takenAtMs = takenAt,
                    lat = location.latitude,
                    lng = location.longitude,
                    accuracyM = location.accuracy,
                    speedMps = if (location.hasSpeed()) location.speed else null,
                ),
            )
            true
        }
        val ageS = (SystemClock.elapsedRealtime() - takenAt) / 1000L
        Log.i(
            TAG,
            "fix: taken=${ping.timestamp} age_s=$ageS provider=${location.provider} " +
                "accuracy=${LocationFreshnessPolicy.accuracyBucket(location.accuracy)} queued=$queued moving=$moving",
        )
        if (!queued) return false
        val desired = if (moving) MOVING_INTERVAL_MS else STATIONARY_INTERVAL_MS
        if (desired != intervalMs) startUpdates(desired)
        return true
    }

    /**
     * #1867: when the newest fix is older than a stationary interval, the regular updates have dried up or
     * repeat a cached fix. Ask for one that is at most a minute old, on the same low-power priority.
     */
    private fun askForFreshFixIfStale() {
        if (freshAskRunning || consentState.isPaused() || !hasLocationPermission() || !isSystemLocationEnabled(this)) return
        val now = SystemClock.elapsedRealtime()
        val newest = synchronized(pingLock) { newestFixTakenMs }
        if (!LocationFreshnessPolicy.refreshDue(newest, serviceStartedElapsedMs, lastFreshAskElapsedMs, failedFreshAsks, now)) return
        lastFreshAskElapsedMs = now
        freshAskRunning = true
        serviceScope.launch {
            try {
                val fix = freshBalancedFix()
                val newer = fix != null && onLocation(fix)
                failedFreshAsks = if (newer) 0 else failedFreshAsks + 1
                if (!newer) Log.i(TAG, "fix: asked for a fresh one, none came (attempt $failedFreshAsks)")
            } finally {
                freshAskRunning = false
            }
        }
    }

    private suspend fun freshBalancedFix(): Location? =
        kotlinx.coroutines.withTimeoutOrNull(LocationFreshnessPolicy.FIX_BUDGET_MS) {
            kotlinx.coroutines.suspendCancellableCoroutine { cont ->
                val cts = com.google.android.gms.tasks.CancellationTokenSource()
                cont.invokeOnCancellation { cts.cancel() }
                val request = CurrentLocationRequest.Builder()
                    .setPriority(Priority.PRIORITY_BALANCED_POWER_ACCURACY)
                    .setMaxUpdateAgeMillis(LocationFreshnessPolicy.MAX_UPDATE_AGE_MS)
                    .setDurationMillis(LocationFreshnessPolicy.FIX_BUDGET_MS)
                    .build()
                try {
                    fused.getCurrentLocation(request, cts.token)
                        .addOnSuccessListener { if (cont.isActive) cont.resume(it) {} }
                        .addOnFailureListener { if (cont.isActive) cont.resume(null) {} }
                } catch (e: SecurityException) {
                    if (cont.isActive) cont.resume(null) {}
                }
            }
        }

    /** (Re)starts location updates with the given [interval]; no-op without location permission. */
    private fun startUpdates(interval: Long) {
        intervalMs = interval
        val request = LocationRequest.create()
            .setPriority(Priority.PRIORITY_BALANCED_POWER_ACCURACY)
            .setInterval(interval)
            .setFastestInterval(FASTEST_INTERVAL_MS)
        fused.removeLocationUpdates(callback)
        val granted = ContextCompat.checkSelfPermission(this, Manifest.permission.ACCESS_FINE_LOCATION) ==
            PackageManager.PERMISSION_GRANTED ||
            ContextCompat.checkSelfPermission(this, Manifest.permission.ACCESS_COARSE_LOCATION) ==
            PackageManager.PERMISSION_GRANTED
        if (!granted) return
        try {
            fused.requestLocationUpdates(request, callback, Looper.getMainLooper())
        } catch (e: SecurityException) {
            // Permission revoked between check and request; the next boot/command retries.
        }
    }

    /**
     * Uploads memory + Room pings; on failure persists the memory batch into Room.
     *
     * Issue #231 review: returns **true only when the POST succeeded** — i.e. the batch that holds
     * the caller's point is on the server. It returns false when consent is paused (the pings are
     * discarded, never uploaded), when there was nothing to upload, and when the POST threw (the
     * batch is buffered in Room). `locateNowOnce` uses this to withhold the `ok` ack; the periodic
     * flush ignores it, because Room is the durable retry for that path.
     *
     * #1867: more than 500 pings go up in parts, newest first ([PingUpload]). A part that is on the server
     * is dropped at once, so a failure after it keeps only what is still unsent.
     */
    suspend fun flushPings(): Boolean = FLUSH_MUTEX.withLock {
        if (consentState.isPaused()) {
            // ADR-0008 §3: withdrawal stops collection — discard, do not buffer for later upload.
            synchronized(pingLock) {
                memoryPings.clear()
                bufferedSinceMs = null
                newestFixTakenMs = null
                motion.reset()
            }
            runCatching { db.pendingPingDao().clear() }
            return@withLock false
        }
        val (mem, newestTaken) = synchronized(pingLock) { ArrayList(memoryPings) to newestFixTakenMs }
        val unsent = ArrayList(mem)
        val all = mem.map(PingUpload::fromMemory) + db.pendingPingDao().all().map(PingUpload::fromStore)
        if (all.isEmpty()) return@withLock false
        try {
            PingUpload.send(
                items = all,
                post = { api.postLocationPings(it) },
                onSent = { part ->
                    lastSuccessfulHttpElapsedMs = SystemClock.elapsedRealtime()
                    lastPingUploadElapsedMs = SystemClock.elapsedRealtime()
                    val fromMemory = part.filter { it.storedId == null }.map { it.ping }
                    unsent.removeAll(fromMemory)
                    dropBuffered(fromMemory)
                    db.pendingPingDao().deleteByIds(part.mapNotNull { it.storedId })
                },
                log = { Log.i(TAG, it) },
            )
            synchronized(pingLock) { if (newestTaken != null) uploadedThroughMs = newestTaken }
            // #1357 (M6): the four-hour floor measures from the newest upload, so a running service
            // keeps the fallback worker quiet instead of letting it fire on a stale timestamp.
            runCatching { settings.recordLocationFix(System.currentTimeMillis()) }
            true
        } catch (e: CancellationException) {
            throw e // NOTE: never swallow coroutine cancellation
        } catch (e: Exception) {
            db.pendingPingDao().insertAll(unsent.map {
                PendingPingEntity(lat = it.lat, lng = it.lng, accuracyM = it.accuracyM, timestamp = Instant.parse(it.timestamp).toEpochMilli())
            })
            dropBuffered(unsent)
            false
        }
    }

    /**
     * Removes an uploaded (or Room-persisted) batch from memory. A ping that arrived during the
     * upload stays, and its batch age restarts now, which can only delay that one ping's flush by
     * the length of the upload.
     */
    private fun dropBuffered(sent: List<LocationPingDto>) {
        synchronized(pingLock) {
            memoryPings.removeAll(sent)
            bufferedSinceMs = if (memoryPings.isEmpty()) null else SystemClock.elapsedRealtime()
        }
    }

    /** #353: the flush rule from [IdleCadence.shouldFlushPings], fed with this service's state. */
    private suspend fun shouldFlushNow(): Boolean {
        val since = synchronized(pingLock) { bufferedSinceMs }
        val stored = runCatching { db.pendingPingDao().all().isNotEmpty() }.getOrDefault(false)
        return IdleCadence.shouldFlushPings(
            moving = intervalMs == MOVING_INTERVAL_MS,
            paused = consentState.isPaused(),
            bufferedSinceMs = since,
            hasStoredBatch = stored,
            lastUploadMs = lastPingUploadElapsedMs,
            nowMs = SystemClock.elapsedRealtime(),
        )
    }

    /** #353: screen on, so the child may be using the phone. Unknown counts as on (the old cadence). */
    private fun isInteractive(): Boolean = getSystemService(PowerManager::class.java)?.isInteractive ?: true

    private fun hasLocationPermission(): Boolean {
        val hasFine = ContextCompat.checkSelfPermission(this, Manifest.permission.ACCESS_FINE_LOCATION) == PackageManager.PERMISSION_GRANTED
        val hasCoarse = ContextCompat.checkSelfPermission(this, Manifest.permission.ACCESS_COARSE_LOCATION) == PackageManager.PERMISSION_GRANTED
        return hasFine || hasCoarse
    }

    private fun startForegroundCompat(): Boolean {
        if (!hasLocationPermission()) {
            Log.w(TAG, "Cannot start location foreground service: location permission not granted")
            return false
        }
        val notification = buildNotification()
        return try {
            if (Build.VERSION.SDK_INT >= 29) {
                ServiceCompat.startForeground(this, NOTIFICATION_ID, notification, ServiceInfo.FOREGROUND_SERVICE_TYPE_LOCATION)
            } else {
                startForeground(NOTIFICATION_ID, notification)
            }
            true
        } catch (e: SecurityException) {
            Log.e(TAG, "SecurityException starting location foreground service", e)
            false
        }
    }

    private fun buildNotification(): Notification {
        val launchIntent = packageManager.getLaunchIntentForPackage(packageName)
        val pendingIntent = launchIntent?.let {
            PendingIntent.getActivity(this, 0, it, PendingIntent.FLAG_IMMUTABLE)
        }
        return NotificationCompat.Builder(this, CHANNEL_ID)
            .setSmallIcon(R.drawable.ic_stat_osra)
            .setContentTitle(getString(R.string.app_name))
            .setContentText(getString(R.string.notification_location_active))
            .setContentIntent(pendingIntent)
            .setOngoing(true)
            .setOnlyAlertOnce(true)
            .setSilent(true)
            .setCategory(NotificationCompat.CATEGORY_SERVICE)
            .setPriority(NotificationCompat.PRIORITY_LOW)
            .build()
    }

    private fun createNotificationChannel() {
        val nm = getSystemService(NotificationManager::class.java)
        // #1454 item 3: Android locks channel importance on first creation, so retire the
        // noisy high-importance legacy "location" channel and use a silent ongoing channel.
        runCatching { nm.deleteNotificationChannel(LEGACY_CHANNEL_ID) }
        val channel = NotificationChannel(
            CHANNEL_ID,
            getString(R.string.notification_channel_location),
            CHANNEL_IMPORTANCE,
        ).apply {
            setSound(null, null)
            enableVibration(false)
            enableLights(false)
            setShowBadge(false)
        }
        nm.createNotificationChannel(channel)
    }

    /** Drain pending device commands and dispatch them; non-cancellation errors are logged, never thrown. */
    private suspend fun pollCommandsOnce() {
        val deviceId = settings.deviceId() ?: return
        try {
            val response = commandPoller.fetchCommands(deviceId)
            // Issue #465: this poll is the one a paired phone actually runs, so the revoked answer has to
            // reach the shared path or the unlink never fires.
            if (commandPoller.onPollAnswer(response)) return
            if (!response.isSuccessful) throw HttpException(response) // keeps the 428 consent path
            // #383: a token the server cleared is re-sent from here, because this poll is the one that
            // runs on a paired phone (the worker skips its own while this service is up).
            commandPoller.syncPushToken(deviceId, response.headers()[PushTokenUploadPolicy.PUSH_TOKEN_HEADER])
            // #353: the server says how long to wait. An older server sends nothing: 60 s, as before.
            serverPollMs = IdleCadence.pollAfterMs(response.headers()[IdleCadence.POLL_AFTER_HEADER])
            lastSuccessfulHttpElapsedMs = SystemClock.elapsedRealtime()
            consentState.onPollStatus(200)
            val commands = response.body().orEmpty()
            if (commands.isNotEmpty()) {
                Log.i(TAG, com.familyshield.agent.commands.CommandLogFormat.fetchLine("location", response.code(), commands.map { it.type }))
            }
            com.familyshield.agent.commands.CommandBatchRunner.dispatchAll(
                commands = commands,
                dispatchOne = { command ->
                    val data = (command.payload ?: emptyMap()).mapValues { it.value.toString() }
                    // Issue #132: the row id lets a refused locate_now report a `failed` ack.
                    dispatcher.dispatchAndAck(command.type, data, command.id, issuedAtIso = command.ts)
                },
                onFailure = { command, error ->
                    Log.w(TAG, com.familyshield.agent.commands.CommandLogFormat.dispatchFailureLine(command.type, error))
                },
            )
        } catch (e: CancellationException) {
            throw e // #1305 Item 27 review: never swallow coroutine cancellation during poll or inline ack
        } catch (e: Exception) {
            serverPollMs = IdleCadence.DEFAULT_POLL_MS // no answer to go by: back to 60 s
            consentState.onPollFailure(e) // ADR-0008 §3: 428 = consent withdrawn, pause collection
            // Issue #260: a 428 is the *expected* answer while consent is withdrawn, and ConsentState
            // already logs the transition once. Logging the whole HttpException stack every 60 seconds
            // buried the lines that mattered in a phone log that was read during a real investigation.
            if (ConsentPolicy.httpStatusOf(e) == 428) return
            val http = (e as? HttpException)?.code()
            val detail = if (http != null) "http=$http" else "error=${e.javaClass.simpleName}"
            Log.w(TAG, "command poll failed $detail")
        }
    }

    /**
     * Feature #19 accessibility-off check plus Feature #20 VPN check, both throttled to one alert
     * per type per hour (DataStore timestamps, see AlertThrottlePolicy). No-op while unpaired;
     * errors are logged, never thrown.
     */
    private suspend fun tamperChecksOnce() {
        if (!settings.isPaired()) return
        val nowMs = System.currentTimeMillis()
        runCatching { accessibilityOffReceiver.checkOnce(this, api, settings, nowMs) }
            .onFailure { Log.w(TAG, "accessibility tamper check failed", it) }
        runCatching { vpnCheckOnce(nowMs) }
            .onFailure { Log.w(TAG, "vpn check failed", it) }
        runCatching { deviceAdminCheckOnce() }
            .onFailure { Log.w(TAG, "device admin check failed", it) }
        runCatching { privateDnsCheckOnce(nowMs) }
            .onFailure { Log.w(TAG, "private dns check failed", it) }
        runCatching { overlayCheckOnce(nowMs) }
            .onFailure { Log.w(TAG, "overlay check failed", it) }
    }

    /**
     * #1658 Part B (item 4): if the phone is online and no WorkManager worker has completed for
     * over 30 minutes, log `worker_stall_detected` (transports + capabilities only, zero PII) and
     * run in-process recovery: command poll, social scan queue flush, and pending tamper alerts.
     */
    private suspend fun checkWorkerStallWatchdog() {
        val now = SystemClock.elapsedRealtime()
        val snapshot = com.familyshield.agent.recovery.WatchdogNetworkSnapshot.read(this)
        val online = com.familyshield.agent.recovery.WorkerStallWatchdogPolicy.isOnline(
            lastSuccessfulHttpElapsedMs = lastSuccessfulHttpElapsedMs,
            hasUnderlyingInternetTransport = snapshot.hasUnderlyingInternetTransport,
            nowElapsedMs = now,
        )
        val lastWorkerAt = com.familyshield.agent.recovery.WorkerHeartbeat.lastCompletedElapsedMs()
        if (!com.familyshield.agent.recovery.WorkerStallWatchdogPolicy.shouldRecover(
                paired = settings.isPairedSync(),
                consentPaused = consentState.isPaused(),
                online = online,
                lastWorkerCompletedElapsedMs = lastWorkerAt,
                serviceStartedElapsedMs = serviceStartedElapsedMs,
                lastRecoveryElapsedMs = lastWatchdogRecoveryElapsedMs,
                nowElapsedMs = now,
            )
        ) {
            return
        }
        lastWatchdogRecoveryElapsedMs = now
        val stallMin = com.familyshield.agent.recovery.WorkerStallWatchdogPolicy.stallDurationMinutes(
            lastWorkerCompletedElapsedMs = lastWorkerAt,
            serviceStartedElapsedMs = serviceStartedElapsedMs,
            nowElapsedMs = now,
        )
        Log.w(
            TAG,
            com.familyshield.agent.recovery.WorkerStallWatchdogPolicy.formatStallLogLine(
                stallMinutes = stallMin,
                transports = snapshot.transports,
                capabilities = snapshot.capabilities,
            ),
        )
        runCatching { pollCommandsOnce() }
            .onFailure { Log.w(TAG, "stall watchdog command poll failed", it) }
        runCatching {
            dagger.hilt.android.EntryPointAccessors.fromApplication(
                applicationContext,
                com.familyshield.agent.di.WorkerEntryPoint::class.java,
            ).socialScanQueue().flush()
        }.onFailure { Log.w(TAG, "stall watchdog scan queue flush failed", it) }
        runCatching { drainPendingTamperAlertsInProcess() }
            .onFailure { Log.w(TAG, "stall watchdog tamper drain failed", it) }
    }

    /** #1658 Part B (item 4): drains pending admin/protection-removed/tamper alerts directly in-process. */
    private suspend fun drainPendingTamperAlertsInProcess() {
        if (TamperState.isAdminDisabledPending(this)) {
            val atMs = TamperState.adminDisabledAtMs(this).takeIf { it > 0L } ?: System.currentTimeMillis()
            runCatching {
                com.familyshield.agent.security.TamperAlertWorker.postAdminRemovedNow(this, atMs)
            }.onFailure { Log.w(TAG, "stall watchdog direct admin-removed POST failed", it) }
        }
        if (TamperState.pendingProtectionRemoved(this) != null) {
            runCatching {
                com.familyshield.agent.security.ProtectionRemovedWorker.dispatchNow(this)
            }.onFailure { Log.w(TAG, "stall watchdog direct protection-removed POST failed", it) }
        }
        tamperChecksOnce()
    }

    /**
     * Plan 1.9 (bypass #7): a Private DNS provider set while the web filter is on bypasses the DNS
     * sinkhole silently (the guard covers the Settings dialog; `adb` or a different launcher does not
     * go through it). Alert once per throttle window, like the accessibility check.
     */
    private suspend fun privateDnsCheckOnce(nowMs: Long) {
        if (!com.familyshield.agent.vpn.VpnState.isEnabled(this)) return
        val mode = android.provider.Settings.Global.getString(contentResolver, "private_dns_mode")
        if (com.familyshield.agent.setup.OnboardingPolicy.privateDnsOk(mode)) {
            TamperState.setPrivateDnsBypassAt(this, 0L)
            return
        }
        val lastAlertMs = settings.tamperAlertTimestamp(TYPE_PRIVATE_DNS)
        if (!AlertThrottlePolicy.shouldAlert(lastAlertMs, nowMs)) return
        val eventAtMs = TamperAlertDedupe.resolvePendingEventAtMs(
            pendingAtMs = TamperState.privateDnsBypassAtMs(this),
            lastRecordedAlertMs = lastAlertMs,
            nowMs = nowMs,
        )
        if (TamperState.privateDnsBypassAtMs(this) != eventAtMs) {
            TamperState.setPrivateDnsBypassAt(this, eventAtMs)
        }
        val dedupeKey = TamperAlertDedupe.privateDnsBypassKey(settings.deviceId(), eventAtMs)
        postTamperOnce(
            nowMs = nowMs,
            type = TYPE_PRIVATE_DNS,
            title = "Web filter bypassed",
            body = "Private DNS was set to a provider on this device, which routes around OSRA's web filter",
            dedupeKey = dedupeKey,
        )
    }

    /**
     * Plan 1.9 (bypass #5): the overlay permission revoked means the lock/pause screens cannot be
     * shown. Issue #225: like the accessibility check, this is an edge over a persisted observation
     * — a fresh install that never granted the permission is not tamper, so the first observation
     * is silent. The new observation is recorded even when no alert is raised; revoked is recorded
     * only after a successful POST so a failed call retries.
     */
    private suspend fun overlayCheckOnce(nowMs: Long) {
        val grantedNow = android.provider.Settings.canDrawOverlays(this)
        if (grantedNow) TamperState.setOverlayRevokedAt(this, 0L)
        if (!PermissionObservationPolicy.shouldAlertOnObservation(settings.overlayWasGranted(), grantedNow)) {
            settings.recordOverlayGranted(grantedNow)
            return
        }
        // The edge is real. If the type is throttled, record it revoked: this event was already
        // reported inside the window, and leaving it granted would repeat the alert when it expires.
        val lastAlertMs = settings.tamperAlertTimestamp(TYPE_OVERLAY_REVOKED)
        if (!AlertThrottlePolicy.shouldAlert(lastAlertMs, nowMs)) {
            settings.recordOverlayGranted(false)
            return
        }
        val childId = settings.childId() ?: return
        val deviceId = settings.deviceId()
        val eventAtMs = TamperAlertDedupe.resolvePendingEventAtMs(
            pendingAtMs = TamperState.overlayRevokedAtMs(this),
            lastRecordedAlertMs = lastAlertMs,
            nowMs = nowMs,
        )
        if (TamperState.overlayRevokedAtMs(this) != eventAtMs) {
            TamperState.setOverlayRevokedAt(this, eventAtMs)
        }
        runCatching {
            api.postInternalAlert(
                AlertDto(
                    childId = childId,
                    deviceId = deviceId,
                    severity = "critical",
                    category = "tamper",
                    title = "Lock screen permission removed",
                    body = "\"Display over other apps\" was turned off for OSRA; the lock and pause screens cannot be shown until it is re-enabled",
                    metadata = mapOf("type" to TYPE_OVERLAY_REVOKED),
                    // #1305 Item 30 (Ahmed 7298977662): reuse the persisted revocation instant across
                    // lost-response retries so the server dedupes onto one alert row.
                    dedupeKey = TamperAlertDedupe.overlayRevokedKey(deviceId, eventAtMs),
                ),
            )
        }.onSuccess {
            settings.recordOverlayGranted(false)
            settings.recordTamperAlert(TYPE_OVERLAY_REVOKED, nowMs)
        }
    }

    private suspend fun postTamperOnce(
        nowMs: Long,
        type: String,
        title: String,
        body: String,
        dedupeKey: String? = null,
    ) {
        if (!AlertThrottlePolicy.shouldAlert(settings.tamperAlertTimestamp(type), nowMs)) return
        val childId = settings.childId() ?: return
        runCatching {
            api.postInternalAlert(
                AlertDto(
                    childId = childId,
                    deviceId = settings.deviceId(),
                    severity = "critical",
                    category = "tamper",
                    title = title,
                    body = body,
                    metadata = mapOf("type" to type),
                    dedupeKey = dedupeKey,
                ),
            )
        }.onSuccess { settings.recordTamperAlert(type, nowMs) }
    }

    /**
     * ADR-0010 §4: if the admin receiver recorded a removal that has not reached the parent yet
     * (the expedited worker is the fast path; this is the backstop), or the protection tier dropped
     * to NONE since the last loop, post one tamper alert.
     */
    private fun deviceAdminCheckOnce() {
        val entry = dagger.hilt.android.EntryPointAccessors.fromApplication(applicationContext, com.familyshield.agent.di.WorkerEntryPoint::class.java)
        val admin = entry.deviceAdminManager()
        val tier = admin.tier()
        val previous = com.familyshield.agent.security.TamperState.lastTier(this)
            ?.let { runCatching { com.familyshield.agent.security.ProtectionTier.valueOf(it) }.getOrNull() }
        com.familyshield.agent.security.TamperState.setLastTier(this, tier.name)
        val dropped = previous != null && com.familyshield.agent.security.TamperPolicy.shouldAlertOnTier(previous, tier)
        if (com.familyshield.agent.security.TamperState.isAdminDisabledPending(this) || dropped) {
            // Issue #225: reuse the timestamp onDisabled recorded so this enqueue and the receiver's
            // expedited work carry the same dedupe key; only a drop with no recorded event stamps now.
            val eventAtMs = com.familyshield.agent.security.TamperState.adminDisabledAtMs(this)
                .takeIf { it > 0L }
                ?: System.currentTimeMillis().also {
                    com.familyshield.agent.security.TamperState.setAdminDisabledAt(this, it)
                }
            com.familyshield.agent.security.TamperAlertWorker.enqueue(
                this,
                com.familyshield.agent.security.TamperAlertWorker.TYPE_ADMIN_REMOVED,
                eventAtMs = eventAtMs,
            )
        }
    }

    /** Feature #20: posts a vpn_detected warning when the active network routes through a VPN. */
    private suspend fun vpnCheckOnce(nowMs: Long) {
        val cm = getSystemService(ConnectivityManager::class.java) ?: return
        val caps = cm.getNetworkCapabilities(cm.activeNetwork)
        if (!VpnDetectPolicy.hasVpnTransport(caps)) return
        // Plan 1.4: Android runs one VPN at a time — while our own sinkhole holds the slot, the transport is ours.
        if (com.familyshield.agent.vpn.VpnState.isEstablished(this)) return
        if (!AlertThrottlePolicy.shouldAlert(settings.tamperAlertTimestamp(VpnDetectPolicy.TYPE), nowMs)) return
        val childId = settings.childId() ?: return
        runCatching {
            api.postInternalAlert(
                AlertDto(
                    childId = childId,
                    deviceId = settings.deviceId(),
                    severity = "warning",
                    category = "vpn_detected",
                    title = "VPN active",
                    body = "A VPN is routing this device's traffic around the filter",
                    metadata = emptyMap(),
                ),
            )
        }.onSuccess {
            // NOTE: timestamp recorded only on success so a failed POST does not throttle retries.
            settings.recordTamperAlert(VpnDetectPolicy.TYPE, nowMs)
        }
    }

    companion object {
        const val TYPE_PRIVATE_DNS = "private_dns_bypass"
        const val TYPE_OVERLAY_REVOKED = "overlay_revoked"

        /** Action that triggers an immediate single ping + flush (locate_now command). */
        const val ACTION_PING_NOW: String = "com.familyshield.agent.action.PING_NOW"

        /** Action delivered by [stop] so [onDestroy] distinguishes intentional teardown from an OS kill. */
        const val ACTION_STOP: String = "com.familyshield.agent.action.STOP_LOCATION"

        @Volatile
        private var stopRequestedFromCaller: Boolean = false

        fun stop(context: android.content.Context) {
            stopRequestedFromCaller = true
            if (isServiceRunning) {
                runCatching {
                    context.startService(Intent(context, LocationService::class.java).setAction(ACTION_STOP))
                }
            }
            runCatching { context.stopService(Intent(context, LocationService::class.java)) }
        }

        /** Issue #231: durable `DeviceCommand.id` carried from the dispatcher for the deferred ack. */
        const val EXTRA_COMMAND_ID: String = "com.familyshield.agent.extra.COMMAND_ID"

        /** True while LocationService is active in foreground with updates running. */
        @Volatile
        var isServiceRunning: Boolean = false
            internal set

        /**
         * Serializes ping flushes across LocationService and PendingPingWorker (same process):
         * without it, concurrent flushes could upload duplicates or delete freshly persisted
         * pings from Room before they were sent.
         */
        internal val FLUSH_MUTEX: Mutex = Mutex()

        /** #1454 item 2: checks whether the system Location switch is turned on. */
        internal fun isSystemLocationEnabled(context: android.content.Context): Boolean {
            val lm = context.getSystemService(android.location.LocationManager::class.java) ?: return true
            return runCatching { androidx.core.location.LocationManagerCompat.isLocationEnabled(lm) }.getOrDefault(true)
        }

        internal const val CHANNEL_ID = "location_ongoing"
        internal const val LEGACY_CHANNEL_ID = "location"
        internal const val CHANNEL_IMPORTANCE = NotificationManager.IMPORTANCE_LOW
        private const val TAG = "LocationService"
        private const val NOTIFICATION_ID = 1001
        private const val STATIONARY_INTERVAL_MS = 5L * 60L * 1000L
        private const val MOVING_INTERVAL_MS = 30L * 1000L
        private const val FASTEST_INTERVAL_MS = 30L * 1000L
        private const val FLUSH_INTERVAL_MS = 60L * 1000L
    }
}
