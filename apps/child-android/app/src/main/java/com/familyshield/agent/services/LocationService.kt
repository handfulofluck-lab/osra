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
import com.familyshield.agent.commands.CommandDispatcher
import com.familyshield.agent.commands.LocateFix
import com.familyshield.agent.data.ConsentState
import com.familyshield.agent.location.FixPoint
import com.familyshield.agent.location.LocationFreshnessPolicy
import com.familyshield.agent.network.ApiService
import com.familyshield.agent.network.dto.LocationPingDto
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
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.delay
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch

/**
 * Foreground location service: FusedLocationProviderClient with PRIORITY_BALANCED_POWER_ACCURACY
 * and an adaptive interval (30 s while moving, walking included, 5 min stationary). Pings are batched in
 * memory and flushed to POST /v1/location/ping from a 60 s loop, and while the phone rests also when a
 * position arrives or a contact with the server ends (#2335), because that loop then stands still; on failure they are persisted in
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
    @Inject lateinit var dispatcher: CommandDispatcher
    @Inject lateinit var consentState: ConsentState
    @Inject lateinit var foregroundHost: ForegroundCommandHost
    @Inject lateinit var usage: UsageReporter
    @Inject lateinit var positions: PositionUploads

    private val serviceScope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private lateinit var fused: com.google.android.gms.location.FusedLocationProviderClient

    @Volatile private var serviceStartedElapsedMs: Long = 0L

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
                    paired = settings.isManagedToStartNewSync(),
                    deviceId = settings.deviceIdSync(),
                    consentPaused = consentState.isPaused(),
                    launchBlockIfOff = true,
                )
            }
        }
    }

    @Volatile private var flushLoopStarted = false
    @Volatile private var explicitStopRequested = false

    /** #1867: the service's own requests for a fresh fix; only the flush loop starts one. */
    @Volatile private var lastFreshAskElapsedMs: Long? = null
    @Volatile private var failedFreshAsks = 0
    @Volatile private var freshAskRunning = false

    /** A position of a subscription that was asked for in [askedIn]. */
    private inner class UpdatesCallback(private val askedIn: CollectionPeriod) : LocationCallback() {
        override fun onLocationResult(result: LocationResult) {
            for (location in result.locations) onLocation(askedIn, location)
            updates.check()
            uploadWhileAwake()
        }
    }

    private val updates = PositionUpdates(
        period = { positions.periodForRequest() },
        request = ::requestUpdates,
        intervalMs = STATIONARY_INTERVAL_MS,
    )

    override fun onCreate() {
        super.onCreate()
        fused = LocationServices.getFusedLocationProviderClient(this)
        createNotificationChannel()
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        val holdsWakeLock = intent?.getBooleanExtra(EXTRA_HOLDS_WAKE_LOCK, false) == true
        if (intent?.action == ACTION_STOP) {
            if (holdsWakeLock) LocateWakeLock.release()
            explicitStopRequested = true
            stopRequestedFromCaller = true
            isServiceRunning = false
            foregroundHost.unregisterLocationHost()
            stopSelf()
            return START_NOT_STICKY
        }
        val fgsStarted = startForegroundCompat()
        if (!fgsStarted) {
            if (holdsWakeLock) LocateWakeLock.release()
            explicitStopRequested = true
            isServiceRunning = false
            foregroundHost.unregisterLocationHost()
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
                paired = settings.isManagedToStartNewSync(),
                deviceId = settings.deviceIdSync(),
                consentPaused = consentState.isPaused(),
                launchBlockIfOff = true,
            )
        }
        com.familyshield.agent.security.UnboundTamperWatch.ensureStarted(applicationContext)
        runCatching {
            com.familyshield.agent.recovery.ServiceRevivalScheduler.armStandingWatchdogIfNeeded(
                context = applicationContext,
                paired = settings.isManagedWhenAlreadyActiveSync(),
                consentPaused = consentState.isPaused(),
                unlinkPending = settings.unlinkPendingSync(),
            )
        }
        // #1151: a recreated foreground service must refresh rules immediately after process death.
        WorkScheduler.syncNowAtStartup(this)
        // #1867: keep the current interval. Every command and every revival comes through here, and going back
        // to 5 minutes each time slowed down a phone that is on the move.
        updates.start()
        if (!flushLoopStarted) {
            flushLoopStarted = true
            serviceStartedElapsedMs = SystemClock.elapsedRealtime()
            serviceScope.launch {
                var wasInteractive = isInteractive()
                while (isActive) {
                    delay(FLUSH_INTERVAL_MS)
                    val interactive = isInteractive()
                    runCatching { updates.check() }
                    // #1867: in its own coroutine, because a fix may take 30 s and the checks below must not wait.
                    runCatching { askForFreshFixIfStale() }
                    // #353: a stationary batch waits until its oldest ping or the last upload is 10 minutes old.
                    uploadWhileAwake()
                    // Feature #29: live-activity heartbeat (foreground app + total minutes), only while
                    // the screen is on, plus one "idle" snapshot on the tick after it turns off (#353).
                    if (IdleCadence.shouldPostLiveActivity(interactive, wasInteractive)) {
                        serviceScope.launch { runCatching { usage.postLiveActivity(screenOn = interactive) } }
                    }
                    wasInteractive = interactive
                }
            }
        }
        foregroundHost.registerLocationHost(onAfterPollSuccess = { uploadWhileAwake() })
        if (intent?.action == ACTION_PING_NOW) {
            // Issue #231: the row id travels with the intent so this service can ack `locate_now`
            // once it knows whether a fix exists — the dispatcher deliberately does not.
            val commandId = intent.getStringExtra(EXTRA_COMMAND_ID)
            serviceScope.launch { locateNowOnce(commandId, holdsWakeLock) }
        } else if (holdsWakeLock) {
            LocateWakeLock.release()
        }
        return START_STICKY
    }

    override fun onTaskRemoved(rootIntent: Intent?) {
        val wasExplicitStop = explicitStopRequested || stopRequestedFromCaller
        runCatching {
            com.familyshield.agent.recovery.ServiceRevivalScheduler.scheduleIfNeeded(
                context = applicationContext,
                paired = settings.isManagedWhenAlreadyActiveSync(),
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
        foregroundHost.unregisterLocationHost()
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
                paired = settings.isManagedWhenAlreadyActiveSync(),
                consentPaused = consentState.isPaused(),
                unlinkPending = settings.unlinkPendingSync(),
                explicitlyStopping = wasExplicitStop,
            )
        }.onFailure { Log.w(TAG, "could not schedule revival on location service destroy", it) }
        updates.stop()
        serviceScope.cancel()
        super.onDestroy()
    }

    override fun onBind(intent: Intent?): IBinder? = null

    /**
     * Plan 1.7 + Issue #1054: `locate_now` runs the two-stage fresh-fix strategy via
     * [LocationFixFetcher.fetchLocation] (Stage 1: high-accuracy up to
     * [com.familyshield.agent.commands.LocatePolicy.HIGH_ACCURACY_TIMEOUT_MS]; Stage 2:
     * balanced-power fallback up to [com.familyshield.agent.commands.LocatePolicy.BALANCED_FALLBACK_TIMEOUT_MS];
     * Stage 3: last known fix if within [com.familyshield.agent.commands.LocatePolicy.MAX_CACHED_AGE_MS]).
     * Either way the ping is flushed at once so the parent's map moves within the timeout, not at
     * the next batch, and any wake lock handed over by [CommandDispatcher] is always released in `finally`.
     *
     * Issue #231: [commandId] is the durable row from the poll (null on the FCM path, which has no
     * row). The ack is sent after the flush attempt and says whether a fix was obtained — a started
     * service is not an effect the parent can see, so the dispatcher defers this ack to here.
     */
    private suspend fun locateNowOnce(commandId: String?, holdsWakeLock: Boolean = false) {
        try {
            if (!isSystemLocationEnabled(this)) {
                Log.w(TAG, "locate_now: system location services are disabled; acking failed immediately")
                dispatcher.ackLocateNow(commandId, null, uploaded = false, locationServicesEnabled = false)
                return
            }
            // While paused nothing is asked for. No ack, so the command is offered again.
            val askedIn = positions.periodForRequest() ?: return
            val fetched = LocationFixFetcher.fetchLocation(fused)
            val fix: LocateFix? = when (fetched.choice) {
                com.familyshield.agent.commands.LocatePolicy.Choice.FRESH -> {
                    onLocation(askedIn, fetched.location!!)
                    LocateFix.FRESH
                }
                com.familyshield.agent.commands.LocatePolicy.Choice.CACHED -> {
                    onLocation(askedIn, fetched.location!!)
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
            // A command from before a pause or another pairing gets no ok: its position was refused.
            val samePeriod = askedIn == positions.periodForRequest()
            val uploaded = samePeriod && (flushed || fetched.location?.let(::isOnServer) == true)
            if (fix != null && !uploaded) {
                Log.w(TAG, "locate_now: fix obtained but not uploaded; no ack, the command is re-offered at 120 s")
            }
            dispatcher.ackLocateNow(commandId, fix, uploaded)
        } finally {
            if (holdsWakeLock) LocateWakeLock.release()
        }
    }

    /** When [location] was taken, in ms since boot. */
    private fun takenAtMs(location: Location): Long = LocationFreshnessPolicy.takenAtMs(
        fixElapsedNanos = location.elapsedRealtimeNanos,
        fixWallMs = location.time,
        nowMs = SystemClock.elapsedRealtime(),
        nowWallMs = System.currentTimeMillis(),
    )

    /** #1867: true when the server has this position, or a newer one, from this pairing. */
    private fun isOnServer(location: Location): Boolean = positions.isOnServer(takenAtMs(location))

    /**
     * Queues one ping and adapts the update interval to whether the phone moves. Returns false for a fix
     * that is not queued: not newer than the last one (#1867), asked for in another period than the present one
     * ([askedIn]), or from a consent pause ([PositionUploads.add]).
     */
    private fun onLocation(askedIn: CollectionPeriod?, location: Location): Boolean {
        val takenAt = takenAtMs(location)
        val ping = LocationPingDto(
            lat = location.latitude,
            lng = location.longitude,
            accuracyM = location.accuracy,
            timestamp = Instant.ofEpochMilli(location.time).toString(),
        )
        val (queued, moving) = positions.add(
            askedIn,
            FixPoint(
                takenAtMs = takenAt,
                lat = location.latitude,
                lng = location.longitude,
                accuracyM = location.accuracy,
                speedMps = if (location.hasSpeed()) location.speed else null,
            ),
            ping,
        )
        val ageS = (SystemClock.elapsedRealtime() - takenAt) / 1000L
        Log.i(
            TAG,
            "fix: taken=${ping.timestamp} age_s=$ageS provider=${location.provider} " +
                "accuracy=${LocationFreshnessPolicy.accuracyBucket(location.accuracy)} queued=$queued moving=$moving",
        )
        if (!queued) return false
        val desired = if (moving) MOVING_INTERVAL_MS else STATIONARY_INTERVAL_MS
        if (desired != updates.intervalMs) updates.start(desired)
        return true
    }

    /**
     * #1867: when the newest fix is older than a stationary interval, the regular updates have dried up or
     * repeat a cached fix. Ask for one that is at most a minute old, on the same low-power priority.
     */
    private fun askForFreshFixIfStale() {
        if (settings.childNoticeWaiting()) return // #1374
        if (freshAskRunning || consentState.isPaused() || !hasLocationPermission() || !isSystemLocationEnabled(this)) return
        val now = SystemClock.elapsedRealtime()
        val newest = positions.newestTakenMs()
        if (!LocationFreshnessPolicy.refreshDue(newest, serviceStartedElapsedMs, lastFreshAskElapsedMs, failedFreshAsks, now)) return
        val askedIn = positions.periodForRequest() ?: return
        lastFreshAskElapsedMs = now
        freshAskRunning = true
        serviceScope.launch {
            try {
                val fix = freshBalancedFix()
                val newer = fix != null && onLocation(askedIn, fix)
                uploadWhileAwake()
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

    /** For [PositionUpdates]: null without location permission. */
    private fun requestUpdates(askedIn: CollectionPeriod, interval: Long): (() -> Unit)? {
        if (!hasLocationPermission()) return null
        // #1374: no updates before the child's notice was displayed; the next check asks again. `locateNowOnce` does not
        // come through here: the dispatcher refuses the parent's `locate_now` itself, and an SOS does not wait.
        if (settings.childNoticeWaiting()) return null
        val request = LocationRequest.create()
            .setPriority(Priority.PRIORITY_BALANCED_POWER_ACCURACY)
            .setInterval(interval)
            .setFastestInterval(FASTEST_INTERVAL_MS)
        val callback = UpdatesCallback(askedIn)
        return try {
            fused.requestLocationUpdates(request, callback, Looper.getMainLooper())
            val end: () -> Unit = { fused.removeLocationUpdates(callback) }
            end
        } catch (e: SecurityException) {
            null // Permission revoked between check and request; the next check retries.
        }
    }

    /**
     * Uploads everything that waits ([PositionUploads.flush]).
     *
     * Issue #231 review: returns **true only when all of it is on the server**, so the batch with the caller's point
     * too. It returns false when consent is paused (the pings are discarded, never uploaded), when there was nothing
     * to upload, and when the upload failed (the rest waits in Room). `locateNowOnce` uses this to withhold the `ok`
     * ack; [uploadWhileAwake] ignores it, because Room is the durable retry for that path.
     */
    suspend fun flushPings(): Boolean = noting { positions.flush() }

    /**
     * #2335: uploads if it is time ([PositionUploads.flushIfDue]). Called from the 60 s loop, and because that loop's
     * wait stands still while the processor sleeps, also when a position has just arrived or a contact with the server
     * has just ended. In its own coroutine, because neither of them may wait for an upload. The phone is kept awake
     * from here on, since it may sleep again before the coroutine starts, and is let go however the coroutine ends.
     */
    private fun uploadWhileAwake() {
        val letGo = positions.stayAwake()
        serviceScope.launch { runCatching { noting { positions.flushIfDue() } } }.invokeOnCompletion { letGo() }
    }

    private suspend fun noting(upload: suspend () -> PositionUploads.Outcome?): Boolean {
        val before = positions.lastUploadMs()
        val outcome = upload()
        val last = positions.lastUploadMs()
        if (last != null && last != before) foregroundHost.noteSuccessfulHttp(last)
        if (outcome != PositionUploads.Outcome.UPLOADED) return false
        // #1357 (M6): the four-hour floor measures from the newest upload, so a running service
        // keeps the fallback worker quiet instead of letting it fire on a stale timestamp.
        runCatching { settings.recordLocationFix(System.currentTimeMillis()) }
        return true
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

    companion object {
        const val TYPE_PRIVATE_DNS = ForegroundCommandHost.TYPE_PRIVATE_DNS
        const val TYPE_OVERLAY_REVOKED = ForegroundCommandHost.TYPE_OVERLAY_REVOKED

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

        /** Issue #1054: true when [CommandDispatcher] acquired [LocateWakeLock] for this locate_now handoff. */
        const val EXTRA_HOLDS_WAKE_LOCK: String = "com.familyshield.agent.extra.HOLDS_WAKE_LOCK"

        /** True while LocationService is active in foreground with updates running. */
        @Volatile
        var isServiceRunning: Boolean = false
            internal set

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
