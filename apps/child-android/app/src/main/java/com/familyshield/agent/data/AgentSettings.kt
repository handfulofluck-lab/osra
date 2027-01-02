package com.familyshield.agent.data

import android.content.Context
import androidx.datastore.core.DataStore
import androidx.datastore.preferences.core.Preferences
import androidx.datastore.preferences.core.booleanPreferencesKey
import androidx.datastore.preferences.core.longPreferencesKey
import androidx.datastore.preferences.core.edit
import androidx.datastore.preferences.core.stringPreferencesKey
import androidx.datastore.preferences.preferencesDataStore
import com.familyshield.agent.receivers.AlertThrottlePolicy
import com.familyshield.agent.receivers.InstallAlertPolicy
import com.familyshield.agent.security.SecureStore
import com.familyshield.agent.security.TamperState
import com.familyshield.agent.security.SecureStore.Companion.KEY_UPDATE_TEST_DEVICE
import com.familyshield.agent.telemetry.AppliedRulesReportPolicy
import com.familyshield.agent.setup.ManagedDecision
import com.familyshield.agent.setup.PairingClassifier
import com.familyshield.agent.setup.PairingDecision
import com.familyshield.agent.setup.PairingLifecycleState
import com.familyshield.agent.setup.PairingSeal
import com.familyshield.agent.setup.PairingSnapshot
import com.familyshield.agent.setup.ScanScopeDecision
import com.familyshield.agent.setup.SettlementAction
import dagger.hilt.android.qualifiers.ApplicationContext
import javax.inject.Inject
import javax.inject.Singleton
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext

private val Context.familyShieldDataStore: DataStore<Preferences> by preferencesDataStore(
    name = "familyshield_settings",
)

/**
 * Typed access to the agent's DataStore-backed identity/settings. OkHttp interceptors read the
 * synchronous cached snapshots ([deviceTokenSync], [hmacSecretSync]) because they cannot suspend.
 */
@Singleton
class AgentSettings internal constructor(
    private val context: Context,
    private val secure: com.familyshield.agent.security.SecureStore,
    /** osra-security#24: the wrong-PIN count, cleared with the pairing that owned it (#792, Antigravity B2). */
    private val pinAttempts: com.familyshield.agent.security.PinAttemptStore,
    private val store: DataStore<Preferences>,
    private val markUpgradeMigrated: () -> Unit = { com.familyshield.agent.setup.SetupCompletionStore.markUpgradeMigrated(context) },
    private val testAfterClearHook: (() -> Unit)? = null,
    private val testAfterSaveHook: (() -> Unit)? = null,
    private val uuidGenerator: () -> String = { java.util.UUID.randomUUID().toString() },
) : com.familyshield.agent.data.InstallAlertState {

    @Inject
    constructor(
        @ApplicationContext context: Context,
        secure: com.familyshield.agent.security.SecureStore,
        pinAttempts: com.familyshield.agent.security.PinAttemptStore,
    ) : this(
        context = context,
        secure = secure,
        pinAttempts = pinAttempts,
        store = context.familyShieldDataStore,
    )

    /**
     * The secure pairing writes, with the store bound in. Every write is verified by reading it back before this
     * class touches plaintext DataStore or its in-memory caches (osra-security#8 F2 follow-up).
     */
    private val secureWriter = com.familyshield.agent.security.SecureStoreWriter(
        unreadable = { secure.unreadable },
        putString = { key, value -> secure.putString(key, value) },
        getString = { key -> secure.getString(key) },
        putPairingEntries = { values -> secure.putStringsCommitted(values + (SecureStore.KEY_TOKEN_MOVED_IN to null)) },
        putStringCommitted = { key, value -> secure.putStringCommitted(key, value) },
    )

    /** Single non-reentrant lock guarding savePairing, clearPairing, legacy adoption, and S4 settlement. */
    private val transitionMutex = Mutex()
    private val decisionLock = Any()

    /** Raised by every answer that saving or clearing a pairing publishes. */
    @Volatile private var pairingWrites = 0
    @Volatile private var cachedDecision: PairingDecision = PairingClassifier.classify(
        PairingSnapshot(initialized = false, settingsReadable = true, secureReadable = !secure.unreadable),
    )
    @Volatile private var inProcessVerifiedScope: String? = null
    @Volatile internal var onBeforeCredentialWriteForTesting: (suspend () -> Unit)? = null
    @Volatile internal var onBeforeFinalCommitForTesting: (suspend () -> Unit)? = null

    private val pairingGeneration = PairingGeneration()
    @Volatile private var deviceIdCache: String? = null
    @Volatile private var deviceIdLoaded: Boolean = false
    @Volatile private var childIdCache: String? = null
    @Volatile private var tokenCache: String? = null
    @Volatile private var tokenLoaded: Boolean = false
    @Volatile private var tokenUnreadableAttemptMs: Long = Long.MIN_VALUE
    // #1580: HMAC cache never permanently marks a null read as loaded.
    private val hmacCache = ColdStartSecretCache(retryNullOnlyWhenUnreadable = false)
    @Volatile private var baseUrlCache: String? = null
    @Volatile private var baseUrlLoaded: Boolean = false

    // Issue #1162: the first `device_revoked` answer, so a process death between the two answers does not
    // restart the confirmation clock. Same cold-start pattern as the token cache above.
    @Volatile private var firstRevokedCache: Long? = null
    @Volatile private var firstRevokedLoaded: Boolean = false
    @Volatile private var unlinkPendingCache: Boolean = false
    @Volatile private var unlinkPendingLoaded: Boolean = false

    /** Returns the enrolled device id, or null when not yet provisioned. */
    override suspend fun deviceId(): String? = read(KEY_DEVICE_ID).also {
        deviceIdCache = it
        deviceIdLoaded = true
    }

    /** Synchronous snapshot of the enrolled device id (loaded once per process, matching [baseUrlSync]). */
    fun deviceIdSync(): String? {
        if (!deviceIdLoaded) {
            synchronized(this) {
                if (!deviceIdLoaded) {
                    deviceIdCache = runBlocking { read(KEY_DEVICE_ID) }
                    deviceIdLoaded = true
                }
            }
        }
        return deviceIdCache
    }

    fun usesStagingTestUpdateChannel(): Boolean =
        deviceIdSync()?.let { it == secure.getString(KEY_UPDATE_TEST_DEVICE) } == true

    /** Apply the completed authenticated command poll to the pairing that made the request. */
    internal fun recordUpdateChannel(deviceId: String, useTest: Boolean): Boolean {
        if (deviceIdSync() != deviceId) return false
        val previous = secure.getString(KEY_UPDATE_TEST_DEVICE)
        val selected = if (useTest) deviceId else null
        if (previous == selected) return false
        secure.putString(KEY_UPDATE_TEST_DEVICE, selected)
        return secure.getString(KEY_UPDATE_TEST_DEVICE) == selected
    }

    /**
     * Durable per-enrolment key persisted in DataStore on every [savePairing] and removed on
     * [clearPairing]. Survives process death so queued offline work can verify it still belongs to
     * the same enrolment. Falls back to [deviceId] only for already-paired upgrades before legacy
     * adoption or their next [savePairing], and returns null when unpaired.
     *
     * Never cached: adoption writes the key while the process runs, so a cached
     * fallback, or a read that started before adoption, would outlive the key it stood in for. DataStore
     * already serves repeat reads from memory.
     */
    suspend fun enrollmentKey(): String? {
        if (!isManagedWhenAlreadyActive()) return null
        return durableEnrollmentKey() ?: deviceId()?.takeIf { it.isNotBlank() }
    }

    /** Synchronous [enrollmentKey] for broadcast receivers. */
    fun enrollmentKeySync(): String? {
        if (!isManagedWhenAlreadyActiveSync()) return null
        return durableEnrollmentKeySync() ?: deviceIdSync()?.takeIf { it.isNotBlank() }
    }

    /** The stored enrolment key only, never the device id: null means "same enrolment" cannot be proven. */
    suspend fun durableEnrollmentKey(): String? = read(KEY_ENROLLMENT_KEY)?.takeIf { it.isNotBlank() }

    /** Synchronous [durableEnrollmentKey] for broadcast receivers. */
    fun durableEnrollmentKeySync(): String? = runBlocking { durableEnrollmentKey() }

    /** Returns the enrolled child id, or null when not yet provisioned. */
    override suspend fun childId(): String? = read(KEY_CHILD_ID).also { childIdCache = it }

    /** Synchronous [childId] for the setup page. */
    fun childIdSync(): String? = runBlocking { childId() }

    /** Device id and child id for an SOS. If the settings cannot be read now, the ones this process read last. */
    suspend fun idsForSos(): Pair<String?, String?> = try {
        deviceId() to childId()
    } catch (err: kotlinx.coroutines.CancellationException) {
        throw err
    } catch (_: Exception) {
        deviceIdCache to childIdCache
    }

    override suspend fun appInfoShared(): Boolean = com.familyshield.agent.setup.AppInfoSharing.isShared(context)

    /** Returns the device JWT used for device-authenticated calls, or null. */
    suspend fun deviceToken(): String? = readSecret(KEY_DEVICE_TOKEN, SECURE_DEVICE_TOKEN).also {
        val clean = it?.takeIf { s -> s.isNotBlank() }
        tokenCache = clean
        tokenLoaded = ColdStartSecretCache.shouldMarkLoaded(
            value = clean,
            retryNullOnlyWhenUnreadable = true,
            isStoreUnreadable = secure.unreadable,
        )
        if (tokenLoaded) tokenUnreadableAttemptMs = Long.MIN_VALUE
    }

    /** Returns the HMAC secret for internal calls, or null when not provisioned (fail-closed). */
    suspend fun hmacSecret(): String? = readSecret(KEY_HMAC_SECRET, SECURE_HMAC_SECRET).also {
        hmacCache.setKnown(it, authoritativeNull = false)
    }

    /**
     * Plan 1.8: the device JWT and the per-device HMAC secret live in the keystore-backed
     * [com.familyshield.agent.security.SecureStore]. A value still in plaintext DataStore from an
     * older build is migrated on first read (copied into the encrypted store, then removed).
     *
     * Fail-closed (osra-security#8 F2 follow-up): a broken store reads back absent, so the migration is not recorded
     * and the plaintext copy is **kept** — deleting it would destroy the only credential the phone holds.
     */
    private suspend fun readSecret(plainKey: Preferences.Key<String>, secureKey: String): String? {
        if (secure.unreadable) secure.reopenIfUnreadable()
        secure.getString(secureKey)?.let { return it }
        val legacy = read(plainKey) ?: return null
        // First, so that an interrupted move can never leave the token without this note.
        if (secureKey == SECURE_DEVICE_TOKEN && !secure.putStringCommitted(SecureStore.KEY_TOKEN_MOVED_IN, "1")) return null
        val migrated = secureWriter.migrate(secureKey, legacy) ?: return null
        store.edit { it.remove(plainKey) }
        return migrated
    }

    /** Persists the latest rule set JSON. */
    suspend fun saveRulesJson(json: String) {
        store.edit { it[KEY_RULES_JSON] = json }
    }

    /**
     * Issue #475: the rules version the agent has **saved and applied**, not the one it fetched. Written by
     * [RuleRepository.refresh] after the rules are persisted, read by the telemetry upload.
     */
    suspend fun saveAppliedRulesVersion(version: Int) {
        store.edit { it[KEY_APPLIED_RULES_VERSION] = version.toString() }
    }

    /** The applied rules version, or null when this install has never applied one (never reported). */
    suspend fun appliedRulesVersion(): Int? = read(KEY_APPLIED_RULES_VERSION)?.toIntOrNull()

    /** Karim 23 Nov: the applied rules version the server last accepted, so a refresh reports a change once. */
    suspend fun reportedAppliedRulesVersion(): Int? = read(KEY_REPORTED_APPLIED_RULES_VERSION)?.toIntOrNull()

    /**
     * Records the applied version a successful upload covered. Codex #1002 review: the periodic upload and the
     * immediate report can finish out of order, so the marker only moves up, read and written in one edit.
     */
    suspend fun recordReportedAppliedRulesVersion(version: Int) {
        store.edit {
            val current = it[KEY_REPORTED_APPLIED_RULES_VERSION]?.toIntOrNull()
            it[KEY_REPORTED_APPLIED_RULES_VERSION] = AppliedRulesReportPolicy.acknowledged(current, version).toString()
        }
    }

    /** Returns the persisted rule set JSON, or null. */
    suspend fun rulesJson(): String? = read(KEY_RULES_JSON)

    /**
     * Issue #465 review: "an unlink was started and may not have finished". Written **before** the first
     * step of the unlink and cleared after the last, so a process death in between is resumed at the next
     * start instead of leaving an unpaired phone still holding device admin. Every unlink step is
     * idempotent, so re-running it is safe.
     */
    suspend fun setUnlinkPending(pending: Boolean) {
        store.edit {
            it[KEY_UNLINK_PENDING] = pending
            // A phone with a pairing starts a new removal; without one, the last removal is being finished.
            if (pending && !it[KEY_DEVICE_ID].isNullOrBlank()) it.remove(KEY_REMOVAL_STATE)
        }
        synchronized(this) {
            unlinkPendingCache = pending
            unlinkPendingLoaded = true
        }
    }

    /** The removal is complete: the mark goes, and the pairing page may say so until the next pairing. */
    suspend fun finishUnlink() {
        store.edit {
            it[KEY_UNLINK_PENDING] = false
            if (it[KEY_DEVICE_ID].isNullOrBlank()) it[KEY_REMOVAL_STATE] = REMOVAL_FINISHED
        }
        synchronized(this) {
            unlinkPendingCache = false
            unlinkPendingLoaded = true
        }
    }

    /** False once the notice of this removal was shown, however often the removal has to be run again. */
    suspend fun removalNoticeDue(): Boolean = store.data.first()[KEY_REMOVAL_STATE] == null

    suspend fun recordRemovalNotice() {
        store.edit { if (it[KEY_DEVICE_ID].isNullOrBlank()) it[KEY_REMOVAL_STATE] = REMOVAL_NOTICE_SHOWN }
    }

    /** True from the end of a confirmed removal until the next pairing. Never after "Pair again". */
    suspend fun removedFromFamily(): Boolean = store.data.first().let {
        it[KEY_REMOVAL_STATE] == REMOVAL_FINISHED && it[KEY_DEVICE_ID].isNullOrBlank()
    }

    /**
     * Asked at app start: true when an unlink was started and not finished; see [setUnlinkPending]. A mark on a phone
     * that has a device id is not acted on: it belongs to an earlier pairing, or the run ended before the pairing was
     * cleared. It is dropped, and the server has to confirm the removal of this pairing again.
     */
    suspend fun unlinkPending(): Boolean {
        val pending = withContext(Dispatchers.IO) { unlinkPendingSync() }
        if (!pending && store.data.first()[KEY_UNLINK_PENDING] == true) {
            store.edit { if (!unlinkPendingCache) it.remove(KEY_UNLINK_PENDING) }
        }
        return pending
    }

    private suspend fun storedUnlinkPending(): Boolean = store.data.first().let {
        it[KEY_UNLINK_PENDING] == true && it[KEY_DEVICE_ID].isNullOrBlank()
    }

    /** Synchronous snapshot of durable unlink-pending state for service teardown and recovery gates. */
    fun unlinkPendingSync(): Boolean {
        if (!unlinkPendingLoaded) {
            synchronized(this) {
                if (!unlinkPendingLoaded) {
                    unlinkPendingCache = runBlocking { storedUnlinkPending() }
                    unlinkPendingLoaded = true
                }
            }
        }
        return unlinkPendingCache
    }

    /**
     * Synchronous snapshot of the persisted first revocation answer, for [com.familyshield.agent.network
     * .UnlinkPolicy] (#1162). Blocking read once per process, for the same reason [deviceTokenSync] does it:
     * the provider is not a coroutine.
     */
    fun firstRevokedAtMsSync(): Long? {
        if (!firstRevokedLoaded) {
            synchronized(this) {
                if (!firstRevokedLoaded) {
                    firstRevokedCache = runBlocking { store.data.first()[KEY_FIRST_REVOKED_AT] }
                    firstRevokedLoaded = true
                }
            }
        }
        return firstRevokedCache
    }

    /** Stores the first `device_revoked` answer, or clears it. Called from the policy's persist callback. */
    suspend fun saveFirstRevokedAtMs(ms: Long?) {
        firstRevokedCache = ms
        firstRevokedLoaded = true
        store.edit { prefs ->
            if (ms == null) prefs.remove(KEY_FIRST_REVOKED_AT) else prefs[KEY_FIRST_REVOKED_AT] = ms
        }
    }

    /**
     * Issue #465: drop the cached rule set when this phone is no longer linked to a family. The last
     * rules the server sent are the ones a deleted family's phone would otherwise keep enforcing.
     *
     * Issue #475: the applied version goes with it. Keeping it would leave this phone claiming it applied
     * a ruleset it no longer holds, and on a re-pair to another child the parent would read that stale
     * number — below what the server issued, so the server stores it and the app shows "not received yet"
     * for a change the phone never had (#500 review).
     */
    suspend fun forgetRules() {
        store.edit {
            it.remove(KEY_RULES_JSON)
            it.remove(KEY_APPLIED_RULES_VERSION)
            // Karim 23 Nov: and what the server was told, so a re-paired phone reports its first version at once.
            it.remove(KEY_REPORTED_APPLIED_RULES_VERSION)
        }
    }

    /** Persists the merged default-category blocklist (packageId -> category JSON). */
    suspend fun saveBlocklistJson(json: String) {
        store.edit { it[KEY_BLOCKLIST_JSON] = json }
    }

    /** Returns the persisted merged blocklist JSON, or null. */
    suspend fun blocklistJson(): String? = read(KEY_BLOCKLIST_JSON)

    suspend fun saveBlocklistDomainsJson(json: String) {
        store.edit { it[KEY_BLOCKLIST_DOMAINS_JSON] = json }
    }

    suspend fun blocklistDomainsJson(): String? = read(KEY_BLOCKLIST_DOMAINS_JSON)

    /** Flip4, 11 Dec: persisted `host/path` prefix -> blocked category map for the address-bar check. */
    suspend fun saveBlocklistPathsJson(json: String) {
        store.edit { it[KEY_BLOCKLIST_PATHS_JSON] = json }
    }

    suspend fun blocklistPathsJson(): String? = read(KEY_BLOCKLIST_PATHS_JSON)

    /** #1811: persisted alert-only helpline domain -> serviceId map (never blocked). */
    suspend fun saveHelplineDomainsJson(json: String) {
        store.edit { it[KEY_HELPLINE_DOMAINS_JSON] = json }
    }

    suspend fun helplineDomainsJson(): String? = read(KEY_HELPLINE_DOMAINS_JSON)

    /** #1811: persisted alert-only helpline `host/path` -> serviceId map (never blocked). */
    suspend fun saveHelplinePathsJson(json: String) {
        store.edit { it[KEY_HELPLINE_PATHS_JSON] = json }
    }

    suspend fun helplinePathsJson(): String? = read(KEY_HELPLINE_PATHS_JSON)

    /**
     * Synchronous snapshot of the device JWT for interceptors.
     * // NOTE: blocking read once per process — interceptors cannot suspend. Without this, a cold
     * process (e.g. after reboot, before any suspend read) would send requests unsigned.
     * // #1580: retries with cooldown when [secure.unreadable] is true so a transient cold-start
     * Keystore hiccup never poisons the process cache.
     */
    fun deviceTokenSync(): String? {
        if (!tokenLoaded) {
            synchronized(this) {
                if (!tokenLoaded) {
                    val now = System.currentTimeMillis()
                    if (ColdStartSecretCache.shouldSkipRetryInsideCooldown(tokenUnreadableAttemptMs, now)) {
                        return tokenCache
                    }
                    val value = runBlocking { readSecret(KEY_DEVICE_TOKEN, SECURE_DEVICE_TOKEN) }
                        ?.takeIf { it.isNotBlank() }
                    val unreadableNow = secure.unreadable
                    tokenCache = value
                    tokenLoaded = ColdStartSecretCache.shouldMarkLoaded(
                        value = value,
                        retryNullOnlyWhenUnreadable = true,
                        isStoreUnreadable = unreadableNow,
                    )
                    tokenUnreadableAttemptMs = if (value == null && unreadableNow) now else Long.MIN_VALUE
                }
            }
        }
        return tokenCache
    }

    /**
     * Synchronous cached snapshot of the HMAC secret for interceptors.
     * // NOTE: blocking read once per process — same cold-start guard as [deviceTokenSync];
     * without it, a fresh process would send internal requests unsigned (secret null until
     * the first suspend read loads it), and the server rejects them with 401 (fail-closed).
     * // #1580: never caches a null read as loaded so a transient cold-start failure self-heals on
     * the next signed request.
     */
    fun hmacSecretSync(): String? = hmacCache.getOrLoad(
        isStoreUnreadable = { secure.unreadable },
        reopenIfUnreadable = { secure.reopenIfUnreadable() },
        loader = { runBlocking { readSecret(KEY_HMAC_SECRET, SECURE_HMAC_SECRET) } },
    )

    /** Returns the paired server base URL, or null when not yet provisioned. */
    suspend fun baseUrl(): String? = read(KEY_BASE_URL).also {
        baseUrlCache = it
        baseUrlLoaded = true
    }

    /** Saving and clearing a pairing say what is true now; a reading that began earlier may no longer change it. */
    private fun publishDecision(decision: PairingDecision) = synchronized(decisionLock) {
        pairingWrites += 1
        cachedDecision = decision
    }

    /** For a reading without [transitionMutex]: it is kept only if no pairing was saved or cleared meanwhile. */
    private fun rememberUnlessChanged(decision: PairingDecision, writesSeen: Int) = synchronized(decisionLock) {
        if (pairingWrites == writesSeen) cachedDecision = decision
    }

    @Volatile private var consentPeriodCache: String? = null
    @Volatile private var consentPeriodLoaded = false

    /** Current Decision 1A pairing classification cached in this process (UNCLASSIFIED until first classify). */
    fun currentDecisionSnapshot(): PairingDecision = cachedDecision

    /** Capability 1 (`S1` only): true only after verified S1 classification with no active switch. */
    suspend fun isSignAndUploadAllowed(): Boolean = classifyPairingState().canSignAndUpload

    /** Capability 2 (`isManaged` tri-state: `UNMANAGED`, `MANAGED`, `NO_CHANGE`) via verified classification. */
    suspend fun managedDecision(): ManagedDecision = classifyPairingState().managed

    /** Synchronous Capability 2 snapshot (reads read-only stores once when `UNCLASSIFIED`). */
    fun managedDecisionSync(): ManagedDecision {
        val current = cachedDecision
        if (current.state == PairingLifecycleState.UNCLASSIFIED) {
            return runBlocking { classifyReadOnlySnapshotNoWrites() }.managed
        }
        return current.managed
    }

    /** True on `MANAGED` (`S1`/`S2`/`S3`); false on `UNMANAGED` (`S0`) and `NO_CHANGE` (`S4`/unreadable). */
    suspend fun isManagedToStartNew(): Boolean = managedDecision() == ManagedDecision.MANAGED

    /** Synchronous [isManagedToStartNew] for background receivers and fresh component launches. */
    fun isManagedToStartNewSync(): Boolean = managedDecisionSync() == ManagedDecision.MANAGED

    /**
     * True when already-active protection must stay armed (`MANAGED` or `NO_CHANGE`: "stop nothing running,
     * start nothing new"); false ONLY on confirmed `UNMANAGED` (`S0`).
     */
    suspend fun isManagedWhenAlreadyActive(): Boolean = when (managedDecision()) {
        ManagedDecision.MANAGED, ManagedDecision.NO_CHANGE -> true
        ManagedDecision.UNMANAGED -> false
    }

    /** Synchronous [isManagedWhenAlreadyActive] for accessibility/overlay/VPN/admin guards. */
    fun isManagedWhenAlreadyActiveSync(): Boolean = when (managedDecisionSync()) {
        ManagedDecision.MANAGED, ManagedDecision.NO_CHANGE -> true
        ManagedDecision.UNMANAGED -> false
    }

    /** Capability 3 (`mayCollect`): true in `S1` or `S2` (verified in-process) iff consent and scope are current. */
    suspend fun mayCollect(consentCurrent: Boolean, scopeStillCurrent: Boolean = true): Boolean =
        classifyPairingState(consentCurrent = consentCurrent, scopeStillCurrent = scopeStillCurrent).mayCollect

    /** Synchronous Capability 3 check for capture/service hot paths. */
    fun mayCollectSync(consentCurrent: Boolean, scopeStillCurrent: Boolean = true): Boolean {
        if (!consentCurrent || !scopeStillCurrent) return false
        val current = cachedDecision
        val decision = if (current.state == PairingLifecycleState.UNCLASSIFIED) {
            runBlocking { classifyReadOnlySnapshotNoWrites(consentCurrent = true, scopeStillCurrent = true) }
        } else {
            current
        }
        return decision.hasCollectibleIdentity
    }

    /** Explicit queue-scope decision separating confirmed S0 unlink (`Unpaired`) from non-destructive holds. */
    suspend fun resolveScanScopeDecision(
        consentCurrent: Boolean? = null,
        scopeStillCurrent: Boolean? = null,
    ): ScanScopeDecision = classifyPairingState(
        consentCurrent = consentCurrent,
        scopeStillCurrent = scopeStillCurrent,
    ).scanScopeDecision

    /**
     * Whose a row collected now is, or null when nothing may be collected: no pairing, one that must be repeated, or
     * one that is being saved or removed. Read it when the thing happens, not when the row is written, so a write that
     * comes late cannot land in the next pairing.
     */
    fun ownerForNewRowSync(): RowOwner? {
        if (unlinkPendingSync()) return null
        val decision = cachedDecision.takeIf { it.state != PairingLifecycleState.UNCLASSIFIED }
            ?: runBlocking { classifyReadOnlySnapshotNoWrites() }
        if (!decision.hasCollectibleIdentity) return null
        val scope = (decision.scanScopeDecision as? ScanScopeDecision.Value)?.scope ?: inProcessVerifiedScope
        return scope?.let { RowOwner(it, consentPeriodSync(), planVersionSync()) }
    }

    /**
     * The settings period in the server's own words, or null when the phone does not know it: before the first rules,
     * and between a pause and the next rules. The server then judges a row by its time.
     */
    override fun consentPeriodSync(): String? {
        if (!consentPeriodLoaded) {
            synchronized(this) {
                if (!consentPeriodLoaded) {
                    consentPeriodCache = runBlocking { read(KEY_CONSENT_PERIOD) }
                    consentPeriodLoaded = true
                }
            }
        }
        return consentPeriodCache
    }

    /** Goes up with every pairing that is saved or cleared. Changes only under [planLock]. */
    @Volatile private var rulesPairing = 0

    /** To be read before the rules are asked for, and handed over with what they say, see [saveConsentPeriod] and [hearPlan]. */
    fun rulesPairing(): Int = rulesPairing

    /** Around the write that saves or clears a pairing: the period and the plan of the one before end in memory first. */
    private suspend fun changePairing(write: suspend () -> Unit) = planLock.withLock {
        rulesPairing += 1
        forgetConsentPeriod()
        planCache = HeardPlan()
        write()
    }

    /** Keeps the period that came with the rules, unless the pairing they were asked for is over ([askedIn], null = now). */
    suspend fun saveConsentPeriod(period: String, askedIn: Int? = null) {
        val pairing = askedIn ?: rulesPairing
        planLock.withLock {
            if (pairing != rulesPairing) return
            synchronized(this) {
                consentPeriodCache = period
                consentPeriodLoaded = true
            }
            storeConsentPeriod()
        }
    }

    /** Writes what the memory holds: of two changes close together the later one counts, whichever is written last. */
    suspend fun storeConsentPeriod() {
        store.edit { prefs ->
            val newest = consentPeriodCache
            if (newest == null) prefs.remove(KEY_CONSENT_PERIOD) else prefs[KEY_CONSENT_PERIOD] = newest
        }
    }

    /** Forgets the period in memory, at once; [storeConsentPeriod] does it on disk. */
    fun forgetConsentPeriod() = synchronized(this) {
        consentPeriodCache = null
        consentPeriodLoaded = true
    }

    /** Null until it was read. Guarded by [planLock]. */
    @Volatile private var planCache: HeardPlan? = null
    private val planLock = kotlinx.coroutines.sync.Mutex()

    private fun planSync(): HeardPlan = planCache ?: runBlocking {
        planLock.withLock {
            planCache ?: HeardPlan(read(KEY_PLAN_PAUSED) == "1", read(KEY_PLAN_PAUSE_VERSION)?.toIntOrNull()).also { planCache = it }
        }
    }

    /**
     * ADR-0099: the number for what the phone collects now, the highest it has heard with "running" in this pairing. Null
     * before the first one and while the last word was "paused": the server then takes the data only when nothing is paused.
     */
    override fun planVersionSync(): Int? = planSync().let { it.version.takeUnless { _ -> it.paused } }

    /** The two fields about the plan that came with the rules, unless the pairing they were asked for is over. */
    suspend fun hearPlan(service: String?, serviceVersion: Int?, askedIn: Int? = null) {
        val pairing = askedIn ?: rulesPairing
        planSync()
        planLock.withLock {
            if (pairing != rulesPairing) return
            val before = planCache ?: return
            val heard = before.after(service, serviceVersion)
            if (heard == before) return
            planCache = heard
            store.edit {
                it[KEY_PLAN_PAUSED] = if (heard.paused) "1" else "0"
                if (heard.version != null) it[KEY_PLAN_PAUSE_VERSION] = heard.version.toString()
            }
        }
    }

    /** When the present pairing was saved, or null when a version did it whose rows did not know their pairing. */
    suspend fun pairedAtMs(): Long? = read(KEY_PAIRED_AT)?.toLongOrNull()

    /** Synchronous capability 1 check (read-only; returns false before classification or outside S1). */
    fun isSignAndUploadAllowedSync(): Boolean {
        val current = cachedDecision
        if (current.state == PairingLifecycleState.UNCLASSIFIED) {
            return runBlocking { classifyReadOnlySnapshotNoWrites() }.canSignAndUpload
        }
        return current.canSignAndUpload
    }

    /** Verified device JWT for OkHttp Bearer auth (`null` outside verified S1). */
    fun verifiedDeviceTokenSync(): String? {
        if (!isSignAndUploadAllowedSync()) return null
        return deviceTokenSync()
    }

    /** Verified HMAC secret for OkHttp request signing (`null` outside verified S1). */
    fun verifiedHmacSecretSync(): String? {
        if (!isSignAndUploadAllowedSync()) return null
        return hmacSecretSync()
    }

    /**
     * Classifies durable state across DataStore and SecureStore under Decision 1A, performing
     * S4 recovery settlement, legacy adoption CAS, or `KEY_PAIRING_REQUIRED` persistence ONLY when
     * `transitionMutex` is free and BOTH stores read cleanly (Claude 3.2, Row C, 3.5).
     */
    suspend fun classifyPairingState(
        consentCurrent: Boolean? = null,
        scopeStillCurrent: Boolean? = null,
    ): PairingDecision {
        val writesSeen = pairingWrites
        if (!transitionMutex.tryLock()) {
            val concurrentDecision = runCatching {
                classifyReadOnly(saveLockHeld = true, consentCurrent = consentCurrent, scopeStillCurrent = scopeStillCurrent)
            }.getOrElse {
                PairingClassifier.classify(
                    PairingSnapshot(
                        initialized = true,
                        settingsReadable = false,
                        secureReadable = !secure.unreadable,
                        inProcessVerifiedScope = inProcessVerifiedScope,
                        consentCurrent = consentCurrent,
                        scopeStillCurrent = scopeStillCurrent,
                    ),
                )
            }
            rememberUnlessChanged(concurrentDecision, writesSeen)
            return concurrentDecision
        }
        return try {
            // Re-read inside transitionMutex (Claude Row C) so a settlement never races a just-finished savePairing.
            var decision = classifyReadOnly(
                saveLockHeld = false,
                consentCurrent = consentCurrent,
                scopeStillCurrent = scopeStillCurrent,
            )
            when (decision.settlementAction) {
                SettlementAction.SETTLE_TO_UNPAIRED -> {
                    val settled = runCatching {
                        store.edit {
                            it.remove(KEY_PAIRING_TRANSITION_PENDING)
                            it.remove(KEY_PAIRING_REQUIRED)
                        }
                        val check = store.data.first()
                        check[KEY_PAIRING_TRANSITION_PENDING].isNullOrBlank() && (check[KEY_PAIRING_REQUIRED] != true)
                    }.getOrDefault(false)
                    if (settled) {
                        decision = classifyReadOnly(
                            saveLockHeld = false,
                            consentCurrent = consentCurrent,
                            scopeStillCurrent = scopeStillCurrent,
                        )
                    }
                }
                SettlementAction.SETTLE_TO_PAIRING_REQUIRED -> {
                    val settled = runCatching {
                        store.edit {
                            it[KEY_PAIRING_REQUIRED] = true
                            it.remove(KEY_PAIRING_TRANSITION_PENDING)
                        }
                        val check = store.data.first()
                        check[KEY_PAIRING_REQUIRED] == true && check[KEY_PAIRING_TRANSITION_PENDING].isNullOrBlank()
                    }.getOrDefault(false)
                    if (settled) {
                        decision = classifyReadOnly(
                            saveLockHeld = false,
                            consentCurrent = consentCurrent,
                            scopeStillCurrent = scopeStillCurrent,
                        )
                    }
                }
                SettlementAction.NONE -> Unit
            }
            if (decision.legacyAdoptable) {
                val adopted = adoptLegacyPairingLocked()
                decision = classifyReadOnly(
                    saveLockHeld = false,
                    consentCurrent = consentCurrent,
                    scopeStillCurrent = scopeStillCurrent,
                )
                if (!adopted && decision.legacyAdoptable) {
                    decision = decision.copy(
                        state = PairingLifecycleState.TEMPORARILY_UNAVAILABLE,
                        canSignAndUpload = false,
                        mayCollect = false,
                        scanScopeDecision = ScanScopeDecision.HoldUnavailable,
                        legacyAdoptable = false,
                    )
                }
            }
            if (decision.persistPairingRequired &&
                decision.state == PairingLifecycleState.PAIRING_REQUIRED &&
                !secure.unreadable
            ) {
                // 3.5: writer-on-detection sets KEY_PAIRING_REQUIRED only, both stores readable, never when pending set.
                runCatching {
                    store.edit { prefs ->
                        if (prefs[KEY_PAIRING_TRANSITION_PENDING].isNullOrBlank()) {
                            prefs[KEY_PAIRING_REQUIRED] = true
                        }
                    }
                }
                decision = classifyReadOnly(
                    saveLockHeld = false,
                    consentCurrent = consentCurrent,
                    scopeStillCurrent = scopeStillCurrent,
                )
            }
            if (decision.state == PairingLifecycleState.PAIRED) {
                val scope = (decision.scanScopeDecision as? ScanScopeDecision.Value)?.scope
                if (scope != null) inProcessVerifiedScope = scope
            } else if (decision.state == PairingLifecycleState.UNPAIRED ||
                decision.state == PairingLifecycleState.PAIRING_REQUIRED ||
                decision.state == PairingLifecycleState.TRANSITION_IN_PROGRESS
            ) {
                inProcessVerifiedScope = null
            }
            cachedDecision = decision
            decision
        } finally {
            transitionMutex.unlock()
        }
    }

    private suspend fun classifyReadOnlySnapshotNoWrites(
        consentCurrent: Boolean? = null,
        scopeStillCurrent: Boolean? = null,
    ): PairingDecision {
        val writesSeen = pairingWrites
        val lockHeld = !transitionMutex.tryLock()
        if (!lockHeld) transitionMutex.unlock()
        val decision = runCatching {
            classifyReadOnly(
                saveLockHeld = lockHeld,
                consentCurrent = consentCurrent,
                scopeStillCurrent = scopeStillCurrent,
            )
        }.getOrElse {
            PairingClassifier.classify(
                PairingSnapshot(
                    initialized = true,
                    settingsReadable = false,
                    secureReadable = !secure.unreadable,
                    inProcessVerifiedScope = inProcessVerifiedScope,
                    consentCurrent = consentCurrent,
                    scopeStillCurrent = scopeStillCurrent,
                ),
            )
        }
        rememberUnlessChanged(decision, writesSeen)
        return decision
    }

    private suspend fun classifyReadOnly(
        saveLockHeld: Boolean,
        consentCurrent: Boolean? = null,
        scopeStillCurrent: Boolean? = null,
    ): PairingDecision {
        secure.reopenIfUnreadable()
        val prefs = try {
            store.data.first()
        } catch (_: Exception) {
            return PairingClassifier.classify(
                PairingSnapshot(
                    initialized = true,
                    settingsReadable = false,
                    secureReadable = !secure.unreadable,
                    saveLockHeld = saveLockHeld,
                    inProcessVerifiedScope = inProcessVerifiedScope,
                    consentCurrent = consentCurrent,
                    scopeStillCurrent = scopeStillCurrent,
                ),
            )
        }
        val secureReadable = !secure.unreadable
        val token = if (secureReadable) readSecretLockedForSnapshot(KEY_DEVICE_TOKEN, SECURE_DEVICE_TOKEN, prefs) else null
        val hmac = if (secureReadable) readSecretLockedForSnapshot(KEY_HMAC_SECRET, SECURE_HMAC_SECRET, prefs) else null
        val stillSecureReadable = secureReadable && !secure.unreadable
        val snapshot = PairingSnapshot(
            initialized = true,
            settingsReadable = true,
            secureReadable = stillSecureReadable,
            transitionPendingFlag = prefs[KEY_PAIRING_TRANSITION_PENDING]?.takeIf { it.isNotBlank() },
            saveLockHeld = saveLockHeld,
            pairingRequiredFlag = prefs[KEY_PAIRING_REQUIRED] == true,
            deviceId = prefs[KEY_DEVICE_ID],
            childId = prefs[KEY_CHILD_ID],
            enrollmentKey = prefs[KEY_ENROLLMENT_KEY],
            scanScope = prefs[KEY_SCAN_SCOPE],
            pairingFormat = prefs[KEY_PAIRING_FORMAT],
            pairingSeal = prefs[KEY_PAIRING_SEAL],
            deviceToken = token,
            hmacSecret = hmac,
            inProcessVerifiedScope = inProcessVerifiedScope,
            consentCurrent = consentCurrent,
            scopeStillCurrent = scopeStillCurrent,
        )
        return PairingClassifier.classify(snapshot)
    }

    private fun readSecretLockedForSnapshot(
        plainKey: Preferences.Key<String>,
        secureKey: String,
        prefs: Preferences,
    ): String? {
        val fromSecure = secure.getString(secureKey)?.takeIf { it.isNotBlank() }
        if (fromSecure != null || secure.unreadable) return fromSecure
        return prefs[plainKey]?.takeIf { it.isNotBlank() }
    }

    private suspend fun adoptLegacyPairingLocked(): Boolean = runCatching {
        val initial = store.data.first()
        val devId = initial[KEY_DEVICE_ID]?.takeIf { it.isNotBlank() } ?: return false
        val chId = initial[KEY_CHILD_ID]?.takeIf { it.isNotBlank() } ?: return false
        if (!initial[KEY_PAIRING_TRANSITION_PENDING].isNullOrBlank()) return false
        if (initial[KEY_PAIRING_REQUIRED] == true) return false
        if (!initial[KEY_PAIRING_FORMAT].isNullOrBlank() ||
            !initial[KEY_SCAN_SCOPE].isNullOrBlank() ||
            !initial[KEY_PAIRING_SEAL].isNullOrBlank()
        ) return false
        if (secure.unreadable) return false
        val tok = secure.getString(SECURE_DEVICE_TOKEN)?.takeIf { it.isNotBlank() } ?: return false
        val hmac = secure.getString(SECURE_HMAC_SECRET)?.takeIf { it.isNotBlank() } ?: return false
        if (secure.unreadable) return false
        val scope = PairingClassifier.enrollmentScope(chId, devId)
        val envKey = initial[KEY_ENROLLMENT_KEY]?.takeIf { it.isNotBlank() } ?: uuidGenerator()
        val seal = PairingSeal.compute(tok, hmac, devId, chId, envKey, scope)
        store.edit { prefs ->
            if (prefs[KEY_DEVICE_ID] != devId || prefs[KEY_CHILD_ID] != chId) return@edit
            if (!prefs[KEY_PAIRING_TRANSITION_PENDING].isNullOrBlank()) return@edit
            if (prefs[KEY_PAIRING_REQUIRED] == true) return@edit
            if (!prefs[KEY_PAIRING_FORMAT].isNullOrBlank() ||
                !prefs[KEY_SCAN_SCOPE].isNullOrBlank() ||
                !prefs[KEY_PAIRING_SEAL].isNullOrBlank()
            ) return@edit
            if (prefs[KEY_ENROLLMENT_KEY].isNullOrBlank()) prefs[KEY_ENROLLMENT_KEY] = envKey
            prefs[KEY_SCAN_SCOPE] = scope
            prefs[KEY_PAIRING_FORMAT] = PairingSeal.FORMAT_V1
            prefs[KEY_PAIRING_SEAL] = seal
        }
        val verify = store.data.first()
        val adopted = verify[KEY_PAIRING_FORMAT] == PairingSeal.FORMAT_V1 &&
            verify[KEY_SCAN_SCOPE] == scope &&
            verify[KEY_PAIRING_SEAL] == seal
        if (adopted && testAfterSaveHook == null) {
            com.familyshield.agent.security.PriorPairingEvidenceStore.markPairingCommitted(context, devId)
        }
        adopted
    }.getOrDefault(false)

    /**
     * For the start of the app: a pairing that was interrupted is finished, with what [savePairing] does after its last
     * write.
     */
    suspend fun finishSavedPairing() = transitionMutex.withLock {
        if (classifyReadOnly(saveLockHeld = false).state != PairingLifecycleState.PAIRED) return@withLock
        val enrollmentKey = durableEnrollmentKey() ?: return@withLock
        com.familyshield.agent.security.PriorPairingEvidenceStore.markPairingCommitted(context, deviceId())
        TamperState.finishActiveProtectionRemovedEnrollmentKey(context, enrollmentKey)
    }

    /** True when verified S1 signing & upload is allowed. */
    @Deprecated("Use capability-specific helpers (isSignAndUploadAllowed / isManaged* / mayCollect)")
    suspend fun isPaired(): Boolean = isSignAndUploadAllowed()

    /** True when the encrypted store could not be opened at all (fail-closed); the pairing claim flags this. */
    fun secureStoreUnreadable(): Boolean = secure.unreadable

    /**
     * Persists the pairing result under Decision 1A (`one-flag rule`) and C1/C8:
     * 1. Refuses entry (0 writes) on S1, S2, or invalid/incomplete credentials (C8).
     * 2. Writes ONLY `KEY_PAIRING_TRANSITION_PENDING` (1 opaque key, no history bit) before Step 3.
     * 3. Writes credentials synchronously and verifies `commit()`, `!unreadable`, and exact read-back (C1).
     * 4. Commits identity, scope, format, HMAC seal and clears `KEY_PAIRING_TRANSITION_PENDING` &
     *    `KEY_PAIRING_REQUIRED` together in one final atomic DataStore edit before updating caches.
     */
    suspend fun savePairing(baseUrl: String, deviceJwt: String, deviceId: String, childId: String, hmacSecret: String? = null): Boolean {
        if (deviceJwt.isBlank() || deviceId.isBlank() || childId.isBlank() || hmacSecret.isNullOrBlank()) {
            return false
        }
        return transitionMutex.withLock {
            secure.reopenIfUnreadable()
            val entryDecision = runCatching { classifyReadOnly(saveLockHeld = false) }.getOrNull()
                ?: return@withLock false
            if (!PairingClassifier.canStartSave(entryDecision)) {
                return@withLock false
            }
            // An unfinished removal was confirmed, so its PIN goes before the next family comes in.
            if (runCatching { store.data.first()[KEY_UNLINK_PENDING] == true }.getOrDefault(false)) {
                secure.putStringCommitted(SecureStore.KEY_PARENT_PIN, null)
                com.familyshield.agent.security.SharedPrefsParentPinMarkerStore(context).clearCommitted()
            }
            val transitionToken = uuidGenerator()
            val flagWritten = runCatching {
                store.edit { it[KEY_PAIRING_TRANSITION_PENDING] = transitionToken }
                store.data.first()[KEY_PAIRING_TRANSITION_PENDING] == transitionToken
            }.getOrDefault(false)
            if (!flagWritten) {
                publishDecision(runCatching { classifyReadOnly(saveLockHeld = false) }.getOrElse { cachedDecision })
                return@withLock false
            }
            inProcessVerifiedScope = null
            publishDecision(runCatching { classifyReadOnly(saveLockHeld = true) }.getOrElse { cachedDecision })
            onBeforeCredentialWriteForTesting?.invoke()

            // #442: before the credentials, so no upload can reach the new family under an answer from an earlier pairing.
            // When the older answer could not be dropped it is not marked as given in this setup either.
            if (testAfterSaveHook == null && !com.familyshield.agent.setup.AppInfoSharing.takeOverForPairing(context)) {
                publishDecision(runCatching { classifyReadOnly(saveLockHeld = false) }.getOrElse { cachedDecision })
                return@withLock false
            }
            // A waiting alert stays with the pairing it belongs to.
            if (testAfterSaveHook == null && !com.familyshield.agent.security.AlertPairing.of(context).begin()) {
                com.familyshield.agent.setup.AppInfoSharing.pairingNotStored(context)
                publishDecision(runCatching { classifyReadOnly(saveLockHeld = false) }.getOrElse { cachedDecision })
                return@withLock false
            }
            // #1636: likewise, what a parent confirmed on Xiaomi's pages is kept for the same child only.
            if (testAfterSaveHook == null && !com.familyshield.agent.setup.MiuiAutostartPolicy.takeOverForPairing(context, childId)) {
                com.familyshield.agent.setup.AppInfoSharing.pairingNotStored(context)
                publishDecision(runCatching { classifyReadOnly(saveLockHeld = false) }.getOrElse { cachedDecision })
                return@withLock false
            }
            if (!secureWriter.writePairing(SECURE_DEVICE_TOKEN, deviceJwt, SECURE_HMAC_SECRET, hmacSecret)) {
                if (testAfterSaveHook == null) com.familyshield.agent.setup.AppInfoSharing.pairingNotStored(context)
                tokenCache = null
                tokenLoaded = false
                publishDecision(runCatching { classifyReadOnly(saveLockHeld = false) }.getOrElse { cachedDecision })
                return@withLock false
            }
            onBeforeFinalCommitForTesting?.invoke()
            // A new pairing starts without wrong tries, also when an earlier removal could not clear them.
            pinAttempts.clear()

            val enrollmentKey = uuidGenerator()
            val scanScope = PairingClassifier.enrollmentScope(childId, deviceId)
            val seal = PairingSeal.compute(
                deviceToken = deviceJwt,
                hmacSecret = hmacSecret,
                deviceId = deviceId,
                childId = childId,
                enrollmentKey = enrollmentKey,
                scanScope = scanScope,
            )
            val finalCommitted = runCatching {
                changePairing { store.edit {
                    it[KEY_BASE_URL] = baseUrl
                    it.remove(KEY_DEVICE_TOKEN)
                    it[KEY_DEVICE_ID] = deviceId
                    it[KEY_ENROLLMENT_KEY] = enrollmentKey
                    it[KEY_CHILD_ID] = childId
                    it[KEY_SCAN_SCOPE] = scanScope
                    it[KEY_PAIRING_FORMAT] = PairingSeal.FORMAT_V1
                    it[KEY_PAIRING_SEAL] = seal
                    it.remove(KEY_HMAC_SECRET)
                    it.remove(KEY_PAIRING_REQUIRED)
                    it.remove(KEY_PAIRING_TRANSITION_PENDING)
                    // A new pairing starts clean: what is left of an earlier removal must not stop or remove it.
                    it.remove(KEY_UNLINK_PENDING)
                    it.remove(KEY_REMOVAL_STATE)
                    // Flip4, 11 Dec: reset enrolment-scoped flags together in the final atomic commit.
                    it.remove(KEY_INSTALLED_APPS_HASH)
                    it.remove(KEY_INSTALLED_APPS_REPORTED_AT)
                    // #1636: the battery notice belongs to the enrolment; a new pairing starts with none shown.
                    removeBatteryEpisode(it)
                    // A new pairing starts protected: the end belonged to the old one.
                    it.remove(KEY_PROTECTION_END)
                    // #1729: sealed usage batches and sub-minute remainders belong to the enrolment.
                    it.remove(KEY_PENDING_USAGE_BATCH)
                    it.remove(KEY_USAGE_REMAINDER_MS)
                    it.remove(KEY_USAGE_REMAINDER_DAY)
                    it.remove(KEY_CONSENT_PERIOD)
                    it.remove(KEY_PLAN_PAUSED)
                    it.remove(KEY_PLAN_PAUSE_VERSION)
                    // The next scan of new apps only takes note: apps from before this pairing are not its business.
                    it.remove(stringPreferencesKey(KEY_INSTALL_SCAN_AT))
                    it.remove(stringPreferencesKey(KEY_INSTALL_SCAN_SEQ))
                    it.remove(stringPreferencesKey(KEY_INSTALL_SCAN_BOOT))
                    it.remove(stringPreferencesKey(KEY_INSTALL_SCAN_PERIOD))
                    it[KEY_PAIRED_AT] = System.currentTimeMillis().toString()
                    // #1865: deferred same-day backfill deltas belong strictly to the enrolment.
                    it.remove(KEY_DEFERRED_BACKFILL_DAY)
                    it.remove(KEY_DEFERRED_BACKFILL)
                    it.remove(KEY_DEFERRED_BACKFILL_PERIOD)
                } }
                val verified = store.data.first()
                verified[KEY_DEVICE_ID] == deviceId &&
                    verified[KEY_CHILD_ID] == childId &&
                    verified[KEY_ENROLLMENT_KEY] == enrollmentKey &&
                    verified[KEY_SCAN_SCOPE] == scanScope &&
                    verified[KEY_PAIRING_FORMAT] == PairingSeal.FORMAT_V1 &&
                    verified[KEY_PAIRING_SEAL] == seal &&
                    verified[KEY_PAIRING_TRANSITION_PENDING].isNullOrBlank() &&
                    verified[KEY_PAIRING_REQUIRED] != true
            }.getOrDefault(false)
            if (!finalCommitted) {
                publishDecision(runCatching { classifyReadOnly(saveLockHeld = false) }.getOrElse { cachedDecision })
                return@withLock false
            }

            // osra-security#80: a fresh pairing saved on this build is never an upgrade from an earlier build.
            markUpgradeMigrated()
            if (testAfterSaveHook != null) {
                testAfterSaveHook.invoke()
            } else {
                com.familyshield.agent.security.PriorPairingEvidenceStore.markPairingCommitted(context, deviceId)
                TamperState.clearProtectionRemovedForRepair(context)
                TamperState.setActiveProtectionRemovedEnrollmentKey(context, enrollmentKey)
                runCatching { com.familyshield.agent.security.ProtectionRemovedWorker.cancel(context) }
            }
            synchronized(this) {
                unlinkPendingCache = false
                unlinkPendingLoaded = true
            }
            baseUrlCache = baseUrl
            tokenCache = deviceJwt
            deviceIdCache = deviceId
            deviceIdLoaded = true
            childIdCache = childId
            hmacCache.setKnown(hmacSecret, authoritativeNull = false)
            baseUrlLoaded = true
            tokenLoaded = true
            tokenUnreadableAttemptMs = Long.MIN_VALUE
            inProcessVerifiedScope = scanScope
            publishDecision(runCatching { classifyReadOnly(saveLockHeld = false) }.getOrElse { cachedDecision })
            pairingGeneration.advance()
            true
        }
    }

    /**
     * Final atomic pre-send eligibility gate for `ProtectionRemovedWorker`.
     *
     * Acquires [transitionMutex] FIRST, freshly reads durable pairing state and DataStore
     * `KEY_DEVICE_ID` / `KEY_ENROLLMENT_KEY` (never re-entering [transitionMutex] and never
     * substituting `deviceId` for a missing durable enrolment key), then enters
     * [TamperState.confirmProtectionRemovedPreSend] (`transitionMutex -> PROTECTION_REMOVED_LOCK`,
     * matching [savePairing] and [clearPairing]). Both locks release before HTTP transport.
     */
    suspend fun confirmProtectionRemovedPreSend(
        expected: com.familyshield.agent.security.PendingProtectionRemoved,
    ): com.familyshield.agent.security.PreSendGateDecision =
        transitionMutex.withLock {
            val decision = runCatching { classifyReadOnly(saveLockHeld = false) }.getOrNull()
            val prefsSnapshot = runCatching { store.data.first() }.getOrNull()
            val freshDeviceId = prefsSnapshot?.get(KEY_DEVICE_ID)?.takeIf { it.isNotBlank() }
            val durableEnrollmentKey = prefsSnapshot?.get(KEY_ENROLLMENT_KEY)?.takeIf { it.isNotBlank() }
            val freshState = decision?.state ?: PairingLifecycleState.TEMPORARILY_UNAVAILABLE
            TamperState.confirmProtectionRemovedPreSend(
                context = context,
                expected = expected,
                freshPairingState = freshState,
                freshDeviceId = freshDeviceId,
                freshEnrollmentKey = durableEnrollmentKey,
                hasDurableEnrollmentKey = durableEnrollmentKey != null,
            )
        }

    /** Clears pairing state (confirmed unlink / re-pair); rules/HMAC stay. */
    suspend fun clearPairing() {
        transitionMutex.withLock {
            // #1647 follow-up (osra-security#139): run idempotent enrolment cleanup BEFORE removing
            // the durable pairing identifiers (`KEY_DEVICE_ID` / `SECURE_DEVICE_TOKEN`) so an
            // interruption mid-cleanup leaves no orphaned enrolment state after credentials vanish.
            if (testAfterClearHook != null) {
                testAfterClearHook.invoke()
            } else {
                TamperState.clearGuardAttemptWindow(context)
                TamperState.clearProtectionRemovedForRepair(context)
                runCatching { com.familyshield.agent.security.ProtectionRemovedWorker.cancel(context) }
                com.familyshield.agent.enforcement.LockPeriodTracker.clear(context)
                com.familyshield.agent.commands.CommandCompletionStore.clear(context)
                com.familyshield.agent.enforcement.AttemptCounter.clear(context)
                com.familyshield.agent.setup.MiuiBackgroundPopupPolicy.clearParentConfirmation(context)
                // #1636: the parent's confirmation of Xiaomi's pages stays. The next pairing decides, see savePairing.
                com.familyshield.agent.update.ChildUpdateSchedule.onPairingCleared(context)
                pinAttempts.clear()
                com.familyshield.agent.security.SharedPrefsParentPinMarkerStore(context).clearCommitted()
                com.familyshield.agent.security.PriorPairingEvidenceStore.clearCommitted(context)
                com.familyshield.agent.security.AlertPairing.of(context).forgetCopy()
                com.familyshield.agent.setup.SetupCompletionStore.clear(context)
                com.familyshield.agent.setup.AppInfoSharing.clear(context)
                com.familyshield.agent.setup.ApproximateLocation.clear(context)
                com.familyshield.agent.setup.NotificationQuestion.clear(context)
                com.familyshield.agent.ui.request.AskParentActivity.clearPendingRequest(context)
                com.familyshield.agent.enforcement.TimeRequestNoticeStore.clear(context)
                com.familyshield.agent.vpn.VpnState.clearFilterLoss(context)
                com.familyshield.agent.recovery.ServiceRevivalScheduler.cancelAll(context)
            }
            secure.putStringCommitted(SECURE_DEVICE_TOKEN, null)
            secure.putString(KEY_UPDATE_TEST_DEVICE, null)
            changePairing { store.edit {
                it.remove(KEY_BASE_URL)
                it.remove(KEY_DEVICE_TOKEN)
                it.remove(KEY_DEVICE_ID)
                it.remove(KEY_ENROLLMENT_KEY)
                it.remove(KEY_CHILD_ID)
                it.remove(KEY_SCAN_SCOPE)
                it.remove(KEY_PAIRING_FORMAT)
                it.remove(KEY_PAIRING_SEAL)
                it.remove(KEY_PAIRING_TRANSITION_PENDING)
                it.remove(KEY_PAIRING_REQUIRED)
                // Issue #221: a re-pair is a new device identity, so the next grant report is a first
                // report rather than a change the expedited upload should skip.
                it.remove(KEY_REPORTED_LOCATION_GRANT)
                // Issue #475: the applied rules version belongs to the pairing that applied it.
                it.remove(KEY_APPLIED_RULES_VERSION)
                // Issue #225: after a re-pair the next accessibility/overlay check is a first observation again.
                it.remove(KEY_ACCESSIBILITY_WAS_ENABLED)
                it.remove(KEY_OVERLAY_WAS_GRANTED)
                // Issue #319: the enrolment is new, so the token has to be published to it again.
                it.remove(KEY_PUSH_TOKEN_UPLOADED)
                // Flip4, 11 Dec: the installed-app list belongs to the device record, so the next pairing uploads it again.
                it.remove(KEY_INSTALLED_APPS_HASH)
                it.remove(KEY_INSTALLED_APPS_REPORTED_AT)
                // #1636: the battery notice belongs to the enrolment; a new pairing starts with none shown.
                removeBatteryEpisode(it)
                // A new pairing starts protected: the end belonged to the old one.
                it.remove(KEY_PROTECTION_END)
                // #1729: sealed usage batches and sub-minute remainders belong to the enrolment.
                it.remove(KEY_PENDING_USAGE_BATCH)
                it.remove(KEY_USAGE_REMAINDER_MS)
                it.remove(KEY_USAGE_REMAINDER_DAY)
                it.remove(KEY_CONSENT_PERIOD)
                it.remove(KEY_PLAN_PAUSED)
                it.remove(KEY_PLAN_PAUSE_VERSION)
                // The next scan of new apps only takes note: apps from before this pairing are not its business.
                it.remove(stringPreferencesKey(KEY_INSTALL_SCAN_AT))
                it.remove(stringPreferencesKey(KEY_INSTALL_SCAN_SEQ))
                it.remove(stringPreferencesKey(KEY_INSTALL_SCAN_BOOT))
                it.remove(stringPreferencesKey(KEY_INSTALL_SCAN_PERIOD))
                it.remove(KEY_PAIRED_AT)
                // #1865: deferred same-day backfill deltas belong strictly to the enrolment.
                it.remove(KEY_DEFERRED_BACKFILL_DAY)
                it.remove(KEY_DEFERRED_BACKFILL)
                it.remove(KEY_DEFERRED_BACKFILL_PERIOD)
            } }
            baseUrlCache = null
            tokenCache = null
            deviceIdCache = null
            deviceIdLoaded = true
            childIdCache = null
            tokenLoaded = true // loaded, and known to be null
            tokenUnreadableAttemptMs = Long.MIN_VALUE
            inProcessVerifiedScope = null
            publishDecision(
                PairingClassifier.classify(
                    PairingSnapshot(initialized = true, settingsReadable = true, secureReadable = !secure.unreadable),
                ),
            )
            pairingGeneration.advance()
            com.familyshield.agent.commands.CommandCompletionStore.clear(context)
        }
    }

    /**
     * Synchronous snapshot of the stored base URL for interceptors.
     * // NOTE: blocking read once per process — interceptors cannot suspend.
     */
    fun baseUrlSync(): String? {
        if (!baseUrlLoaded) {
            synchronized(this) {
                if (!baseUrlLoaded) {
                    baseUrlCache = runBlocking { read(KEY_BASE_URL) }
                    baseUrlLoaded = true
                }
            }
        }
        return baseUrlCache
    }

    /** Returns the epoch-ms of the last install_request alert for [packageId], or null (Feature #8). */
    override suspend fun installAlertTimestamp(packageId: String): Long? =
        read(stringPreferencesKey(InstallAlertPolicy.throttleKey(packageId)))?.toLongOrNull()

    /** Records that an install_request alert was raised for [packageId] at [nowMs] (Feature #8). */
    override suspend fun recordInstallAlert(packageId: String, nowMs: Long) {
        store.edit { it[stringPreferencesKey(InstallAlertPolicy.throttleKey(packageId))] = nowMs.toString() }
    }

    /**
     * #1066 A: when the install change feed was last consumed, or null before the first scan. The null
     * is what makes the first run a seed rather than a page-full of alerts for apps already installed.
     */
    override suspend fun installScanAtMs(): Long? =
        read(stringPreferencesKey(KEY_INSTALL_SCAN_AT))?.toLongOrNull()

    /** #1066 A: the `PackageManager` change sequence consumed so far, or null before the first scan. */
    override suspend fun installScanSequence(): Long? =
        read(stringPreferencesKey(KEY_INSTALL_SCAN_SEQ))?.toLongOrNull()

    /**
     * #1066 A / #1638: the boot the persisted sequence belongs to, or null when unknown. The platform
     * counter resets on every boot, so the sequence is only meaningful next to this.
     */
    override suspend fun installScanBoot(): Int? =
        read(stringPreferencesKey(KEY_INSTALL_SCAN_BOOT))?.toIntOrNull()

    /**
     * #1066 A: records one consumed install-feed tick. The sequence is kept when the feed reported
     * none. A null [bootCount] clears the stored boot rather than leaving a stale one: an unknown
     * boot makes the next query start from 0, which is quiet thanks to the seed rule and never lossy.
     */
    override suspend fun installScanPeriod(): String? = read(stringPreferencesKey(KEY_INSTALL_SCAN_PERIOD))

    override suspend fun recordInstallScan(scanAtMs: Long, sequence: Long?, bootCount: Int?, period: String?) {
        store.edit { prefs ->
            if (period != null) prefs[stringPreferencesKey(KEY_INSTALL_SCAN_PERIOD)] = period
            prefs[stringPreferencesKey(KEY_INSTALL_SCAN_AT)] = scanAtMs.toString()
            if (sequence != null) prefs[stringPreferencesKey(KEY_INSTALL_SCAN_SEQ)] = sequence.toString()
            if (bootCount != null) {
                prefs[stringPreferencesKey(KEY_INSTALL_SCAN_BOOT)] = bootCount.toString()
            } else {
                prefs.remove(stringPreferencesKey(KEY_INSTALL_SCAN_BOOT))
            }
        }
    }

    /** #1357 (M6): when the newest location fix was uploaded, or null before the first one. */
    suspend fun lastLocationFixMs(): Long? =
        read(stringPreferencesKey(KEY_LAST_LOCATION_FIX_AT))?.toLongOrNull()

    /**
     * #1361: the same value for a non-suspend scheduling call site (`WorkScheduler` runs from
     * receivers). Follows the existing `consentPausedSync`/`consentPauseEpochSync` pattern.
     */
    fun lastLocationFixMsSync(): Long? =
        runBlocking { read(stringPreferencesKey(KEY_LAST_LOCATION_FIX_AT)) }?.toLongOrNull()

    /** #1357 (M6): records a successful location upload so the 4-hour fallback stays quiet. */
    suspend fun recordLocationFix(nowMs: Long) {
        store.edit { it[stringPreferencesKey(KEY_LAST_LOCATION_FIX_AT)] = nowMs.toString() }
    }

    /** Returns the epoch-ms of the last tamper/VPN alert of [type], or null (Features #19/#20). */
    suspend fun tamperAlertTimestamp(type: String): Long? =
        read(stringPreferencesKey(AlertThrottlePolicy.throttleKey(type)))?.toLongOrNull()

    /** Records that a tamper/VPN alert of [type] was raised at [nowMs] (Features #19/#20). */
    suspend fun recordTamperAlert(type: String, nowMs: Long) {
        store.edit { it[stringPreferencesKey(AlertThrottlePolicy.throttleKey(type))] = nowMs.toString() }
    }

    /** Persists today's usage counters snapshot, in milliseconds, across reboots (AND-02, #276). */
    suspend fun saveTodayUsage(date: String, json: String) {
        store.edit {
            it[KEY_TODAY_USAGE_DATE] = date
            it[KEY_TODAY_USAGE_JSON] = json
            it[KEY_TODAY_USAGE_UNIT] = USAGE_UNIT_MS
        }
    }

    /** Returns the date string for the persisted today-usage snapshot, or null. */
    suspend fun todayUsageDate(): String? = read(KEY_TODAY_USAGE_DATE)

    /** Returns the persisted today-usage snapshot JSON, or null. */
    suspend fun todayUsageJson(): String? = read(KEY_TODAY_USAGE_JSON)

    /**
     * Unit of the persisted today-usage snapshot, or null for one written before #276 (whole
     * minutes). Reading absent as ms would shrink a mid-day upgrade's count by 60×.
     */
    suspend fun todayUsageUnit(): String? = read(KEY_TODAY_USAGE_UNIT)

    /**
     * Per-package sub-minute remainder from the last telemetry window (#276), encoded
     * `pkg=ms;pkg=ms` like [usageStatsSnapshot]; empty before the first upload.
     */
    suspend fun usageRemainderMs(): Map<String, Long> {
        val raw = read(KEY_USAGE_REMAINDER_MS) ?: return emptyMap()
        return raw.split(';')
            .mapNotNull { entry ->
                val name = entry.substringBefore('=', "")
                val ms = entry.substringAfter('=', "").toLongOrNull()
                if (name.isEmpty() || ms == null) null else name to ms
            }
            .toMap()
    }

    /** Replaces the #276 remainder, written with the upload's watermark so a failed POST keeps it. */
    suspend fun setUsageRemainderMs(remainders: Map<String, Long>, remainderDay: String? = null) {
        store.edit {
            it[KEY_USAGE_REMAINDER_MS] = remainders.entries.joinToString(";") { (pkg, ms) -> "$pkg=$ms" }
            if (remainderDay != null) {
                it[KEY_USAGE_REMAINDER_DAY] = remainderDay
            } else {
                it.remove(KEY_USAGE_REMAINDER_DAY)
            }
        }
    }

    /** #1729: child local date (`YYYY-MM-DD`) that owns [usageRemainderMs], or null if legacy/unset. */
    suspend fun usageRemainderDay(): String? = read(KEY_USAGE_REMAINDER_DAY)

    /** #1729: persisted outgoing sealed telemetry batch waiting for a 2xx acknowledgement. */
    suspend fun pendingUsageBatchJson(): String? = read(KEY_PENDING_USAGE_BATCH)

    /** #1729: persists or clears the outgoing sealed telemetry batch before/after POST. */
    suspend fun setPendingUsageBatchJson(json: String?) {
        store.edit {
            if (json.isNullOrBlank()) it.remove(KEY_PENDING_USAGE_BATCH)
            else it[KEY_PENDING_USAGE_BATCH] = json
        }
    }

    /** ADR-0094: deletes the usage that waits outside the database: the sealed batch and the parts of a minute left over. */
    suspend fun forgetWaitingUsage() {
        store.edit {
            it.remove(KEY_PENDING_USAGE_BATCH)
            it.remove(KEY_USAGE_REMAINDER_MS)
            it.remove(KEY_USAGE_REMAINDER_DAY)
            it.remove(KEY_DEFERRED_BACKFILL_DAY)
            it.remove(KEY_DEFERRED_BACKFILL)
            it.remove(KEY_DEFERRED_BACKFILL_PERIOD)
        }
    }

    /** The day of what [deferredBackfillState] holds, whatever its settings period. In a pause the phone knows none. */
    suspend fun deferredBackfillDay(): String? = read(KEY_DEFERRED_BACKFILL_DAY)

    /**
     * #1865: deferred same-day per-app UsageStats backfill deltas waiting for today's event window. They go up in a
     * window of the present settings period, so those of an earlier one count as gone: consent was given anew since.
     */
    suspend fun deferredBackfillState(): Pair<String?, Map<String, Int>> {
        val day = read(KEY_DEFERRED_BACKFILL_DAY) ?: return null to emptyMap()
        if (read(KEY_DEFERRED_BACKFILL_PERIOD) != read(KEY_CONSENT_PERIOD)) return null to emptyMap()
        val raw = read(KEY_DEFERRED_BACKFILL) ?: return day to emptyMap()
        val parsed = raw.split(';')
            .mapNotNull { entry ->
                val name = entry.substringBefore('=', "")
                val mins = entry.substringAfter('=', "").toIntOrNull()
                if (name.isEmpty() || mins == null || mins <= 0) null else name to mins
            }
            .toMap()
        return day to parsed
    }

    /** #1865: stores or clears deferred same-day per-app backfill deltas (cleared on consent/unpair/day rollover). */
    suspend fun setDeferredBackfill(day: String?, perApp: Map<String, Int>) {
        val clean = perApp.filter { (pkg, mins) -> pkg.isNotBlank() && mins > 0 }
        store.edit {
            if (day.isNullOrBlank() || clean.isEmpty()) {
                it.remove(KEY_DEFERRED_BACKFILL_DAY)
                it.remove(KEY_DEFERRED_BACKFILL)
                it.remove(KEY_DEFERRED_BACKFILL_PERIOD)
            } else {
                val period = it[KEY_CONSENT_PERIOD]
                if (period == null) it.remove(KEY_DEFERRED_BACKFILL_PERIOD) else it[KEY_DEFERRED_BACKFILL_PERIOD] = period
                it[KEY_DEFERRED_BACKFILL_DAY] = day
                it[KEY_DEFERRED_BACKFILL] = clean.entries.joinToString(";") { (pkg, mins) -> "$pkg=$mins" }
            }
        }
    }

    /**
     * #1865 (#1881#7694013316): atomically persists the UsageStats snapshot, deferred same-day
     * backfill state, and newly sealed pending batch in ONE DataStore `store.edit` transaction so
     * an interruption mid-flush can never advance the snapshot or clear deferred backfill without
     * persisting the corresponding deferred/pending state.
     */
    suspend fun commitUsageBatchTransition(
        pendingBatchJson: String?,
        snapshotBucket: Long?,
        snapshotTotals: Map<String, Int>?,
        deferredDay: String?,
        deferredPerApp: Map<String, Int>?,
    ) {
        if (pendingBatchJson.isNullOrBlank() && snapshotBucket == null && deferredPerApp == null) return
        store.edit { prefs ->
            if (!pendingBatchJson.isNullOrBlank()) {
                prefs[KEY_PENDING_USAGE_BATCH] = pendingBatchJson
            }
            if (snapshotBucket != null && snapshotTotals != null) {
                val encodedSnapshot = snapshotTotals.entries.joinToString(";") { (pkg, mins) -> "$pkg=$mins" }
                prefs[KEY_USAGE_STATS_SNAPSHOT] = "$snapshotBucket|$encodedSnapshot"
            }
            if (deferredPerApp != null) {
                val clean = deferredPerApp.filter { (pkg, mins) -> pkg.isNotBlank() && mins > 0 }
                if (deferredDay.isNullOrBlank() || clean.isEmpty()) {
                    prefs.remove(KEY_DEFERRED_BACKFILL_DAY)
                    prefs.remove(KEY_DEFERRED_BACKFILL)
                    prefs.remove(KEY_DEFERRED_BACKFILL_PERIOD)
                } else {
                    val period = prefs[KEY_CONSENT_PERIOD]
                    if (period == null) prefs.remove(KEY_DEFERRED_BACKFILL_PERIOD) else prefs[KEY_DEFERRED_BACKFILL_PERIOD] = period
                    prefs[KEY_DEFERRED_BACKFILL_DAY] = deferredDay
                    prefs[KEY_DEFERRED_BACKFILL] = clean.entries.joinToString(";") { (pkg, mins) -> "$pkg=$mins" }
                }
            }
        }
    }

    /** Synchronous snapshot of verified S1 signing & upload eligibility. */
    @Deprecated("Use capability-specific helpers (isSignAndUploadAllowedSync / isManaged*Sync / mayCollectSync)")
    fun isPairedSync(): Boolean = isSignAndUploadAllowedSync()

    fun pairingGenerationSync(): String? = pairingGeneration.current()

    fun addPairingListener(listener: (childId: String?, deviceId: String?) -> Unit) {
        pairingGeneration.addListener { listener(childIdCache, deviceIdCache) }
    }

    /**
     * Persists the pause flag with the withdrawal counter and the re-grant time (issue #257 review), so
     * a restart keeps the same epoch and the comms restart point survives a reboot.
     */
    suspend fun saveConsentState(paused: Boolean, pauseEpoch: Long, resumedAtMs: Long) {
        store.edit {
            it[KEY_CONSENT_PAUSED] = if (paused) "1" else "0"
            it[KEY_CONSENT_PAUSE_EPOCH] = pauseEpoch.toString()
            it[KEY_CONSENT_RESUMED_AT] = resumedAtMs.toString()
        }
    }

    /** Epoch of observed withdrawals, for [ConsentState]'s in-memory copy. */
    fun consentPauseEpochSync(): Long = runBlocking { read(KEY_CONSENT_PAUSE_EPOCH) }?.toLongOrNull() ?: 0L

    /** When consent was last re-granted, for [ConsentState]'s in-memory copy. */
    fun consentResumedAtSync(): Long = runBlocking { read(KEY_CONSENT_RESUMED_AT) }?.toLongOrNull() ?: 0L

    /**
     * Issue #221 (D1 follow-up): the location grant the server was last told about. The expedited
     * upload sends a report only when this differs from the grant read now, so a resume or a
     * permission callback that changes nothing costs no request.
     */
    suspend fun reportedLocationGrant(): String? = read(KEY_REPORTED_LOCATION_GRANT)

    /** Records the grant a successful upload covered, so the same value is not re-sent. */
    suspend fun recordReportedLocationGrant(grant: String) {
        store.edit { it[KEY_REPORTED_LOCATION_GRANT] = grant }
    }

    /** ADR-0034 A2: the fingerprint of the capability report the server last accepted. */
    suspend fun reportedCapabilities(): String? = read(KEY_REPORTED_CAPABILITIES)

    /** Records the report a successful upload covered, so a resume with nothing changed costs no request. */
    suspend fun recordReportedCapabilities(fingerprint: String) {
        store.edit {
            it[KEY_REPORTED_CAPABILITIES] = fingerprint
            it[KEY_REPORTED_CAPABILITIES_AT] = System.currentTimeMillis()
        }
    }

    /** #1108: when the server last accepted a report, by this phone's clock. */
    suspend fun reportedCapabilitiesAtMs(): Long? = store.data.first()[KEY_REPORTED_CAPABILITIES_AT]

    /**
     * Issue #267 review: the **bucket** and the per-package UsageStats totals at the last backfill.
     *
     * Android rolls its `INTERVAL_DAILY` bucket at a time the device picks — measured at 20:07 on the
     * Flip4 — so a snapshot keyed by the calendar date re-sent up to four hours every morning. The key
     * is the bucket's own begin time, which is what makes "same bucket" mean the same thing Android does.
     *
     * Encoded as `bucketBegin|pkg=minutes;pkg=minutes` — package names contain no `|`, `;` or `=`, so no
     * escaping is needed and the whole thing stays one preference rather than a table for two numbers per
     * app. Returns `(null, empty)` on a device that has never backfilled.
     */
    suspend fun usageStatsSnapshot(): Pair<Long?, Map<String, Int>> {
        val raw = read(KEY_USAGE_STATS_SNAPSHOT) ?: return null to emptyMap()
        val bucket = raw.substringBefore('|').toLongOrNull()
        val totals = raw.substringAfter('|', "")
            .split(';')
            .mapNotNull { entry ->
                val name = entry.substringBefore('=', "")
                val minutes = entry.substringAfter('=', "").toIntOrNull()
                if (name.isEmpty() || minutes == null) null else name to minutes
            }
            .toMap()
        return bucket to totals
    }

    /** Records the snapshot a backfill covered, so the next upload sends only the increase. */
    suspend fun setUsageStatsSnapshot(bucketBegin: Long, totals: Map<String, Int>) {
        val encoded = totals.entries.joinToString(";") { "${it.key}=${it.value}" }
        store.edit { it[KEY_USAGE_STATS_SNAPSHOT] = "$bucketBegin|$encoded" }
    }

    /** #442: back to "never backfilled", so the next upload records a baseline and adds nothing. */
    suspend fun clearUsageStatsSnapshot() {
        store.edit { it.remove(KEY_USAGE_STATS_SNAPSHOT) }
    }

    /**
     * Issue #264 (F1): the future-dated texts already imported, so a row the clock ran ahead on is
     * uploaded once instead of on every harvest until its date arrives.
     *
     * Stored as separate preferences values separated by `\u0000` rather than a Room table: the set is
     * small (bounded by [CommsFutureSmsPolicy.MAX_TRACKED]), it is only read and written inside the
     * comms mutex, and a schema change for it would migrate a table that carries nothing else. The
     * entries are `date|id|addressDigest` — never the number itself.
     */
    suspend fun futureSmsSeen(): Set<String> =
        read(KEY_FUTURE_SMS_SEEN)
            ?.split('\u0000')
            ?.filter { it.isNotBlank() }
            ?.toSet()
            ?: emptySet()

    /** Replaces the future-dated-text set; [CommsFutureSmsPolicy] decides what it may contain. */
    suspend fun setFutureSmsSeen(entries: Set<String>) {
        store.edit { it[KEY_FUTURE_SMS_SEEN] = entries.joinToString("\u0000") }
    }

    /**
     * #1066 B: the packages whose first foreground use has already been seen — either because they
     * were installed at the pairing seed, or because their first-use alert was accepted.
     *
     * Same `\u0000`-separated representation as the future-SMS set: the list is bounded by the apps on
     * one phone, it is written from one place, and a Room table for it would migrate a schema to
     * carry a set of package ids that the inventory already knows about.
     */
    suspend fun firstUseSeen(): Set<String> =
        read(KEY_FIRST_USE_SEEN)
            ?.split('\u0000')
            ?.filter { it.isNotBlank() }
            ?.toSet()
            ?: emptySet()

    /** Adds one package to the seen set. Called only after its alert was accepted. */
    suspend fun addFirstUseSeen(packageId: String) {
        if (packageId.isBlank()) return
        val next = firstUseSeen() + packageId
        store.edit { it[KEY_FIRST_USE_SEEN] = next.joinToString("\u0000") }
    }

    /**
     * Whether the install inventory has been recorded as the first-use baseline. Until it is, nothing
     * alerts: the apps already on the phone are not the child's use of a new app.
     */
    suspend fun firstUseSeeded(): Boolean = read(KEY_FIRST_USE_SEEDED) == "true"

    /** Records the baseline in one write, so a crash cannot leave "seeded" without the packages. */
    suspend fun seedFirstUseSeen(packages: Set<String>) {
        store.edit {
            it[KEY_FIRST_USE_SEEN] = packages.joinToString("\u0000")
            it[KEY_FIRST_USE_SEEDED] = "true"
        }
    }

    /**
     * Issue #225: the last observation of whether the OSRA accessibility service was effectively
     * enabled, or null when it has never been observed. The tamper alert is raised only on a
     * recorded true -> false edge, so a fresh install that has not granted accessibility yet stays
     * silent.
     */
    suspend fun accessibilityWasEnabled(): Boolean? =
        read(KEY_ACCESSIBILITY_WAS_ENABLED)?.let { it == "1" }

    /** Records an accessibility observation (on or off) for the #225 transition rule. */
    suspend fun recordAccessibilityEnabled(enabled: Boolean) {
        store.edit { it[KEY_ACCESSIBILITY_WAS_ENABLED] = if (enabled) "1" else "0" }
    }

    /**
     * Issue #225: the last observation of whether the overlay permission was granted, or null when
     * it has never been observed. Same tri-state encoding as [accessibilityWasEnabled], and the
     * overlay alert is likewise raised only on a recorded true -> false edge.
     */
    suspend fun overlayWasGranted(): Boolean? =
        read(KEY_OVERLAY_WAS_GRANTED)?.let { it == "1" }

    /** Records an overlay-permission observation (granted or not) for the #225 transition rule. */
    suspend fun recordOverlayGranted(granted: Boolean) {
        store.edit { it[KEY_OVERLAY_WAS_GRANTED] = if (granted) "1" else "0" }
    }

    /** Last uploaded installed-apps fingerprint (roadmap 3.4), or null before the first report. */
    suspend fun installedAppsReportHash(): String? = read(KEY_INSTALLED_APPS_HASH)

    /** Epoch-ms of the last successful installed-apps upload, or null. */
    suspend fun installedAppsReportedAt(): Long? = read(KEY_INSTALLED_APPS_REPORTED_AT)?.toLongOrNull()

    /** Records a successful inventory upload so an unchanged list is not sent again for 24 h. */
    suspend fun saveInstalledAppsReport(hash: String, reportedAt: Long) {
        store.edit {
            it[KEY_INSTALLED_APPS_HASH] = hash
            it[KEY_INSTALLED_APPS_REPORTED_AT] = reportedAt.toString()
        }
    }

    /**
     * Issue #319: the latest FCM registration token this install received, or null before Firebase
     * mints one. Persisted because `onNewToken` also fires before pairing — a token that arrived
     * then used to be dropped (the old code uploaded only when a device id already existed), and the
     * child never got a second chance at it until FCM rotated the token.
     *
     * Plain DataStore, not [com.familyshield.agent.security.SecureStore]: a registration token
     * identifies a device to Firebase, it is not a credential this agent presents to our server, and
     * the server stores it in a plain column.
     */
    suspend fun pushToken(): String? = read(KEY_PUSH_TOKEN)

    /** Persists a token from `FirebaseMessagingService.onNewToken` (§1.5). */
    suspend fun savePushToken(token: String) {
        store.edit { it[KEY_PUSH_TOKEN] = token }
    }

    /**
     * The token the server last accepted, or null when none has been uploaded to this enrolment.
     * [com.familyshield.agent.push.PushTokenUploadPolicy] compares it with [pushToken] so the
     * 15-minute poll re-sends a token only when the two differ.
     */
    suspend fun uploadedPushToken(): String? = read(KEY_PUSH_TOKEN_UPLOADED)

    /** Records a token the server accepted, so the same one is not re-sent on every poll. */
    suspend fun recordUploadedPushToken(token: String) {
        store.edit { it[KEY_PUSH_TOKEN_UPLOADED] = token }
    }

    /** Synchronous cold-start read of the consent-pause flag (once per process). */
    fun consentPausedSync(): Boolean = runBlocking { read(KEY_CONSENT_PAUSED) } == "1"

    /** How protection ended, or null while it runs or is only paused. Read once per process by [ConsentState]. */
    fun protectionEndSync(): String? = runBlocking { read(KEY_PROTECTION_END) }

    /** Stores the end together with the pause, so a restart can never find one without the other. */
    suspend fun saveProtectionEnd(kind: String) {
        store.edit {
            it[KEY_PROTECTION_END] = kind
            it[KEY_CONSENT_PAUSED] = "1"
        }
    }

    suspend fun clearProtectionEnd() {
        store.edit { it.remove(KEY_PROTECTION_END) }
    }

    /**
     * #1289: true when device admin was granted by the setup flow of *this* install and pairing has not
     * completed yet. `WipeDetector` reads it so a first install at the pairing screen is not mistaken for a
     * `pm clear`; the marker lives in app data, so a real wipe erases it and is still flagged. Suspends.
     */
    suspend fun setupAdminGranted(): Boolean = store.data.first()[KEY_SETUP_ADMIN_GRANTED] ?: false

    /** Synchronous read for `PairingActivity`'s claim/notice paths, which are not suspend functions. */
    fun setupAdminGrantedSync(): Boolean = runBlocking { setupAdminGranted() }

    /** #1289: records that the setup flow's admin step completed on this install. */
    suspend fun markSetupAdminGranted() {
        store.edit { it[KEY_SETUP_ADMIN_GRANTED] = true }
    }

    /**
     * #1289 (Hydrogen's #1473 review): the ActivityResult callback must have the marker committed before the very
     * next read — `onPermissionOrActionReturned()` and the `onResume()` that follows it both reach
     * `dataClearedDetected()` → [setupAdminGrantedSync]. A launched write lets those read `false` and show the
     * false "data was cleared" banner this fix exists to remove. Same `runBlocking` idiom as [setupAdminGrantedSync].
     */
    fun markSetupAdminGrantedSync() {
        runBlocking { markSetupAdminGranted() }
    }

    /**
     * Issue #1636: whether Android has ever reported `true` for the battery exemption on this install.
     *
     * The only durable evidence that the exemption existed. On MIUI a parent-completed battery step is defined
     * as `isIgnoringBatteryOptimizations == false`, so the current read alone cannot tell a family who never
     * granted it from one whose grant PowerKeeper removed on the last update.
     */
    suspend fun batteryExemptObserved(): Boolean =
        store.data.first()[KEY_BATTERY_EXEMPT_OBSERVED] ?: false

    /** Records a positive Android observation; see [batteryExemptObserved]. */
    suspend fun setBatteryExemptObserved() {
        store.edit { it[KEY_BATTERY_EXEMPT_OBSERVED] = true }
    }

    /**
     * Whether the loss of that observation has already been **logged** since it was last held.
     *
     * Named for what the diagnostic cut actually does — it logs, it does not notify. A future notice needs its own
     * durable pending event keyed to the drop episode, not this flag (Codex, #1636, upgrade case).
     */
    suspend fun batteryDropLogged(): Boolean =
        store.data.first()[KEY_BATTERY_DROP_LOGGED] ?: false

    /** Marks the drop logged, so the second of the two events cannot log it again (Codex, #1636, case B). */
    suspend fun setBatteryDropLogged() {
        store.edit { it[KEY_BATTERY_DROP_LOGGED] = true }
    }

    /** Clears the suppression once Android reports the exemption again, so a later drop is a new drop. */
    suspend fun clearBatteryDropLogged() {
        store.edit { it[KEY_BATTERY_DROP_LOGGED] = false }
    }

    /**
     * Issue #1636: the "battery not held" episode in progress, in one read.
     *
     * Its own facts, not [batteryDropLogged]: a phone that ran the diagnostic-only build (#1639) may already carry
     * `battery_drop_logged = true` for a drop that is still going on, and it must still get its one notice
     * (Codex, #1636, upgrade case). Belongs to the enrolment, so both pairing edits clear it.
     */
    suspend fun batteryEpisode(): com.familyshield.agent.setup.BatteryEpisode {
        val prefs = store.data.first()
        return com.familyshield.agent.setup.BatteryEpisode(
            noticeShown = prefs[KEY_BATTERY_DROP_NOTICE_SHOWN] ?: false,
            startedAtMs = prefs[KEY_BATTERY_EPISODE_STARTED_AT],
            alertDelivered = prefs[KEY_BATTERY_ALERT_DELIVERED] ?: false,
        )
    }

    /** One write, before the notice is posted, so a crash cannot show it twice or lose the alert's key. */
    suspend fun saveBatteryEpisode(startedAtMs: Long, alertDelivered: Boolean) {
        store.edit {
            it[KEY_BATTERY_DROP_NOTICE_SHOWN] = true
            it[KEY_BATTERY_EPISODE_STARTED_AT] = startedAtMs
            it[KEY_BATTERY_ALERT_DELIVERED] = alertDelivered
        }
    }

    /** The server accepted the alert for this episode. A late delivery for an earlier episode changes nothing. */
    suspend fun markBatteryAlertDelivered(startedAtMs: Long) {
        store.edit {
            if (it[KEY_BATTERY_EPISODE_STARTED_AT] == startedAtMs) it[KEY_BATTERY_ALERT_DELIVERED] = true
        }
    }

    /** Cleared once Android reports the exemption again, so the next drop is a new notice and a new alert. */
    suspend fun clearBatteryEpisode() {
        store.edit { removeBatteryEpisode(it) }
    }

    private fun removeBatteryEpisode(prefs: androidx.datastore.preferences.core.MutablePreferences) {
        prefs.remove(KEY_BATTERY_DROP_NOTICE_SHOWN)
        prefs.remove(KEY_BATTERY_EPISODE_STARTED_AT)
        prefs.remove(KEY_BATTERY_ALERT_DELIVERED)
    }

    private suspend fun read(key: Preferences.Key<String>): String? = store.data.first()[key]

    companion object {
        /** Unit written by `saveTodayUsage` since #276; a snapshot without it holds whole minutes. */
        const val USAGE_UNIT_MS: String = "ms"

        private val KEY_DEVICE_ID = stringPreferencesKey("device_id")
        /** Issue #1636: the two facts the battery-exemption watch needs to outlive a process restart. */
        private val KEY_BATTERY_EXEMPT_OBSERVED = booleanPreferencesKey("battery_exempt_observed")
        private val KEY_BATTERY_DROP_LOGGED = booleanPreferencesKey("battery_drop_logged")
        private val KEY_BATTERY_DROP_NOTICE_SHOWN = booleanPreferencesKey("battery_drop_notice_shown")
        private val KEY_BATTERY_EPISODE_STARTED_AT = longPreferencesKey("battery_episode_started_at")
        private val KEY_BATTERY_ALERT_DELIVERED = booleanPreferencesKey("battery_alert_delivered")
        private val KEY_ENROLLMENT_KEY = stringPreferencesKey("enrollment_key")
        private val KEY_CHILD_ID = stringPreferencesKey("child_id")
        private val KEY_SCAN_SCOPE = stringPreferencesKey("scan_scope")
        private val KEY_PAIRING_FORMAT = stringPreferencesKey("pairing_format")
        private val KEY_PAIRING_SEAL = stringPreferencesKey("pairing_seal")
        private val KEY_PAIRING_TRANSITION_PENDING = stringPreferencesKey("pairing_transition_pending")
        private val KEY_PAIRING_REQUIRED = booleanPreferencesKey("pairing_required")
        private val KEY_DEVICE_TOKEN = stringPreferencesKey("device_token")
        private val KEY_HMAC_SECRET = stringPreferencesKey("hmac_secret")
        private const val SECURE_DEVICE_TOKEN = SecureStore.KEY_DEVICE_TOKEN
        private const val SECURE_HMAC_SECRET = "hmac_secret"
        private val KEY_RULES_JSON = stringPreferencesKey("rules_json")
        private val KEY_APPLIED_RULES_VERSION = stringPreferencesKey("applied_rules_version")
        private val KEY_UNLINK_PENDING = booleanPreferencesKey("unlink_pending")
        private val KEY_REMOVAL_STATE = stringPreferencesKey("removal_state")
        private const val REMOVAL_NOTICE_SHOWN = "notice_shown"
        private const val REMOVAL_FINISHED = "finished"

        /** #1289: device admin was granted by this install's setup flow (erased by `pm clear`, like every key here). */
        private val KEY_SETUP_ADMIN_GRANTED = booleanPreferencesKey("setup_admin_granted")

        /** Issue #1162: when the first `device_revoked` answer arrived, cleared once it is used or disproved. */
        private val KEY_FIRST_REVOKED_AT = longPreferencesKey("first_revoked_at")
        /** #1357 (M6): when the newest location fix was uploaded, epoch ms. */
        private const val KEY_LAST_LOCATION_FIX_AT = "location_last_fix_at"
        private const val KEY_INSTALL_SCAN_AT = "install_scan_at" // #1066 A
        private const val KEY_INSTALL_SCAN_SEQ = "install_scan_seq" // #1066 A
        private const val KEY_INSTALL_SCAN_PERIOD = "install_scan_period"
        private const val KEY_INSTALL_SCAN_BOOT = "install_scan_boot" // #1066 A / #1638
        private val KEY_BLOCKLIST_JSON = stringPreferencesKey("blocklist_json")
        private val KEY_BLOCKLIST_DOMAINS_JSON = stringPreferencesKey("blocklist_domains_json")
        private val KEY_BLOCKLIST_PATHS_JSON = stringPreferencesKey("blocklist_paths_json")
        private val KEY_HELPLINE_DOMAINS_JSON = stringPreferencesKey("helpline_domains_json")
        private val KEY_HELPLINE_PATHS_JSON = stringPreferencesKey("helpline_paths_json")
        private val KEY_BASE_URL = stringPreferencesKey("base_url")
        private val KEY_TODAY_USAGE_DATE = stringPreferencesKey("today_usage_date")
        private val KEY_TODAY_USAGE_JSON = stringPreferencesKey("today_usage_json")
        // Issue #276: the snapshot switched from whole minutes to milliseconds.
        private val KEY_TODAY_USAGE_UNIT = stringPreferencesKey("today_usage_unit")
        // Issue #276: each package's sub-minute remainder, carried into the next telemetry window.
        private val KEY_USAGE_REMAINDER_MS = stringPreferencesKey("usage_remainder_ms")
        // #1729: child local date owning KEY_USAGE_REMAINDER_MS so carry resets at local midnight.
        private val KEY_USAGE_REMAINDER_DAY = stringPreferencesKey("usage_remainder_day")
        // #1729: persisted outgoing sealed telemetry batch replayed verbatim until 2xx.
        private val KEY_CONSENT_PERIOD = stringPreferencesKey("consent_period")
        private val KEY_PLAN_PAUSED = stringPreferencesKey("plan_paused")
        private val KEY_PLAN_PAUSE_VERSION = stringPreferencesKey("plan_pause_version")
        private val KEY_PAIRED_AT = stringPreferencesKey("paired_at")
        private val KEY_PENDING_USAGE_BATCH = stringPreferencesKey("pending_usage_batch")
        // #1865: deferred same-day UsageStats per-app backfill waiting for an eligible event window.
        private val KEY_DEFERRED_BACKFILL_DAY = stringPreferencesKey("deferred_backfill_day")
        private val KEY_DEFERRED_BACKFILL = stringPreferencesKey("deferred_backfill")
        private val KEY_DEFERRED_BACKFILL_PERIOD = stringPreferencesKey("deferred_backfill_period")
        private val KEY_CONSENT_PAUSED = stringPreferencesKey("consent_paused")
        private val KEY_PROTECTION_END = stringPreferencesKey("protection_end")
        // Issue #257 review: observed-withdrawal counter and the re-grant time, so the comms
        // watermark restart does not depend on a harvest happening to run at the right moment.
        private val KEY_CONSENT_PAUSE_EPOCH = stringPreferencesKey("consent_pause_epoch")
        private val KEY_CONSENT_RESUMED_AT = stringPreferencesKey("consent_resumed_at")
        // Issue #221: the location grant the server was last told about (change detection).
        private val KEY_REPORTED_LOCATION_GRANT = stringPreferencesKey("reported_location_grant")

        /** ADR-0034 A2: what the last accepted capability report looked like, so a no-op resume is free. */
        private val KEY_REPORTED_CAPABILITIES = stringPreferencesKey("reported_capabilities")
        private val KEY_REPORTED_CAPABILITIES_AT = longPreferencesKey("reported_capabilities_at")
        // Karim 23 Nov: the applied rules version the server was last told about (change detection).
        private val KEY_REPORTED_APPLIED_RULES_VERSION = stringPreferencesKey("reported_applied_rules_version")
        // Issue #267: the bucket and per-package UsageStats totals the last backfill covered.
        private val KEY_USAGE_STATS_SNAPSHOT = stringPreferencesKey("usage_stats_snapshot")
        // Issue #225: the recorded "was enabled" state for the accessibility-off transition rule.
        private val KEY_ACCESSIBILITY_WAS_ENABLED = stringPreferencesKey("accessibility_was_enabled")
        // Issue #225: the recorded "was granted" state for the overlay-revoked transition rule.
        private val KEY_OVERLAY_WAS_GRANTED = stringPreferencesKey("overlay_was_granted")
        // Roadmap 3.4: change detection for the installed-app inventory upload.
        private val KEY_INSTALLED_APPS_HASH = stringPreferencesKey("installed_apps_hash")
        private val KEY_INSTALLED_APPS_REPORTED_AT = stringPreferencesKey("installed_apps_reported_at")
        // Issue #264 (F1): future-dated texts already imported (`\u0000`-separated `date|id|digest`).
        private val KEY_FUTURE_SMS_SEEN = stringPreferencesKey("comms_sms_future_seen")
        private val KEY_FIRST_USE_SEEN = stringPreferencesKey("app_first_use_seen") // #1066 B
        private val KEY_FIRST_USE_SEEDED = stringPreferencesKey("app_first_use_seeded") // #1066 B
        // Issue #319: the FCM registration token this install received, and the one the server last took.
        private val KEY_PUSH_TOKEN = stringPreferencesKey("push_token")
        private val KEY_PUSH_TOKEN_UPLOADED = stringPreferencesKey("push_token_uploaded")
    }
}
