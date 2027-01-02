package com.familyshield.agent.data

import com.familyshield.agent.BuildConfig
import com.familyshield.agent.comms.CallTextListPolicy
import com.familyshield.agent.data.db.UsageEventDao
import com.familyshield.agent.enforcement.EssentialPackages
import com.familyshield.agent.enforcement.PackageFacts
import com.familyshield.agent.network.ApiService
import com.familyshield.agent.network.dto.RuleSetDto
import com.familyshield.agent.social.SwitchOffMarks
import com.squareup.moshi.Moshi
import com.squareup.moshi.Types
import com.google.firebase.messaging.FirebaseMessaging
import java.time.LocalDate
import java.time.ZoneId
import java.time.ZonedDateTime
import javax.inject.Inject
import javax.inject.Singleton
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock

/**
 * Holds the latest [RuleSetDto], persists it as JSON in DataStore, refreshes it from the backend,
 * subscribes to the FCM topic `child:<childId>:rules` and answers [evaluate] calls from the
 * accessibility service. Thread-safe: refreshes are serialized with a [Mutex], daily counters live
 * in the pure [UsageCounters] helper. Counters are rebuilt and persisted across reboots (AND-02) and reset at
 * local midnight — the midnight WorkManager worker calls [resetIfNewDay] and evaluation self-heals
 * on date change. Also holds the pause-internet flag (Feature #11) and today's bonus minutes
 * (Feature #10), both consulted by [evaluate].
 */
@Singleton
class RuleRepository @Inject constructor(
    private val api: ApiService,
    private val settings: AgentSettings,
    private val moshi: Moshi,
    private val blocklist: BlocklistStore,
    private val usageDao: UsageEventDao? = null,
    private val consent: ConsentState,
    /** The OS view of a package (issue #165): the essential gate consults the HOME role, not just names. */
    private val packageFacts: PackageFacts,
    private val switchOffMarks: SwitchOffMarks? = null,
) {
    /** Outcome of evaluating a package against the active rule set. */
    enum class Decision { ALLOW, BLOCK, TIME_LIMIT_REACHED }

    private val engine = RuleEngine()
    private val appScope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private val refreshMutex = Mutex()
    private val counters = UsageCounters()

    /**
     * Completed once [rebuildCounters] has decided what today's counters are (#286). Every persist waits
     * on it, because an accessibility event arriving during startup would otherwise write the fresh,
     * nearly empty counters over a good snapshot — the same bypass as the restart, one event earlier.
     */
    private val startupDone = CompletableDeferred<Unit>()

    private val diskLoadLock = Any()
    @Volatile private var cached: RuleSetDto? = null
    @Volatile private var diskLoadAttempted: Boolean = false

    /** True when the disk was read and held no rules at all. Rules that are there but can't be read are not that. */
    @Volatile private var nothingStored: Boolean = false

    private val rulesAppliedListeners = java.util.concurrent.CopyOnWriteArrayList<() -> Unit>()

    fun addRulesAppliedListener(listener: () -> Unit) {
        rulesAppliedListeners += listener
    }

    fun removeRulesAppliedListener(listener: () -> Unit) {
        rulesAppliedListeners -= listener
    }

    /** Issue #444 C4: told after each successful rule sync, so a newly blocked app that is playing is paused. */
    private val rulesChangedListeners = java.util.concurrent.CopyOnWriteArrayList<() -> Unit>()

    fun addRulesChangedListener(listener: () -> Unit) {
        rulesChangedListeners += listener
    }

    fun removeRulesChangedListener(listener: () -> Unit) {
        rulesChangedListeners -= listener
    }

    // Pause-the-internet state (Feature #11): set by CommandDispatcher on pause_internet /
    // resume_internet; consulted by [evaluate] so every non-always-allowed app is blocked.
    @Volatile private var pausedInternet = false

    // Bonus screen time granted today (Feature #10), in-memory only and reset at local midnight.
    // NOTE: persistence lives server-side (RuleSet.bonusMinutesToday, reset daily); a reboot
    // loses the local copy, which self-heals on the next rules refresh.
    private val bonusLock = Any()
    private var bonusMinutesToday = 0
    private var bonusDay: LocalDate? = null

    init {
        appScope.launch {
            // A DataStore read error must not kill this coroutine before the counters are rebuilt (#287
            // review R1): the persist gate would stay shut for the life of the process, nothing would be
            // saved, and the next restart would lose the day — the bypass this file now closes.
            ensureDiskLoadedSync()
            rebuildCounters()
            refresh()
        }
    }

    /**
     * Synchronously loads the persisted rule set from DataStore once per process before the first
     * verdict. Prevents a cold-start race where an accessibility event arrives before [init]'s IO
     * coroutine finishes reading disk and mistakenly hits the paired-empty fail-closed path for an
     * allowed app.
     *
     * Invariants preserved:
     * - A paired device that genuinely has no rules on disk (`loadFromDisk()` succeeds and returns
     *   `null`) still fails closed (`Decision.BLOCK`, AND-03), and records [diskLoadAttempted] so
     *   the hot path does not re-read DataStore on every event.
     * - A transient DataStore IO exception leaves [cached] null (fail-closed) and leaves
     *   [diskLoadAttempted] false so a later call can self-heal.
     * - Once [refresh] has persisted and cached a fresh rule set, a slower disk read cannot clobber it.
     */
    private fun ensureDiskLoadedSync(): RuleSetDto? {
        cached?.let { return it }
        if (diskLoadAttempted) return cached
        synchronized(diskLoadLock) {
            cached?.let { return it }
            if (!diskLoadAttempted) {
                val read = runCatching { runBlocking { loadFromDisk() } }
                if (read.isSuccess) {
                    if (cached == null) {
                        // Before anybody can use these rules, and before newer ones can replace them.
                        read.getOrNull()?.switchOffMarks?.let { kept -> switchOffMarks?.takeBack(kept) }
                        cached = read.getOrNull()
                    }
                    diskLoadAttempted = true
                }
            }
            return cached
        }
    }

    /**
     * Issue #473: the decision **and** the window that produced it, from one call (#496 review).
     *
     * Two calls were the bug: the reason was asked for separately, so a pause or a blocklisted app —
     * which block before any window is consulted — came back naming a window the decision never reached,
     * and a rules sync in between could name a different one.
     */
    fun verdict(packageId: String): Verdict {
        val ruleSet = ensureDiskLoadedSync()
        val paired = settings.isManagedWhenAlreadyActiveSync()
        return decideWithReason(
            packageId = packageId,
            ruleSet = ruleSet,
            paired = paired,
            consentPaused = consent.isPaused(),
            essential = { EssentialPackages.isEssential(it, packageFacts) },
        ) { rules ->
            val nowMs = System.currentTimeMillis()
            engine.evaluateWithReason(
                rules,
                packageId,
                ZonedDateTime.now(),
                counters.snapshot(nowMs),
                blocklist.apps(),
                pausedInternet = pausedInternet,
                bonusMinutes = bonusMinutes(),
                declaresVpnService = { paired && packageFacts.declaresVpnService(packageId) },
                totalMinutesUsedToday = counters.totalMinutes(nowMs),
            )
        }
    }

    /** Returns the decision for [packageId]; [verdict] is the same walk with the reason attached. */
    fun evaluate(packageId: String): Decision = verdict(packageId).decision

    /** Enables or clears network-only pause-the-internet (Feature #11, #1183); VPN sinkhole blocks traffic while offline apps stay open. */
    fun setPausedInternet(paused: Boolean) {
        pausedInternet = paused
    }

    /** Returns true while the internet is paused by the parent (Feature #11). */
    fun isInternetPaused(): Boolean = pausedInternet

    /** Feature #2: true unless the cached rule set explicitly disables social monitoring for [appKey] (absent key = enabled).
     *  Issue #1036: legacy parent builds wrote `"x"` instead of `"twitter"`; honour `"x"` when `"twitter"` is absent. */
    fun socialMonitoringEnabled(appKey: String): Boolean =
        socialMonitoringEnabled(cached?.socialMonitoring, appKey)

    /** #830 gating: true only after the server flag went on and the phone synced that rule set. */
    fun siteNamesEnabled(): Boolean = cached?.siteNames == true

    fun suggestiveSiteAlertsEnabled(): Boolean =
        cached?.let { it.siteNames && it.suggestiveSiteAlerts } == true

    /** Feature #27: the parent-curated contact allowlist; empty means unknown-contact alerting is disabled. */
    fun contactAllowlist(): List<String> = cached?.contactAllowlist ?: emptyList()

    /** Adds [minutes] of bonus screen time for today only (Feature #10); non-positive values are ignored. */
    fun addBonusMinutes(minutes: Int) {
        if (minutes <= 0) return
        synchronized(bonusLock) {
            resetBonusIfNewDayLocked(LocalDate.now())
            bonusMinutesToday += minutes
        }
        // #1295: wake live observers (C-02 BlockActivity / C-03 AskParentActivity) immediately so a
        // +15/+30 min grant clears "Waiting for a reply" and lifts an active daily-limit block live.
        notifyRulesChanged()
    }

    /** Returns the bonus minutes granted today (0 after local midnight). */
    private fun bonusMinutes(): Int = synchronized(bonusLock) {
        resetBonusIfNewDayLocked(LocalDate.now())
        bonusMinutesToday
    }

    /** Public read-only snapshot of today's bonus minutes for UI surfaces (C-01 / C-02). */
    fun bonusMinutesTodaySnapshot(): Int = bonusMinutes()

    /** Public read-only snapshot of the merged category blocklist for C-02 block explanation. */
    fun blocklistSnapshot(): Map<String, String> = blocklist.apps()

    /** Public read-only VPN-app classification matching [verdict] for C-02 block explanation. */
    fun declaresVpnServiceSnapshot(packageId: String): Boolean =
        settings.isManagedWhenAlreadyActiveSync() && packageFacts.declaresVpnService(packageId)

    private fun resetBonusIfNewDayLocked(today: LocalDate) {
        if (bonusDay != today) {
            bonusMinutesToday = 0
            bonusDay = today
        }
    }

    /** Updates the daily usage counters from a foreground-app event (called by UsageReporter). */
    fun onForegroundEvent(packageId: String, timestampMs: Long) {
        counters.onForegroundEvent(packageId, timestampMs)
        appScope.launch { persistCounters() }
    }

    /**
     * Ends the open usage interval because a window the accessibility stream does not record — our own
     * block screen — is now in front (#284). Persisted like any other transition: the app behind the
     * overlay must not be charged the stay, including after a restart.
     */
    fun onForegroundEnded(timestampMs: Long) {
        counters.onForegroundEnded(timestampMs)
        appScope.launch { persistCounters() }
    }

    /** Clears the daily counters when the local date has changed (no-op otherwise). */
    suspend fun resetIfNewDay() {
        counters.resetIfNewDay()
        persistCounters(LocalDate.now())
    }

    /**
     * Decides what today's counters are at process start, then unblocks persists (#286).
     *
     * The snapshot is the day; Room's events are the fallback for when there is no snapshot. Running both
     * in sequence — restore, then rebuild from the events left in Room — replaced the day with the last
     * upload window and unlocked used-up limits on every restart.
     */
    private suspend fun rebuildCounters(today: LocalDate = LocalDate.now()) {
        // Private on purpose (#287 review R2): `restore` merges, so a second call would add the snapshot
        // on top of counters that already hold it, doubling the day and firing limits at half time.
        if (startupDone.isCompleted) return
        try {
            val savedDate = settings.todayUsageDate()
            val savedMs = savedUsageMs(today)
            val startOfDayMs = today.atStartOfDay(ZoneId.systemDefault()).toInstant().toEpochMilli()
            val events = usageDao?.let { dao -> runCatching { dao.since(startOfDayMs) }.getOrDefault(emptyList()) }
                ?: emptyList()
            when (planUsageStartup(savedMs, savedDate, today, events.size).source) {
                UsageStartupSource.SNAPSHOT -> counters.restore(savedMs ?: emptyMap(), today)
                UsageStartupSource.ROOM_EVENTS ->
                    counters.rebuildFromEvents(
                        events.map { it.packageId to it.timestamp },
                        today,
                        ownPackage = EssentialPackages.OWN_PACKAGE,
                    )
                UsageStartupSource.EMPTY -> counters.resetIfNewDay(today)
            }
        } finally {
            startupDone.complete(Unit)
        }
        persistCounters(today)
    }

    /** Today's saved counters in ms, or null when there is no snapshot for [today] (#286). */
    private suspend fun savedUsageMs(today: LocalDate): Map<String, Long>? {
        if (settings.todayUsageDate() != today.toString()) return null
        val json = settings.todayUsageJson() ?: return null
        if (json.isBlank()) return null
        val map = runCatching { moshi.adapter<Map<String, Long>>(LONG_MAP).fromJson(json) }.getOrNull() ?: return null
        return persistedUsageMs(map, settings.todayUsageUnit())
    }

    /** Persists today's counters snapshot (milliseconds) to AgentSettings (AND-02, #276). */
    suspend fun persistCounters(today: LocalDate = LocalDate.now()) {
        startupDone.await()
        val snapshot = counters.snapshotMs(System.currentTimeMillis(), today)
        val json = moshi.adapter<Map<String, Long>>(LONG_MAP).toJson(snapshot)
        runCatching { settings.saveTodayUsage(today.toString(), json) }
    }

    /** Feature #29: today's per-app minute counters for the live-activity feed. */
    fun minutesSnapshot(): Map<String, Int> = counters.snapshot(System.currentTimeMillis())

    /** #1442 (Codex #1467): combined whole screen-on minutes across all countable packages today. */
    fun totalMinutesUsedToday(nowMs: Long = System.currentTimeMillis()): Int = counters.totalMinutes(nowMs)

    /**
     * Fetches the latest rule set from GET /v1/rules/<childId>, caches it, persists it as JSON in
     * DataStore and (re)subscribes to the FCM rules topic. Returns the cached set on failure.
     */
    suspend fun refresh(): RuleSetDto? {
        val pairing = settings.rulesPairing()
        val childId = settings.childId() ?: return cached
        return refreshMutex.withLock {
            val fetched = try {
                OptionalWebCategories.forBuild(api.getRules(childId), fullBuild = BuildConfig.CAPTURE_CALL_SMS)
            } catch (e: CancellationException) {
                throw e // NOTE: never swallow coroutine cancellation
            } catch (e: Exception) {
                // ADR-0008 §3: a 428 here means consent was withdrawn — pause, keep the cached rules dormant.
                val refused = e as? retrofit2.HttpException
                if (refused != null) {
                    consent.onReadRefused(refused.code(), runCatching { refused.response()?.errorBody()?.string() }.getOrNull())
                }
                return@withLock cached
            }
            // Before collection starts again, so nothing new is marked with the period before.
            // An answer for an earlier pairing says nothing about this one, also when the child is the same.
            if (settings.childId() == childId) {
                fetched.consentPeriod?.let { period -> runCatching { settings.saveConsentPeriod(period, pairing) } }
                runCatching { settings.hearPlan(fetched.service, fetched.serviceVersion, pairing) }
            }
            consent.onRulesRead()
            // ADR-0094 §5: before anything uses or stores these rules, so a switch that goes off and on again still counts.
            if (!consent.isPaused()) runCatching { switchOffMarks?.rulesArrived(fetched.socialMonitoring) }
            // Rules that can't be read may carry a mark. They are not replaced before that is known, as with a failed write below.
            if (storedRulesUnreadable()) return@withLock cached
            val marks = switchOffMarks?.allToDelete()?.ifEmpty { null }
            val updated = if (fetched.switchOffMarks == marks) fetched else fetched.copy(switchOffMarks = marks)
            // Issue #475 & #1151 review: persist before advancing the in-memory cache or applied version.
            // An unpersisted fetch is not a successful refresh and must not replace the last durable cache;
            // the paired-empty case returns null so RulesSyncWorker retries.
            val persisted = runCatching {
                settings.saveRulesJson(moshi.adapter(RuleSetDto::class.java).toJson(updated))
            }.isSuccess
            if (!persisted) return@withLock cached
            cached = updated
            synchronized(diskLoadLock) {
                cached = updated
                diskLoadAttempted = true
            }
            // #1486 review (Ahmed): never copy ruleSet.bonusMinutesToday into today's local bonus. The server
            // field is cumulative and never resets, so earlier days' grants would be re-applied every day.
            // Today's bonus arrives only through bonus_time commands (addBonusMinutes).
            rulesAppliedListeners.forEach { runCatching { it() } }
            // #864/#922 (Antigravity's review): the category pack is a store of its own, and it feeds BOTH
            // `blocklist.domains()` (the DNS sinkhole) and `blocklist.apps()` (`verdict`, RuleRepository.kt:116).
            // Refreshing it here — under `refreshMutex`, after caching `updated`, before the #444 C4 listeners
            // run — makes a category change live on every path (command, worker, consent re-grant) whether or
            // not the VPN tunnel is up, serializes the fetch instead of duplicating it, and keeps the listeners
            // from observing a stale pack. `BlocklistStore.refresh` already rethrows CancellationException and
            // swallows ordinary failures itself, so it is called directly rather than inside `runCatching`.
            blocklist.refresh(updated.webFilter.blockedCategories)
            runCatching { settings.saveAppliedRulesVersion(updated.rulesVersion) }
            runCatching { FirebaseMessaging.getInstance().subscribeToTopic("child:$childId:rules") }
            rulesChangedListeners.forEach { runCatching { it() } }
            updated
        }
    }

    /** Fire-and-forget refresh (used after consent is re-granted). */
    fun refreshAsync() {
        appScope.launch { refresh() }
    }

    /** Open block, limit and bedtime screens check themselves again: the rules stayed, but whether they apply changed. */
    fun recheckOpenScreens() = notifyRulesChanged()

    private fun notifyRulesChanged() {
        for (listener in rulesChangedListeners) {
            runCatching { listener() }
        }
    }

    /** The cached rule set without touching disk (null before the first load); for services on the hot path. */
    fun cachedRules(): RuleSetDto? = cached

    /**
     * Issue #465: forget every rule, in memory and on disk, because this phone is no longer linked to a
     * family. After this every decision answers fail-closed with the essential list only, which is what
     * an unlinked phone should do: nothing to enforce, nothing to block.
     */
    suspend fun forgetRules() {
        settings.forgetRules()
        synchronized(diskLoadLock) {
            cached = null
            nothingStored = true
            diskLoadAttempted = true
        }
    }

    /** Returns the most recently known rule set, loading it from disk if necessary. */
    suspend fun currentRules(): RuleSetDto? = ensureDiskLoadedSync()

    /** True while reading the stored rules fails. Having none is not that. Each call tries again. */
    fun storedRulesUnreadable(): Boolean {
        ensureDiskLoadedSync()
        return !diskLoadAttempted
    }

    /** #2133: this pairing has never had rules, so a block has no parent's choice behind it. */
    fun noRulesYet(): Boolean = ensureDiskLoadedSync() == null && nothingStored

    private suspend fun loadFromDisk(): RuleSetDto? {
        val json = settings.rulesJson()
        nothingStored = json == null
        if (json == null) return null
        return runCatching { moshi.adapter(RuleSetDto::class.java).fromJson(json) }.getOrNull()
    }

    companion object {
        private val LONG_MAP: java.lang.reflect.Type =
            Types.newParameterizedType(Map::class.java, String::class.java, Long::class.javaObjectType)

        /**
         * The launcher, the system UI and the call surfaces are exempt from every block rule, not only
         * from fail-closed (issue #165). The list lives in [EssentialPackages] so the lock, the
         * decision path and the overlay guard cannot drift apart.
         */
        fun isEssentialApp(packageId: String): Boolean = EssentialPackages.isEssential(packageId)

        /**
         * #1856: Dedicated switch for generic in-app search capture (`Target.GenericInApp` -> `in_app`).
         * Single constant so flipping the default for existing/new families is one line across the agent.
         */
        const val IN_APP_SEARCH_KEY: String = "in_app_search"
        const val DEFAULT_IN_APP_SEARCH_ENABLED: Boolean = false

        /**
         * Issue #1035: for existing social apps, a missing `socialMonitoring` key means the parent never
         * turned that app off (default ON, only an explicit `false` disables it; canonical `twitter` wins
         * over legacy `x`).
         *
         * osra-security#113 (#1435): `sms` fails CLOSED on the child to match the server scan boundary —
         * SMS scan capture is active ONLY when synced rules explicitly contain `"sms": true`. Missing key
         * or unsynced rules (`flags == null`) returns `false`. The same for the list of calls and texts (#1372).
         *
         * #1856: `in_app_search` uses [DEFAULT_IN_APP_SEARCH_ENABLED] when absent or unsynced so legacy
         * profiles with only `web_search` never opt in silently.
         */
        fun socialMonitoringEnabled(flags: Map<String, Boolean>?, appKey: String): Boolean {
            if (appKey == "sms" || appKey == CallTextListPolicy.KEY) return flags?.get(appKey) == true
            if (appKey == IN_APP_SEARCH_KEY) {
                flags ?: return DEFAULT_IN_APP_SEARCH_ENABLED
                return flags[IN_APP_SEARCH_KEY] ?: DEFAULT_IN_APP_SEARCH_ENABLED
            }
            flags ?: return true
            flags[appKey]?.let { return it }
            if (appKey == "twitter") flags["x"]?.let { return it }
            return true
        }

        /**
         * #276: the persisted snapshot is milliseconds now, but a build before it wrote whole
         * minutes and no unit. Read those as minutes × 60_000 — reading them as ms instead would
         * leave a phone that updates mid-day with 1/60 of the count it had.
         */
        internal fun persistedUsageMs(values: Map<String, Long>, unit: String?): Map<String, Long> =
            if (unit == AgentSettings.USAGE_UNIT_MS) values else values.mapValues { it.value * 60_000L }

        /**
         * Pure core of [evaluate] (JVM-tested, issue #165), in order: consent, then the essential
         * screens, then fail-closed for an empty cache, then [rulesDecision] for the real rules.
         *
         * The order is the fix. Before it, an empty cache failed closed with the essential list and
         * the rules path never asked it, so a bedtime rule answered BLOCK for the home screen — the
         * overlay covered the launcher and the child could not press Home, reach the dialer, or see
         * what would still work. An essential screen is now ALLOW before any rule is consulted.
         *
         * [essential] is the OS-aware form on the real device ([EssentialPackages.isEssential] with
         * [PackageFacts]), so a launcher the name table does not know is still exempt when the OS says
         * it holds HOME. It stays a predicate so this core has no Android dependency.
         */
        internal fun decide(
            packageId: String,
            ruleSet: RuleSetDto?,
            paired: Boolean,
            consentPaused: Boolean,
            essential: (String) -> Boolean = { EssentialPackages.isEssential(it) },
            rulesDecision: (RuleSetDto) -> Decision,
        ): Decision =
            // Issue #473: one implementation, two views. This overload projects the reason away so the
            // rows that only ask "which decision" keep their shape; it is not a second walk.
            decideWithReason(packageId, ruleSet, paired, consentPaused, essential) { rules ->
                Verdict(rulesDecision(rules))
            }.decision

        /** Issue #473: the same gate, returning the decision **and** the window that produced it. */
        internal fun decideWithReason(
            packageId: String,
            ruleSet: RuleSetDto?,
            paired: Boolean,
            consentPaused: Boolean,
            essential: (String) -> Boolean = { EssentialPackages.isEssential(it) },
            rulesDecision: (RuleSetDto) -> Verdict,
        ): Verdict {
            // ADR-0008 §3: no enforcement while the parent has withdrawn consent.
            if (consentPaused) return Verdict(Decision.ALLOW)
            if (essential(packageId)) return Verdict(Decision.ALLOW)
            if (ruleSet == null) {
                // AND-03: Fail-closed when paired but no rules are cached yet — for apps only. No window:
                // there were no rules to consult, so naming one would be a guess.
                return Verdict(if (paired) Decision.BLOCK else Decision.ALLOW)
            }
            return rulesDecision(ruleSet)
        }
    }
}
