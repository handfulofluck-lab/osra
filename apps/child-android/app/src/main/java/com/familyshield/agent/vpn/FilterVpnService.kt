package com.familyshield.agent.vpn

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import android.net.VpnService
import android.os.Build
import android.os.Handler
import android.os.ParcelFileDescriptor
import android.util.Log
import com.familyshield.agent.BuildConfig
import com.familyshield.agent.R
import com.familyshield.agent.data.BlocklistStore
import com.familyshield.agent.data.RuleRepository
import com.familyshield.agent.security.TamperAlertWorker
import com.familyshield.agent.setup.PairingActivity
import dagger.hilt.android.AndroidEntryPoint
import java.io.FileInputStream
import java.io.FileOutputStream
import java.net.DatagramPacket
import java.net.DatagramSocket
import java.net.Inet4Address
import java.net.InetAddress
import java.net.InetSocketAddress
import java.net.SocketTimeoutException
import java.util.concurrent.ExecutorService
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicBoolean
import javax.inject.Inject
import kotlinx.coroutines.cancel
import kotlinx.coroutines.launch

/**
 * The local DNS sinkhole (plan item 1.4, ADR-0015). A [VpnService] whose tunnel carries only the
 * device's DNS traffic in normal operation: the tunnel's resolver address is routed into the TUN,
 * every other destination stays on the real network, so the agent never sees or proxies the
 * child's payload traffic. Each query is answered by [DnsFilterPolicy] — forwarded upstream through
 * a protected socket, sunk to 0.0.0.0, or rewritten to the search engine's enforcement host.
 *
 * In **pause-internet** mode the tunnel takes the default route instead and everything that lands
 * in it is dropped on the floor, which is what "the internet is paused" has to mean on a phone
 * without a device owner; the parent's always-allowed apps, the agent itself and — in this mode only —
 * Google Play services are excluded from the tunnel with `addDisallowedApplication`, so they keep
 * working (#458: without the Play services exclusion, FCM cannot reconnect during a pause and a
 * `resume_internet` waits for the next poll). [TunnelBypassPolicy] holds that list.
 *
 * Limits recorded in the ADR: a Private DNS (DoT) setting or an in-app DoH resolver bypasses a DNS
 * sinkhole — onboarding asks the parent to set Private DNS to "Off"/"Automatic" (Android uses the
 * VPN resolver when it is), and the accessibility guard watches the Private DNS screen like any
 * other protection screen. IPv6 queries are answered by the same table (AAAA → `::`).
 */
@AndroidEntryPoint
class FilterVpnService : VpnService() {
    @Inject lateinit var rules: RuleRepository
    @Inject lateinit var blocklist: BlocklistStore
    @Inject lateinit var helplineReporter: HelplineAlertReporter
    @Inject lateinit var api: com.familyshield.agent.network.ApiService
    @Inject lateinit var settings: com.familyshield.agent.data.AgentSettings
    // S1 (osra-security#39): this service became a collector in #830/#841, so it is the one collector that
    // has to consult the consent pause itself. ADR-0008 §3 pauses enforcement and collection together.
    @Inject lateinit var consent: com.familyshield.agent.data.ConsentState

    /** host → the last time a `web_threat` was posted, so one page load is one attempt. */
    private val lastSiteAlert = java.util.concurrent.ConcurrentHashMap<String, Long>()
    /** host → the last time a visit row was written; a new visit counts only after the quiet gap. */
    private val lastSiteVisit = java.util.concurrent.ConcurrentHashMap<String, Long>()
    private class PendingVisit(val blocked: Boolean, val consentPeriod: String?)

    /** #830 B2: hosts waiting for the next batched upload, capped by [SITE_VISIT_BATCH_MAX]. */
    private val pendingVisits = java.util.LinkedHashMap<String, PendingVisit>()
    private val pendingVisitsLock = Any()
    private val visitFlusherStarted = java.util.concurrent.atomic.AtomicBoolean(false)

    private var tun: ParcelFileDescriptor? = null
    // A failed re-mode can close the old descriptor before Android delivers its revocation callback.
    private val hadEstablishedTunnel = AtomicBoolean(false)
    private val lifecycleHandler by lazy { Handler(mainLooper) }
    private var mode: String = MODE_DNS
    private val instanceId: Long = instanceSeq.incrementAndGet()
    @Volatile private var authorizedMode: String = MODE_DNS
    @Volatile private var serviceStopping: Boolean = false
    @Volatile private var explicitStopRequested: Boolean = false
    @Volatile private var tunnelBypassApps: List<String> = emptyList()

    private fun buildCommittedPolicySnapshot(): WebFilterConnectionReset.PolicySnapshot {
        val set = rules.cachedRules()
        return WebFilterConnectionReset.PolicySnapshot(
            dnsConfig = configFor(set),
            alwaysAllowedApps = set?.alwaysAllowedApps.orEmpty(),
            webFilter = set?.webFilter,
        )
    }

    private val transientResetController = WebFilterConnectionReset.TransientTunnelController(
        serviceInstanceId = {
            if (serviceStopping || currentInstanceId != instanceId || activeInstance !== this) 0L else instanceId
        },
        serviceDispatcher = WebFilterConnectionReset.ServiceDispatcher { block ->
            kotlinx.coroutines.withContext(kotlinx.coroutines.Dispatchers.Main.immediate) { block() }
        },
        prepareCommittedPolicy = { runCatching { rules.currentRules() } },
        readCommittedPolicyOnServiceThread = { buildCommittedPolicySnapshot() },
        applyPolicyOnServiceThread = { snapshot ->
            upstream = systemDnsServers()
            config = snapshot.dnsConfig
        },
        activeModeOnServiceThread = { tunnelMode },
        openModeOnServiceThread = { wanted, snapshot -> openTunnelForMode(wanted, snapshot) },
        closeTunnelOnServiceThread = { stopTunnel() },
        onTerminalTunnelLossOnServiceThread = { expectedInstance, authorityEpoch, terminalOutcome ->
            handleTerminalResetLossOnMain(expectedInstance, authorityEpoch, terminalOutcome)
        },
        isInternetPausedOnServiceThread = { rules.isInternetPaused() },
        isConsentPausedOnServiceThread = { consent.isPaused() },
        isLockActiveOnServiceThread = { com.familyshield.agent.enforcement.LockState.isActive(this) },
    )
    private val running = AtomicBoolean(false)
    private val generation = java.util.concurrent.atomic.AtomicInteger(0)
    private var pump: Thread? = null
    private val workers: ExecutorService = Executors.newFixedThreadPool(4)
    @Volatile private var config: DnsFilterPolicy.Config = DnsFilterPolicy.Config()
    @Volatile private var upstream: List<InetAddress> = emptyList()
    // #1439: keep the running DNS sinkhole table in lockstep with every RuleRepository sync/commit.
    private val rulesAppliedListener: () -> Unit = { applyRules(rules.cachedRules()) }

    override fun onCreate() {
        super.onCreate()
        isRunning = true
        currentInstanceId = instanceId
        activeInstance = this
        rules.addRulesAppliedListener(rulesAppliedListener)
        com.familyshield.agent.security.UnboundTamperWatch.ensureStarted(applicationContext)
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        when (intent?.action) {
            ACTION_STOP -> {
                explicitStopRequested = true
                serviceStopping = true
                transientResetController.handleServiceStopOnServiceThread()
                completeAllPendingResets(WebFilterConnectionReset.TransitionOutcome.STOPPED)
                hadEstablishedTunnel.set(false)
                VpnState.clearFilterLoss(this)
                stopSelf()
                return START_NOT_STICKY
            }
            ACTION_RELOAD -> { reloadConfig(); return START_STICKY }
            ACTION_FLUSH_VISITS -> { flushSiteVisits(); return START_STICKY }
            ACTION_FLUSH_DNS_CACHE -> {
                val targetInstance = intent.getLongExtra(EXTRA_TARGET_INSTANCE_ID, 0L)
                when (
                    WebFilterConnectionReset.decideDnsCacheFlush(
                        targetInstanceId = targetInstance,
                        currentInstanceId = instanceId,
                        serviceStopping = serviceStopping,
                        stopRequested = stopRequestedFromCaller || explicitStopRequested,
                        activeMode = tunnelMode,
                        hadEstablishedTunnel = hadEstablishedTunnel.get(),
                        internetPaused = rules.isInternetPaused(),
                        consentPaused = consent.isPaused(),
                        transientResetActive = transientResetController.activeTransientEpochOnServiceThread() != null,
                    )
                ) {
                    WebFilterConnectionReset.DnsFlushAction.APPLY -> {
                        openTunnelForMode(MODE_DNS, buildCommittedPolicySnapshot())
                        return START_STICKY
                    }
                    WebFilterConnectionReset.DnsFlushAction.STOP_UNESTABLISHED -> {
                        stopSelf()
                        return START_NOT_STICKY
                    }
                    WebFilterConnectionReset.DnsFlushAction.IGNORE -> return START_STICKY
                }
            }
            ACTION_RESET_CONNECTIONS -> {
                val reqId = intent.getStringExtra(EXTRA_RESET_REQUEST_ID)
                val targetInstance = intent.getLongExtra(EXTRA_TARGET_INSTANCE_ID, 0L)
                if (targetInstance <= 0L || targetInstance != instanceId || serviceStopping) {
                    if (reqId != null) {
                        pendingResetRequests.remove(reqId)?.complete(WebFilterConnectionReset.TransitionOutcome.EXPIRED_INSTANCE)
                    }
                    return START_STICKY
                }
                scope.launch {
                    val outcome = transientResetController.executeReset(requestInstanceId = targetInstance)
                    if (reqId != null) {
                        pendingResetRequests.remove(reqId)?.complete(outcome)
                    }
                }
                return START_STICKY
            }
        }
        val wanted = intent?.getStringExtra(EXTRA_MODE) ?: VpnState.mode(this)
        explicitStopRequested = false
        stopRequestedFromCaller = false
        serviceStopping = false
        authorizedMode = wanted
        VpnState.setMode(this, wanted)
        startForegroundCompat()
        com.familyshield.agent.security.UnboundTamperWatch.ensureStarted(applicationContext)
        runCatching {
            com.familyshield.agent.recovery.ServiceRevivalScheduler.armStandingWatchdogIfNeeded(
                context = applicationContext,
                paired = settings.isManagedWhenAlreadyActiveSync(),
                consentPaused = consent.isPaused(),
                unlinkPending = settings.unlinkPendingSync(),
            )
        }
        transientResetController.handleAuthoritativeStartOnServiceThread(wanted)
        reloadConfig()
        return START_STICKY
    }

    override fun onTaskRemoved(rootIntent: Intent?) {
        val wasExplicitStop = explicitStopRequested || stopRequestedFromCaller
        runCatching {
            com.familyshield.agent.recovery.ServiceRevivalScheduler.scheduleIfNeeded(
                context = applicationContext,
                paired = settings.isManagedWhenAlreadyActiveSync() && VpnState.isEnabled(this),
                consentPaused = consent.isPaused(),
                unlinkPending = settings.unlinkPendingSync(),
                explicitlyStopping = wasExplicitStop,
            )
        }.onFailure { Log.w(TAG, "could not schedule revival on VPN task removal", it) }
        super.onTaskRemoved(rootIntent)
    }

    override fun onRevoke() {
        lifecycleHandler.post {
            Log.w(TAG, "VPN revoked")
            explicitStopRequested = true
            serviceStopping = true
            try {
                if (VpnState.recordFilterLoss(this, settings, consent, hadEstablishedTunnel.getAndSet(false))) {
                    TamperAlertWorker.enqueueAndPostImmediately(this, TamperAlertWorker.TYPE_VPN_REVOKED, eventAtMs = System.currentTimeMillis())
                }
            } finally {
                transientResetController.handleServiceStopOnServiceThread()
                completeAllPendingResets(WebFilterConnectionReset.TransitionOutcome.STOPPED)
                stopSelf()
            }
        }
    }

    override fun onDestroy() {
        val wasExplicitStop = explicitStopRequested || stopRequestedFromCaller
        stopRequestedFromCaller = false
        serviceStopping = true
        rules.removeRulesAppliedListener(rulesAppliedListener)
        transientResetController.handleServiceStopOnServiceThread()
        completeAllPendingResets(WebFilterConnectionReset.TransitionOutcome.STOPPED)
        if (activeInstance === this) activeInstance = null
        if (currentInstanceId == instanceId) currentInstanceId = 0L
        scope.cancel()
        workers.shutdownNow()
        isRunning = false
        com.familyshield.agent.security.UnboundTamperWatch.stopIfNoHostRunning()
        runCatching {
            com.familyshield.agent.recovery.ServiceRevivalScheduler.scheduleIfNeeded(
                context = applicationContext,
                paired = settings.isManagedWhenAlreadyActiveSync() && VpnState.isEnabled(this),
                consentPaused = consent.isPaused(),
                unlinkPending = settings.unlinkPendingSync(),
                explicitlyStopping = wasExplicitStop,
            )
        }.onFailure { Log.w(TAG, "could not schedule revival on VPN destroy", it) }
        super.onDestroy()
    }

    internal fun onConsentChangedMain(pausedNow: Boolean) {
        if (serviceStopping) return
        transientResetController.handleConsentChangedOnServiceThread(pausedNow)
    }

    private val scope = kotlinx.coroutines.CoroutineScope(kotlinx.coroutines.SupervisorJob() + kotlinx.coroutines.Dispatchers.IO)

    /**
     * Re-reads the table: first from whatever is cached or on disk (so a fresh process is filtering
     * within milliseconds of the tunnel coming up), then again after a server refresh so a rule the
     * parent just saved is live without waiting for the periodic sync.
     */
    private fun reloadConfig() {
        upstream = systemDnsServers()
        applyRules(rules.cachedRules())
        scope.launch {
            applyRules(rules.currentRules())
            runCatching { rules.refresh() }.getOrNull()?.let { applyRules(it) }
        }
    }

    private fun applyRules(set: com.familyshield.agent.network.dto.RuleSetDto?) {
        config = configFor(set)
    }

    /**
     * The **only** place a [DnsFilterPolicy.Config] is built. Kimi Code's F1 on #1307: the committed snapshot
     * (`buildCommittedPolicySnapshot`) used to build its own config and dropped the app-derived domains, so a
     * reset or restart silently stopped sinking a blocked app's websites while `applyRules` was correct. One
     * builder means a third writer cannot reintroduce that divergence.
     */
    private fun configFor(set: com.familyshield.agent.network.dto.RuleSetDto?): DnsFilterPolicy.Config {
        val wf = set?.webFilter
        // #1305 item 5: a blocked app also blocks the domains that serve it. Derived from the app rules on every
        // config build, so unblocking the app removes them without a second list to keep in step.
        val appBlockedDomains = AppDomainBlockPolicy.blockedDomains(set?.appRules ?: emptyList())
        return DnsFilterPolicy.Config(
            pausedInternet = rules.isInternetPaused(),
            siteNamesEnabled = rules.siteNamesEnabled(),
            safeSearch = wf?.safeSearchEnforced ?: false,
            youtubeMode = wf?.youtubeRestrictedMode ?: "off",
            allowedDomains = wf?.allowedDomains ?: emptyList(),
            blockedDomains = (wf?.blockedDomains ?: emptyList()) + appBlockedDomains,
            categoryDomains = blocklist.domains(),
            // #1079: the two facts that decide whether those domains are the whole story. Without them the
            // table cannot tell an empty pack from a family that blocks nothing (Hydrogen's #1097 review).
            packLoaded = blocklist.packStored(),
            blockedCategories = wf?.blockedCategories ?: emptyList(),
            helplineDomains = blocklist.helplineDomains().keys,
        )
    }

    private fun openTunnel() {
        stopTunnel()
        val builder = Builder()
            .setSession(getString(R.string.app_name))
            .setMtu(MTU)
            .addAddress(TUN_ADDR, 32)
            .addDnsServer(TUN_DNS)
            .setBlocking(true)
        if (mode == MODE_SINKHOLE_ALL) {
            builder.addRoute("0.0.0.0", 0).addRoute("::", 0)
            builder.addAddress(TUN_ADDR6, 128)
        } else {
            // DNS-only: only the fake resolver is routed through us. IPv6 DNS: Android sends queries
            // to the VPN resolver (v4) once the VPN declares one, so no v6 route is needed.
            builder.addRoute(TUN_DNS, 32)
        }
        // Our own traffic, the FCM wake path (pause mode only) and the parent's always-allowed apps
        // bypass the tunnel entirely (#458). The list itself is a pure function so a row can pin it.
        val allowedApps = tunnelBypassApps.ifEmpty { rules.cachedRules()?.alwaysAllowedApps.orEmpty() }
        val bypass = TunnelBypassPolicy.excludedPackages(
            sinkholeAll = mode == MODE_SINKHOLE_ALL,
            selfPackage = packageName,
            alwaysAllowedApps = allowedApps,
        )
        for (pkg in bypass) {
            val result = runCatching { builder.addDisallowedApplication(pkg) }
            if (pkg == packageName) {
                Log.i(TAG, "agent tunnel exclusion accepted=${result.isSuccess}")
            }
        }
        val configure = Intent(this, PairingActivity::class.java)
        builder.setConfigureIntent(PendingIntent.getActivity(this, 0, configure, PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT))
        val fd = try {
            builder.establish()
        } catch (e: Exception) {
            Log.w(TAG, "establish failed", e); null
        }
        if (fd == null) {
            Log.w(TAG, "VPN not established (consent missing?)")
            VpnState.setEstablished(this, false)
            return
        }
        tun = fd
        VpnState.setEstablished(this, true)
        running.set(true)
        // #234: only now is there a tunnel. Set after the fd exists, never before, so the dispatcher's
        // wait cannot be satisfied by a service that failed to establish.
        tunnelMode = mode
        val gen = generation.incrementAndGet()
        pump = Thread({ pumpLoop(fd, gen) }, "osra-dns-sinkhole-$gen").also { it.isDaemon = true; it.start() }
        hadEstablishedTunnel.set(true)
        VpnState.clearFilterLoss(this)
        Log.i(TAG, "tunnel up, mode=$mode")
        val capabilities = runCatching {
            val manager = getSystemService(ConnectivityManager::class.java)
            manager?.activeNetwork?.let { manager.getNetworkCapabilities(it) }
        }.getOrNull()
        Log.i(
            TAG,
            "agent default network observed=${capabilities != null}" +
                " vpn=${capabilities?.hasTransport(NetworkCapabilities.TRANSPORT_VPN)}" +
                " validated=${capabilities?.hasCapability(NetworkCapabilities.NET_CAPABILITY_VALIDATED)}",
        )
    }

    private fun stopTunnel() {
        // Cleared first, before the fd closes: a re-mode must not briefly claim the old tunnel while
        // the new descriptor is being established (#234 review).
        tunnelMode = null
        running.set(false)
        runCatching { tun?.close() }
        tun = null
        pump = null
        VpnState.setEstablished(this, false)
    }

    private fun openTunnelForMode(
        wanted: String,
        snapshot: WebFilterConnectionReset.PolicySnapshot = buildCommittedPolicySnapshot(),
    ): Boolean {
        if (serviceStopping) return false
        upstream = systemDnsServers()
        config = snapshot.dnsConfig
        tunnelBypassApps = snapshot.alwaysAllowedApps
        mode = wanted
        openTunnel()
        return tun != null && tunnelMode == wanted
    }

    private fun pumpLoop(fd: ParcelFileDescriptor, gen: Int) {
        val input = FileInputStream(fd.fileDescriptor)
        val output = FileOutputStream(fd.fileDescriptor)
        val buf = ByteArray(MTU + 64)
        while (running.get() && generation.get() == gen) {
            val n = try { input.read(buf) } catch (e: Exception) {
                // A closed fd ends the loop; only a failure on the *current* tunnel is worth a warning.
                if (running.get() && generation.get() == gen) Log.w(TAG, "tun read: ${e.message}")
                break
            }
            if (n <= 0) continue
            val udp = IpPacket.parseUdp(buf, n) ?: continue // sink everything that is not UDP
            if (udp.dstPort != IpPacket.DNS_PORT) continue   // and every UDP that is not DNS
            val packet = buf.copyOf(n)
            workers.execute { answer(udp, packet, output) }
        }
    }

    private fun answer(udp: IpPacket.Udp, packet: ByteArray, output: FileOutputStream) {
        val q = DnsMessage.parseQuestion(packet, udp.payloadOffset, udp.payloadLength)
        val query = packet.copyOfRange(udp.payloadOffset, udp.payloadOffset + udp.payloadLength)
        val reply: ByteArray? = if (q == null) {
            forward(query)
        } else if (consent.isPaused()) {
            if (mode == MODE_SINKHOLE_ALL && authorizedMode == MODE_DNS) {
                transientResetController.interruptTransientHold()
            }
            // S1 (osra-security#39): while consent is withdrawn the tunnel filters nothing and records
            // nothing. Whatever was queued for upload is dropped here rather than flushed after a re-grant,
            // which is what made a withdrawn window's browsing history reach the server.
            synchronized(pendingVisitsLock) { pendingVisits.clear() }
            forward(query)
        } else {
            val d = DnsFilterPolicy.decide(q.name, config)
            when (d.action) {
                DnsFilterPolicy.Action.FORWARD -> {
                    // #1811 / #1827: helpline visits stay open and raise one deduped warning per
                    // service/day, never write to browsing history (matching Windows), and do not
                    // fire from a DNS lookup alone while Pause Internet / sinkhole-all drops traffic.
                    val outcome = HelplinePolicy.vpnForwardOutcome(
                        decision = d,
                        pausedInternet = config.pausedInternet,
                        sinkholeAll = mode == MODE_SINKHOLE_ALL,
                    )
                    if (outcome.reportHelplineAlert) {
                        HelplinePolicy.matchDomain(q.name, blocklist.helplineDomains())?.let { serviceId ->
                            helplineReporter.report(serviceId)
                        }
                    }
                    if (outcome.recordSiteVisit) {
                        // #830/#841: the visit row is gated inside recordSiteVisit, which uploads nothing
                        // while the flag is off. Both call sites are pinned by Reporting830WiringTest so a
                        // later merge cannot drop the feature and leave the tests green.
                        recordSiteVisit(q.name, blocked = false)
                    }
                    forward(query)
                }
                DnsFilterPolicy.Action.SINK -> {
                    if (config.pausedInternet) DnsMessage.buildNxDomain(query, q) else {
                        if (BuildConfig.DEBUG) {
                            Log.i(TAG, "sink ${q.name} (${d.reason})")
                        }
                        recordSiteVisit(q.name, blocked = true)
                        reportBlockedSite(q.name, d.reason)
                        DnsMessage.buildSink(query, q)
                    }
                }
                DnsFilterPolicy.Action.REWRITE -> {
                    if (d.reason == "safesearch") {
                        if (BuildConfig.DEBUG) {
                            val host = DnsFilterPolicy.normalize(q.name)
                            Log.i(TAG, "rewrite host=$host decision=REWRITE")
                        }
                    }
                    // #830 row 5: SafeSearch and YouTube Restricted Mode are enabled by default for every child,
                    // so Google, Bing, DuckDuckGo and YouTube lookups take REWRITE rather than FORWARD. Record the
                    // queried host (gated by SiteVisitGate); the CNAME target stays excluded by SiteVisitGate.
                    recordSiteVisit(q.name, blocked = false)
                    rewrite(query, q, d.target!!)
                }
            }
        }
        if (reply == null) return
        val ip = IpPacket.buildUdpReply(udp, reply)
        synchronized(output) { runCatching { output.write(ip) } }
    }

    /**
     * #830: a blocked site the child tried to open is one grouped `web_threat` row per host per UTC day.
     * A page load is many DNS queries, so a host is posted at most once per ten minutes and the count
     * increments on later attempts; the server never pushes an aggregate again (ADR-0029).
     */
    private fun reportBlockedSite(host: String, reason: String) {
        // S1: before AttemptCounter.next, not after it. The counter is persisted on disk, so a paused window
        // that incremented it would add its attempts to the first count the parent sees after a re-grant.
        if (consent.isPaused()) return
        if (!reason.startsWith("blocked_domain:") && !reason.startsWith("category:")) return
        // #841 review: the visit path normalises `q.name`, this one did not — mixed case or a trailing
        // dot split the quiet window, the attempt counter and the dedupe key, and slid past the
        // exclusion list. One normalised name, and an excluded or empty one is not reported at all.
        val name = DnsFilterPolicy.normalize(host)
        if (name.isEmpty() || SiteVisitGate.isExcludedHost(name)) return
        // #2519: collapse subdomains (`www.youtube.com`, `m.youtube.com`) onto the matching blocked
        // rule (`youtube.com`) for the quiet window, attempt counter, metadata domain, and dedupeKey
        // so one blocked site produces one calm daily alert instead of a stack of subdomain cards.
        val siteSubject = DnsFilterPolicy.blockedAlertSubject(name, reason)
        // Fable's blocker D: one read of the flag for the whole alert, so a single row cannot be built
        // half in each state; while it is off the quiet window and the counter use a hostless key, so the
        // parent's count is the day's total rather than the largest single host's.
        val siteNames = config.siteNamesEnabled
        val alertKey = if (siteNames) siteSubject else "blocked-day"
        val now = System.currentTimeMillis()
        val last = lastSiteAlert[alertKey]
        if (!com.familyshield.agent.enforcement.AlertKeys.siteAlertDue(last, now, SITE_ALERT_QUIET_MS)) return
        if (lastSiteAlert.size > 512) {
            lastSiteAlert.entries.removeIf { now - it.value > SITE_ALERT_QUIET_MS }
        }
        lastSiteAlert[alertKey] = now
        val day = java.time.LocalDate.now(java.time.ZoneOffset.UTC).toString()
        val attempts = com.familyshield.agent.enforcement.AttemptCounter.next(this, "web", alertKey, day)
        val period = settings.consentPeriodSync()
        scope.launch {
            runCatching {
                api.postInternalAlert(
                    com.familyshield.agent.network.dto.AlertDto(
                        childId = settings.childId(),
                        deviceId = settings.deviceId(),
                        severity = "info",
                        category = "web_threat",
                        // The filter sees a request for the address, not that a person opened the page.
                        title = "Blocked site",
                        body = "This device tried to connect to a blocked site, and OSRA stopped it. " +
                            "This can happen in the background, even if nobody opened the page.",
                        // Claude's ruling on #841 finding 5: with the flag off the attempt is still
                        // reported, but the parent gets a count with no host — no domain, a coarse reason
                        // (never the blocked word itself) and one row per day.
                        metadata = if (siteNames) {
                            mapOf("domain" to siteSubject, "reason" to reason)
                        } else {
                            mapOf("reason" to reason.substringBefore(':'))
                        },
                        dedupeKey = if (siteNames) {
                            com.familyshield.agent.enforcement.AlertKeys.blockedSite(siteSubject, day)
                        } else {
                            "web:$day"
                        },
                        attemptCount = attempts,
                        consentPeriod = period,
                    ),
                )
            }
        }
    }

    /**
     * #830: one `url` activity row per host per [SITE_VISIT_QUIET_MS], batched. The DNS filter sees
     * names, not pages, so the payload carries the host in `url` and `domain` and never a path; the
     * server also reduces anything a client sends to its host. With the flag off **no** name leaves the
     * phone, blocked or not ([SiteVisitGate], Fable's blocker A); the blocked attempt still reaches the
     * parent as a hostless count through its alert.
     */
    private fun recordSiteVisit(host: String, blocked: Boolean) {
        if (consent.isPaused()) return
        // One normalised name for the quiet window, the batch and the exclusion check: `q.name` arrives
        // with its DNS casing and a trailing dot, and two spellings of one host split the maps (#841).
        val name = DnsFilterPolicy.normalize(host)
        if (name.isEmpty()) return
        if (!SiteVisitGate.shouldUpload(config.siteNamesEnabled, blocked, SiteVisitGate.isExcludedHost(name))) return
        val now = System.currentTimeMillis()
        val last = lastSiteVisit[name]
        if (!com.familyshield.agent.enforcement.AlertKeys.siteAlertDue(last, now, SITE_VISIT_QUIET_MS)) return
        if (lastSiteVisit.size > 512) {
            lastSiteVisit.entries.removeIf { now - it.value > SITE_VISIT_QUIET_MS }
        }
        lastSiteVisit[name] = now
        val flushNow = synchronized(pendingVisitsLock) {
            pendingVisits[name] = PendingVisit(blocked, settings.consentPeriodSync())
            pendingVisits.size >= SITE_VISIT_BATCH_MAX
        }
        startVisitFlusher()
        if (flushNow) flushSiteVisits()
    }

    /** One flusher per service lifetime; the scope is cancelled in [onDestroy]. */
    private fun startVisitFlusher() {
        // One flusher, whatever the worker race: compare-and-set, not a check-then-set (#841 review).
        if (!visitFlusherStarted.compareAndSet(false, true)) return
        scope.launch {
            while (true) {
                kotlinx.coroutines.delay(SITE_VISIT_FLUSH_MS)
                flushSiteVisits()
            }
        }
    }

    /** Sends queued names as one batch; a failed upload drops them rather than replaying a day late. */
    private fun flushSiteVisits() {
        if (consent.isPaused()) {
            // S1: a pause drains the queue instead of uploading it. Without this the 60 s flusher posts the
            // withdrawn window's names on the next tick, or the moment consent comes back.
            synchronized(pendingVisitsLock) { pendingVisits.clear() }
            return
        }
        val batch: List<Pair<String, PendingVisit>>
        synchronized(pendingVisitsLock) {
            if (pendingVisits.isEmpty()) return
            batch = pendingVisits.entries.map { it.key to it.value }
            pendingVisits.clear()
        }
        scope.launch {
            val deviceId = settings.deviceId() ?: return@launch
            runCatching {
                api.postActivityEvents(
                    deviceId,
                    com.familyshield.agent.network.dto.ActivityEventBatchDto(
                        // The whole drained batch: the API accepts up to 200 events, and truncating to the
                        // queue cap after clearing the map dropped whatever four workers had just added.
                        events = batch.map { (host, visit) ->
                            com.familyshield.agent.network.dto.ActivityEventDto(
                                type = "url",
                                payload = mapOf("url" to host, "domain" to host, "blocked" to visit.blocked),
                                consentPeriod = visit.consentPeriod,
                            )
                        },
                    ),
                )
            }
        }
    }

    /** Sends [query] to the first reachable upstream resolver through a protected socket. */
    private fun forward(query: ByteArray): ByteArray? {
        val servers = upstream.ifEmpty { FALLBACK_DNS }
        for (server in servers) {
            val sock = try { DatagramSocket() } catch (e: Exception) { continue }
            try {
                if (!protect(sock)) continue
                sock.soTimeout = UPSTREAM_TIMEOUT_MS
                sock.send(DatagramPacket(query, query.size, InetSocketAddress(server, 53)))
                val resp = ByteArray(4096)
                val p = DatagramPacket(resp, resp.size)
                sock.receive(p)
                return resp.copyOf(p.length)
            } catch (e: SocketTimeoutException) {
                continue
            } catch (e: Exception) {
                continue
            } finally {
                sock.close()
            }
        }
        return null
    }

    /** CNAME rewrite: resolve [target] upstream for the query's type and answer `name CNAME target` + its addresses. */
    private fun rewrite(query: ByteArray, q: DnsMessage.Question, target: String): ByteArray? {
        // A fresh query for the target with the same id/type: header + encoded target name + type/class.
        val tq = java.io.ByteArrayOutputStream()
        tq.write(query, 0, 2); tq.write(0x01); tq.write(0x00); tq.write(0); tq.write(1); tq.write(ByteArray(6))
        tq.write(DnsMessage.encodeName(target)); tq.write(q.type ushr 8); tq.write(q.type and 0xff); tq.write(0); tq.write(1)
        val upstreamReply = forward(tq.toByteArray()) ?: return DnsMessage.buildSink(query, q)
        val addrs = DnsMessage.extractAddresses(upstreamReply, q.type)
        return DnsMessage.buildRewrite(query, q, target, addrs)
    }

    private fun systemDnsServers(): List<InetAddress> {
        val cm = getSystemService(ConnectivityManager::class.java) ?: return emptyList()
        val servers = ArrayList<InetAddress>()
        for (network in cm.allNetworks) {
            val caps = cm.getNetworkCapabilities(network) ?: continue
            if (caps.hasTransport(android.net.NetworkCapabilities.TRANSPORT_VPN)) continue
            val lp = cm.getLinkProperties(network) ?: continue
            for (a in lp.dnsServers) if (a is Inet4Address && !a.isLoopbackAddress) servers.add(a)
        }
        return servers.distinct()
    }

    private fun startForegroundCompat() {
        val nm = getSystemService(NotificationManager::class.java)
        nm?.createNotificationChannel(
            NotificationChannel(
                CHANNEL,
                getString(R.string.notification_channel_content_filter),
                NotificationManager.IMPORTANCE_MIN,
            ).apply { setShowBadge(false) },
        )
        val n: Notification = Notification.Builder(this, CHANNEL)
            .setSmallIcon(R.drawable.ic_stat_osra)
            .setContentTitle(getString(R.string.app_name))
            .setContentText(getString(R.string.notification_content_filter_active))
            .setOngoing(true)
            .build()
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
            startForeground(NOTIFICATION_ID, n, ServiceInfo.FOREGROUND_SERVICE_TYPE_SPECIAL_USE)
        } else {
            startForeground(NOTIFICATION_ID, n)
        }
    }

    private fun handleTerminalResetLossOnMain(
        expectedInstanceId: Long,
        authorityEpoch: Long,
        terminalOutcome: WebFilterConnectionReset.TransitionOutcome,
    ) {
        if (serviceStopping ||
            (terminalOutcome != WebFilterConnectionReset.TransitionOutcome.FAILED_ENTRY_CLOSED &&
                terminalOutcome != WebFilterConnectionReset.TransitionOutcome.RESTORE_FAILED_CLOSED) ||
            expectedInstanceId <= 0L ||
            expectedInstanceId != instanceId ||
            currentInstanceId != instanceId ||
            activeInstance !== this ||
            tunnelMode != null
        ) {
            return
        }
        if (VpnState.recordFilterLoss(this, settings, consent, hadEstablishedTunnel.getAndSet(false))) {
            TamperAlertWorker.enqueueAndPostImmediately(this, TamperAlertWorker.TYPE_VPN_REVOKED, eventAtMs = System.currentTimeMillis())
        }
        val restartInstanceId = instanceId
        lifecycleHandler.post {
            if (!serviceStopping &&
                currentInstanceId == restartInstanceId &&
                activeInstance === this &&
                tunnelMode == null &&
                VpnState.isEnabled(this) &&
                !consent.isPaused() &&
                isPrepared(this)
            ) {
                transientResetController.executeScheduledRestartOnServiceThread(
                    expectedInstanceId = restartInstanceId,
                    expectedAuthorityEpoch = authorityEpoch,
                )
            }
        }
    }

    companion object {
        /** #830: one `web_threat` per host per ten minutes; a page load issues many DNS queries. */
        private const val SITE_ALERT_QUIET_MS = 10 * 60 * 1000L
        /** #830: a new visit counts only after five quiet minutes for that host (UI/UX's example). */
        private const val SITE_VISIT_QUIET_MS = 5 * 60 * 1000L
        /**
         * #830 B2: visits leave the phone in batches, not one request per name. A page load resolves a
         * dozen names; [SITE_VISIT_FLUSH_MS] bounds how long a name waits, and [SITE_VISIT_BATCH_MAX] is
         * the cap the server also enforces.
         */
        private const val SITE_VISIT_FLUSH_MS = 15_000L
        private const val SITE_VISIT_BATCH_MAX = 20
        /**
         * The mode of the tunnel that is **actually established**, or null when there is none.
         *
         * Issue #234 review: [isRunning] means "the service object exists" — it is set in `onCreate`,
         * before `establish()` runs, and stays true when `establish()` returns null and the service
         * lives on with no fd. So it answers the wrong question: a phone told "internet paused" still
         * passing every packet. This field is written only after `establish()` returned a descriptor
         * and is cleared by [stopTunnel], which every re-mode calls first.
         */
        @Volatile var tunnelMode: String? = null
            private set

        private const val TAG = "FilterVpn"
        const val MODE_DNS = "dns"
        const val MODE_SINKHOLE_ALL = "sinkhole_all"
        const val ACTION_STOP = "com.familyshield.agent.vpn.STOP"
        const val ACTION_RELOAD = "com.familyshield.agent.vpn.RELOAD"
        const val ACTION_FLUSH_VISITS = "com.familyshield.agent.vpn.FLUSH_VISITS"
        const val ACTION_FLUSH_DNS_CACHE = "com.familyshield.agent.vpn.FLUSH_DNS_CACHE"
        const val ACTION_RESET_CONNECTIONS = "com.familyshield.agent.vpn.RESET_CONNECTIONS"
        private const val EXTRA_RESET_REQUEST_ID = "reset_request_id"
        private const val EXTRA_TARGET_INSTANCE_ID = "target_instance_id"
        private val instanceSeq = java.util.concurrent.atomic.AtomicLong(0L)
        @Volatile var currentInstanceId: Long = 0L
            private set
        @Volatile private var activeInstance: FilterVpnService? = null
        private val mainLooperHandler = android.os.Handler(android.os.Looper.getMainLooper())
        private val resetRequestSeq = java.util.concurrent.atomic.AtomicLong(0L)
        private val pendingResetRequests =
            java.util.concurrent.ConcurrentHashMap<String, kotlinx.coroutines.CompletableDeferred<WebFilterConnectionReset.TransitionOutcome>>()

        private fun completeAllPendingResets(outcome: WebFilterConnectionReset.TransitionOutcome) {
            for (k in pendingResetRequests.keys.toList()) {
                pendingResetRequests.remove(k)?.complete(outcome)
            }
        }

        fun onConsentChanged(pausedNow: Boolean) {
            val svc = activeInstance ?: return
            if (android.os.Looper.myLooper() == android.os.Looper.getMainLooper()) {
                svc.onConsentChangedMain(pausedNow)
            } else {
                mainLooperHandler.post { activeInstance?.onConsentChangedMain(pausedNow) }
            }
        }
        const val EXTRA_MODE = "mode"
        private const val TUN_ADDR = "10.111.222.1"
        private const val TUN_ADDR6 = "fd00:6f73:7261::1"
        private const val TUN_DNS = "10.111.222.2"
        private const val MTU = 1500
        private const val UPSTREAM_TIMEOUT_MS = 2500
        private const val CHANNEL = "osra_filter"
        private const val NOTIFICATION_ID = 7104
        private val FALLBACK_DNS: List<InetAddress> = listOf("1.1.1.1", "8.8.8.8").map { InetAddress.getByName(it) }

        @Volatile var isRunning: Boolean = false
            private set

        /** True once the parent accepted the OS VPN consent dialog (then `prepare()` returns null). */
        fun isPrepared(context: Context): Boolean = prepare(context) == null

        /** Starts (or re-modes) the tunnel; a no-op until the consent dialog has been accepted. */
        fun start(context: Context, mode: String = VpnState.mode(context)) {
            if (!isPrepared(context)) return
            val i = Intent(context, FilterVpnService::class.java).putExtra(EXTRA_MODE, mode)
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) context.startForegroundService(i) else context.startService(i)
        }

        /** Flushes any queued site visits when the screen turns off (#830 row 5); no-op when stopped. */
        fun flushIfRunning(context: Context) {
            if (!isRunning) return
            runCatching { context.startService(Intent(context, FilterVpnService::class.java).setAction(ACTION_FLUSH_VISITS)) }
        }

        /**
         * #1439: re-establishes an already-running `MODE_DNS` tunnel (never starting a stopped service,
         * #848) so Android's netd/browser resolvers drop cached `0.0.0.0` sinkhole answers immediately
         * when an app or site is unblocked. Bound to [currentInstanceId] so a racing `stop()` never
         * revives or re-opens a tunnel on a new service instance (Codex 7362373793).
         */
        fun flushDnsCache(context: Context) {
            val targetInstance = currentInstanceId
            if (!isRunning || targetInstance <= 0L || tunnelMode != MODE_DNS || !VpnState.isEnabled(context) || !isPrepared(context)) return
            runCatching {
                context.startService(
                    Intent(context, FilterVpnService::class.java)
                        .setAction(ACTION_FLUSH_DNS_CACHE)
                        .putExtra(EXTRA_TARGET_INSTANCE_ID, targetInstance),
                )
            }
        }

        /**
         * Re-applies the cached rules to the running filter. [startIfStopped] is false where the caller
         * may not adopt "a rule change revives the VPN" as a policy: the `rules_updated` command path
         * passes false (Kimi, #848), because starting the service from a rule edit would also undo a
         * paused or not-yet-consented state. `RulesSyncWorker` keeps the default, which is the behaviour
         * it already had.
         */
        fun reload(context: Context, startIfStopped: Boolean = true) {
            if (!isRunning) { if (startIfStopped) start(context); return }
            context.startService(Intent(context, FilterVpnService::class.java).setAction(ACTION_RELOAD))
        }

        @Volatile private var stopRequestedFromCaller: Boolean = false

        fun stop(context: Context) {
            stopRequestedFromCaller = true
            VpnState.clearFilterLoss(context)
            if (!isRunning) return
            context.startService(Intent(context, FilterVpnService::class.java).setAction(ACTION_STOP))
        }

        /**
         * #1224: dispatches a service-owned transient connection reset to an already-running `MODE_DNS`
         * tunnel (#848: never starts a stopped service) and awaits the actual completed [WebFilterConnectionReset.TransitionOutcome].
         */
        suspend fun awaitConnectionReset(
            context: Context,
            timeoutMs: Long = 15_000L,
        ): WebFilterConnectionReset.TransitionOutcome {
            val targetInstance = currentInstanceId
            if (!isRunning || targetInstance <= 0L || tunnelMode != MODE_DNS || !VpnState.isEnabled(context) || !isPrepared(context)) {
                return WebFilterConnectionReset.TransitionOutcome.SKIPPED
            }
            val reqId = "reset-${resetRequestSeq.incrementAndGet()}"
            val deferred = kotlinx.coroutines.CompletableDeferred<WebFilterConnectionReset.TransitionOutcome>()
            pendingResetRequests[reqId] = deferred
            try {
                val started = runCatching {
                    context.startService(
                        Intent(context, FilterVpnService::class.java)
                            .setAction(ACTION_RESET_CONNECTIONS)
                            .putExtra(EXTRA_RESET_REQUEST_ID, reqId)
                            .putExtra(EXTRA_TARGET_INSTANCE_ID, targetInstance),
                    )
                }.getOrNull()
                if (started == null) return WebFilterConnectionReset.TransitionOutcome.SKIPPED
                return kotlinx.coroutines.withTimeoutOrNull(timeoutMs) { deferred.await() }
                    ?: WebFilterConnectionReset.TransitionOutcome.SKIPPED
            } finally {
                pendingResetRequests.remove(reqId)
            }
        }
    }
}
