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
import com.familyshield.agent.security.TamperState
import com.familyshield.agent.security.SecureStore.Companion.KEY_UPDATE_TEST_DEVICE
import com.familyshield.agent.telemetry.AppliedRulesReportPolicy
import dagger.hilt.android.qualifiers.ApplicationContext
import javax.inject.Inject
import javax.inject.Singleton
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.runBlocking

private val Context.familyShieldDataStore: DataStore<Preferences> by preferencesDataStore(
    name = "familyshield_settings",
)

/**
 * Typed access to the agent's DataStore-backed identity/settings. OkHttp interceptors read the
 * synchronous cached snapshots ([deviceTokenSync], [hmacSecretSync]) because they cannot suspend.
 */
@Singleton
class AgentSettings @Inject constructor(
    @ApplicationContext private val context: Context,
    private val secure: com.familyshield.agent.security.SecureStore,
    /** osra-security#24: the wrong-PIN count, cleared with the pairing that owned it (#792, Antigravity B2). */
    private val pinAttempts: com.familyshield.agent.security.PinAttemptStore,
) : com.familyshield.agent.data.InstallAlertState {
    private val store = context.familyShieldDataStore

    /**
     * The secure pairing writes, with the store bound in. Every write is verified by reading it back before this
     * class touches plaintext DataStore or its in-memory caches (osra-security#8 F2 follow-up).
     */
    private val secureWriter = com.familyshield.agent.security.SecureStoreWriter(
        unreadable = { secure.unreadable },
        putString = { key, value -> secure.putString(key, value) },
        getString = { key -> secure.getString(key) },
    )

    private val pairingGeneration = PairingGeneration()
    @Volatile private var deviceIdCache: String? = null
    @Volatile private var deviceIdLoaded: Boolean = false
    @Volatile private var enrollmentKeyCache: String? = null
    @Volatile private var enrollmentKeyLoaded: Boolean = false
    @Volatile private var scanScopeCache: String? = null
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
     * the same enrolment. Falls back to [deviceId] only for already-paired upgrades before their
     * next [savePairing], and returns null when unpaired.
     */
    suspend fun enrollmentKey(): String? {
        if (!isPaired()) return null
        val key = read(KEY_ENROLLMENT_KEY)?.takeIf { it.isNotBlank() }
            ?: deviceId()?.takeIf { it.isNotBlank() }
        enrollmentKeyCache = key
        enrollmentKeyLoaded = true
        return key
    }

    /** Synchronous snapshot of [enrollmentKey] for broadcast receivers. */
    fun enrollmentKeySync(): String? {
        if (!isPairedSync()) return null
        if (!enrollmentKeyLoaded) {
            synchronized(this) {
                if (!enrollmentKeyLoaded) {
                    enrollmentKeyCache = runBlocking { read(KEY_ENROLLMENT_KEY)?.takeIf { it.isNotBlank() } }
                        ?: deviceIdSync()?.takeIf { it.isNotBlank() }
                    enrollmentKeyLoaded = true
                }
            }
        }
        return enrollmentKeyCache ?: deviceIdSync()?.takeIf { it.isNotBlank() }
    }

    /** Returns the enrolled child id, or null when not yet provisioned. */
    override suspend fun childId(): String? = read(KEY_CHILD_ID).also { childIdCache = it }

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
        unlinkPendingCache = pending
        unlinkPendingLoaded = true
        store.edit { it[KEY_UNLINK_PENDING] = pending }
    }

    /** True when an unlink was started and not finished; see [setUnlinkPending]. */
    suspend fun unlinkPending(): Boolean = (store.data.first()[KEY_UNLINK_PENDING] ?: false).also {
        unlinkPendingCache = it
        unlinkPendingLoaded = true
    }

    /** Synchronous snapshot of durable unlink-pending state for service teardown and recovery gates. */
    fun unlinkPendingSync(): Boolean {
        if (!unlinkPendingLoaded) {
            synchronized(this) {
                if (!unlinkPendingLoaded) {
                    unlinkPendingCache = runBlocking { store.data.first()[KEY_UNLINK_PENDING] ?: false }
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

    /** True when a device JWT is stored (paired). */
    suspend fun isPaired(): Boolean = deviceToken() != null

    /** True when the encrypted store could not be opened at all (fail-closed); the pairing claim flags this. */
    fun secureStoreUnreadable(): Boolean = secure.unreadable

    /**
     * Persists the pairing result (§14.2) and refreshes the interceptor caches. Returns false — and writes nothing,
     * cache or DataStore — when the encrypted store is unreadable or the write does not read back, so a broken store
     * can never report the phone paired in memory.
     */
    suspend fun savePairing(baseUrl: String, deviceJwt: String, deviceId: String, childId: String, hmacSecret: String? = null): Boolean {
        secure.reopenIfUnreadable()
        if (!secureWriter.writePairing(SECURE_DEVICE_TOKEN, deviceJwt, SECURE_HMAC_SECRET, hmacSecret)) return false
        secure.putString(KEY_UPDATE_TEST_DEVICE, null)
        // osra-security#80: a fresh pairing saved on this build is never an upgrade from an earlier build.
        com.familyshield.agent.setup.SetupCompletionStore.markUpgradeMigrated(context)
        val enrollmentKey = java.util.UUID.randomUUID().toString()
        val scanScope = java.util.UUID.randomUUID().toString()
        store.edit {
            it[KEY_BASE_URL] = baseUrl
            it.remove(KEY_DEVICE_TOKEN)
            it[KEY_DEVICE_ID] = deviceId
            it[KEY_ENROLLMENT_KEY] = enrollmentKey
            it[KEY_SCAN_SCOPE] = scanScope
            it[KEY_CHILD_ID] = childId
            if (hmacSecret != null) it.remove(KEY_HMAC_SECRET)
            // Flip4, 11 Dec: the server keeps the installed-app list per device record, and a re-pair makes a new
            // record with no list. Left behind, the old fingerprint made the phone skip the upload for up to 24 h,
            // so the parent's Social section showed all 14 monitored apps as "not on the phone".
            it.remove(KEY_INSTALLED_APPS_HASH)
            it.remove(KEY_INSTALLED_APPS_REPORTED_AT)
            // #1636: the battery notice belongs to the enrolment; a new pairing starts with none shown.
            it.remove(KEY_BATTERY_DROP_NOTICE_SHOWN)
            // A new pairing starts protected: the end belonged to the old one.
            it.remove(KEY_PROTECTION_END)
            // #1729: sealed usage batches and sub-minute remainders belong to the enrolment.
            it.remove(KEY_PENDING_USAGE_BATCH)
            it.remove(KEY_USAGE_REMAINDER_MS)
            it.remove(KEY_USAGE_REMAINDER_DAY)
        }
        TamperState.clearProtectionRemovedForRepair(context)
        runCatching { com.familyshield.agent.security.ProtectionRemovedWorker.cancel(context) }
        runCatching { com.familyshield.agent.social.ScanFlushWorker.cancelRetry(context) }
        baseUrlCache = baseUrl
        tokenCache = deviceJwt
        deviceIdCache = deviceId
        deviceIdLoaded = true
        enrollmentKeyCache = enrollmentKey
        enrollmentKeyLoaded = true
        scanScopeCache = scanScope
        childIdCache = childId
        if (hmacSecret != null) hmacCache.setKnown(hmacSecret, authoritativeNull = false)
        baseUrlLoaded = true
        tokenLoaded = true
        tokenUnreadableAttemptMs = Long.MIN_VALUE
        pairingGeneration.advance()
        return true
    }

    /** Clears pairing state (re-pair); rules/HMAC stay. */
    suspend fun clearPairing() {
        // #1647 follow-up (osra-security#139): run idempotent enrolment cleanup BEFORE removing
        // the durable pairing identifiers (`KEY_DEVICE_ID` / `SECURE_DEVICE_TOKEN`) so an
        // interruption mid-cleanup leaves no orphaned enrolment state after credentials vanish.
        // Issue #227: a re-pair is a new device enrolment; its first guard attempt opens a new window.
        TamperState.clearGuardAttemptWindow(context)
        // #1419 / osra-security#112: pending protection-removed notices belong strictly to the
        // enrolment that authorized them; clear persisted queue and cancel queued work on unpair/re-pair.
        TamperState.clearProtectionRemovedForRepair(context)
        runCatching { com.familyshield.agent.security.ProtectionRemovedWorker.cancel(context) }
        runCatching { com.familyshield.agent.social.ScanFlushWorker.cancelRetry(context) }
        // S2 (osra-security#39): the open lock period and the day's blocked-attempt counts belong to the
        // enrolment. Left behind, the next child's first lock reports the previous child's period and the
        // next blocked app reports their count — across enrolments, possibly across families.
        com.familyshield.agent.enforcement.LockPeriodTracker.clear(context)
        com.familyshield.agent.enforcement.AttemptCounter.clear(context)
        com.familyshield.agent.setup.MiuiBackgroundPopupPolicy.clearParentConfirmation(context)
        com.familyshield.agent.setup.MiuiAutostartPolicy.clearParentConfirmation(context)
        com.familyshield.agent.update.ChildUpdateSchedule.onPairingCleared(context)
        // osra-security#24 / #792 (Antigravity B2): and a new enrolment inherits no wrong-PIN debt. Left
        // behind, eight tries from the previous PIN would refuse the new one during the old window and lock
        // for an hour on the first typo afterwards.
        pinAttempts.clear()
        com.familyshield.agent.setup.SetupCompletionStore.clear(context)
        com.familyshield.agent.ui.request.AskParentActivity.clearPendingRequest(context)
        com.familyshield.agent.enforcement.TimeRequestNoticeStore.clear(context)
        com.familyshield.agent.vpn.VpnState.clearFilterLoss(context)
        com.familyshield.agent.recovery.ServiceRevivalScheduler.cancelAll(context)
        secure.putString(SECURE_DEVICE_TOKEN, null)
        secure.putString(KEY_UPDATE_TEST_DEVICE, null)
        store.edit {
            it.remove(KEY_BASE_URL)
            it.remove(KEY_DEVICE_TOKEN)
            it.remove(KEY_DEVICE_ID)
            it.remove(KEY_ENROLLMENT_KEY)
            it.remove(KEY_CHILD_ID)
            // Issue #221: a re-pair is a new device identity, so the next grant report is a first
            // report rather than a change the expedited upload should skip.
            it.remove(KEY_REPORTED_LOCATION_GRANT)
            // Issue #475: the applied rules version belongs to the pairing that applied it. Left behind, a
            // phone re-paired to another child would report the previous child's number, and the server
            // stores any version not above the one it issued — so the parent would see "not received yet"
            // for a change this phone never had (#500 review).
            it.remove(KEY_APPLIED_RULES_VERSION)
            // Issue #225: after a re-pair the next accessibility/overlay check is a first observation again.
            it.remove(KEY_ACCESSIBILITY_WAS_ENABLED)
            it.remove(KEY_OVERLAY_WAS_GRANTED)
            // Issue #319: the enrolment is new, so the token has to be published to it again. The token
            // itself is kept — an FCM registration token belongs to the install, not to the pairing.
            it.remove(KEY_PUSH_TOKEN_UPLOADED)
            // Flip4, 11 Dec: the installed-app list belongs to the device record, so the next pairing uploads it again.
            it.remove(KEY_INSTALLED_APPS_HASH)
            it.remove(KEY_INSTALLED_APPS_REPORTED_AT)
            // #1636: the battery notice belongs to the enrolment; a new pairing starts with none shown.
            it.remove(KEY_BATTERY_DROP_NOTICE_SHOWN)
            // A new pairing starts protected: the end belonged to the old one.
            it.remove(KEY_PROTECTION_END)
            // #1729: sealed usage batches and sub-minute remainders belong to the enrolment.
            it.remove(KEY_PENDING_USAGE_BATCH)
            it.remove(KEY_USAGE_REMAINDER_MS)
            it.remove(KEY_USAGE_REMAINDER_DAY)
            // Remove the local scan scope so any queued rows from this pairing fail closed and purge.
            it.remove(KEY_SCAN_SCOPE)
        }
        baseUrlCache = null
        tokenCache = null
        deviceIdCache = null
        deviceIdLoaded = true
        enrollmentKeyCache = null
        enrollmentKeyLoaded = true
        scanScopeCache = null
        childIdCache = null
        tokenLoaded = true // loaded, and known to be null
        tokenUnreadableAttemptMs = Long.MIN_VALUE
        pairingGeneration.advance()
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
    override suspend fun recordInstallScan(scanAtMs: Long, sequence: Long?, bootCount: Int?) {
        store.edit { prefs ->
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

    /** Synchronous snapshot of pairing status (device token present). */
    fun isPairedSync(): Boolean = !deviceTokenSync().isNullOrBlank()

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

    /** Non-blocking snapshot of the local opaque scan scope, or null before first load / while unpaired. */
    fun scanScopeSync(): String? = scanScopeCache

    /**
     * Three-way result for reading the local opaque scan scope (`KEY_SCAN_SCOPE`), strictly separate
     * from [enrollmentKey] (never returns or copies a raw `deviceId`, never logged or sent on wire).
     * Only [Unpaired] authorizes full queue purge; [ReadFailed] sends nothing and deletes nothing.
     */
    sealed interface ScanScopeRead {
        data class Value(val scope: String) : ScanScopeRead
        data object Unpaired : ScanScopeRead
        data object ReadFailed : ScanScopeRead
    }

    /**
     * Two-way result for reading the persisted consent state from DataStore so scan dispatch can
     * verify durable pause flag and epoch agreement against in-memory [ConsentState].
     */
    sealed interface PersistedConsentRead {
        data class Value(val paused: Boolean, val pauseEpoch: Long) : PersistedConsentRead
        data object ReadFailed : PersistedConsentRead
    }

    /**
     * Reads the local opaque scan scope (`KEY_SCAN_SCOPE`), lazily minting one via an atomic
     * compare-and-set inside a single DataStore `edit {}` block for legacy paired installs that
     * predate `KEY_SCAN_SCOPE`. Verifies readback before returning [ScanScopeRead.Value].
     */
    suspend fun readScanScope(): ScanScopeRead {
        val snapshot = try {
            store.data.first()
        } catch (e: kotlinx.coroutines.CancellationException) {
            throw e
        } catch (_: Throwable) {
            return ScanScopeRead.ReadFailed
        }
        val expectedDeviceId = snapshot[KEY_DEVICE_ID]?.takeIf { it.isNotBlank() }
        val expectedChildId = snapshot[KEY_CHILD_ID]?.takeIf { it.isNotBlank() }
        if (expectedDeviceId == null || expectedChildId == null) {
            scanScopeCache = null
            return ScanScopeRead.Unpaired
        }
        val existing = snapshot[KEY_SCAN_SCOPE]?.takeIf { it.isNotBlank() }
        if (existing != null) {
            scanScopeCache = existing
            return ScanScopeRead.Value(existing)
        }
        // Legacy paired install with no KEY_SCAN_SCOPE yet: require an active device token, then
        // compare-and-set inside one DataStore edit confirming the same pairing and absent key.
        val paired = try {
            isPaired()
        } catch (e: kotlinx.coroutines.CancellationException) {
            throw e
        } catch (_: Throwable) {
            return ScanScopeRead.ReadFailed
        }
        if (!paired) {
            if (secure.unreadable) return ScanScopeRead.ReadFailed
            scanScopeCache = null
            return ScanScopeRead.Unpaired
        }
        val expectedEnrollmentKey = snapshot[KEY_ENROLLMENT_KEY]?.takeIf { it.isNotBlank() }
        val candidate = java.util.UUID.randomUUID().toString()
        var casApplied = false
        try {
            store.edit { editPrefs ->
                val result = applyLegacyScanScopeCas(
                    currentDeviceId = editPrefs[KEY_DEVICE_ID]?.takeIf { it.isNotBlank() },
                    currentChildId = editPrefs[KEY_CHILD_ID]?.takeIf { it.isNotBlank() },
                    currentEnrollmentKey = editPrefs[KEY_ENROLLMENT_KEY]?.takeIf { it.isNotBlank() },
                    currentScanScope = editPrefs[KEY_SCAN_SCOPE]?.takeIf { it.isNotBlank() },
                    expectedDeviceId = expectedDeviceId,
                    expectedChildId = expectedChildId,
                    expectedEnrollmentKey = expectedEnrollmentKey,
                    candidateScope = candidate,
                )
                if (result != null) {
                    editPrefs[KEY_SCAN_SCOPE] = result
                    casApplied = true
                }
            }
        } catch (e: kotlinx.coroutines.CancellationException) {
            throw e
        } catch (_: Throwable) {
            return ScanScopeRead.ReadFailed
        }
        if (!casApplied) return ScanScopeRead.ReadFailed
        val readback = try {
            store.data.first()
        } catch (e: kotlinx.coroutines.CancellationException) {
            throw e
        } catch (_: Throwable) {
            return ScanScopeRead.ReadFailed
        }
        val samePairing = readback[KEY_DEVICE_ID] == expectedDeviceId &&
            readback[KEY_CHILD_ID] == expectedChildId &&
            readback[KEY_ENROLLMENT_KEY]?.takeIf { it.isNotBlank() } == expectedEnrollmentKey
        val persisted = readback[KEY_SCAN_SCOPE]?.takeIf { it.isNotBlank() }
        if (!samePairing || persisted != candidate) return ScanScopeRead.ReadFailed
        scanScopeCache = persisted
        return ScanScopeRead.Value(persisted)
    }

    /** Reads the persisted consent pause flag and epoch from DataStore without falling back on error. */
    suspend fun readPersistedConsent(): PersistedConsentRead {
        val prefs = try {
            store.data.first()
        } catch (e: kotlinx.coroutines.CancellationException) {
            throw e
        } catch (_: Throwable) {
            return PersistedConsentRead.ReadFailed
        }
        val pausedRaw = prefs[KEY_CONSENT_PAUSED]
        val paused = when (pausedRaw) {
            null, "0" -> false
            "1" -> true
            else -> return PersistedConsentRead.ReadFailed
        }
        val epochRaw = prefs[KEY_CONSENT_PAUSE_EPOCH]
        val epoch = if (epochRaw == null) {
            0L
        } else {
            epochRaw.toLongOrNull() ?: return PersistedConsentRead.ReadFailed
        }
        return PersistedConsentRead.Value(paused = paused, pauseEpoch = epoch)
    }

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
        store.edit { it[KEY_REPORTED_CAPABILITIES] = fingerprint }
    }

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
     * Issue #1636 (notice row): whether the child-phone notice was already shown for the current drop episode.
     *
     * Its own flag, not [batteryDropLogged]: a phone that ran the diagnostic-only build (#1639) may already carry
     * `battery_drop_logged = true` for a drop that is still going on, and it must still get its one notice
     * (Codex, #1636, upgrade case). Belongs to the enrolment, so both pairing edits clear it.
     */
    suspend fun batteryDropNoticeShown(): Boolean =
        store.data.first()[KEY_BATTERY_DROP_NOTICE_SHOWN] ?: false

    /** Written before the notice is posted, so a crash between the two cannot show it twice. */
    suspend fun setBatteryDropNoticeShown() {
        store.edit { it[KEY_BATTERY_DROP_NOTICE_SHOWN] = true }
    }

    /** Cleared once Android reports the exemption again, so the next drop is a new notice. */
    suspend fun clearBatteryDropNoticeShown() {
        store.edit { it[KEY_BATTERY_DROP_NOTICE_SHOWN] = false }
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
        private val KEY_ENROLLMENT_KEY = stringPreferencesKey("enrollment_key")
        private val KEY_CHILD_ID = stringPreferencesKey("child_id")
        private val KEY_DEVICE_TOKEN = stringPreferencesKey("device_token")
        private val KEY_HMAC_SECRET = stringPreferencesKey("hmac_secret")
        private const val SECURE_DEVICE_TOKEN = "device_token"
        private const val SECURE_HMAC_SECRET = "hmac_secret"
        private val KEY_RULES_JSON = stringPreferencesKey("rules_json")
        private val KEY_APPLIED_RULES_VERSION = stringPreferencesKey("applied_rules_version")
        private val KEY_UNLINK_PENDING = booleanPreferencesKey("unlink_pending")

        /** #1289: device admin was granted by this install's setup flow (erased by `pm clear`, like every key here). */
        private val KEY_SETUP_ADMIN_GRANTED = booleanPreferencesKey("setup_admin_granted")

        /** Issue #1162: when the first `device_revoked` answer arrived, cleared once it is used or disproved. */
        private val KEY_FIRST_REVOKED_AT = longPreferencesKey("first_revoked_at")
        /** #1357 (M6): when the newest location fix was uploaded, epoch ms. */
        private const val KEY_LAST_LOCATION_FIX_AT = "location_last_fix_at"
        private const val KEY_INSTALL_SCAN_AT = "install_scan_at" // #1066 A
        private const val KEY_INSTALL_SCAN_SEQ = "install_scan_seq" // #1066 A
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
        private val KEY_PENDING_USAGE_BATCH = stringPreferencesKey("pending_usage_batch")
        private val KEY_CONSENT_PAUSED = stringPreferencesKey("consent_paused")
        private val KEY_PROTECTION_END = stringPreferencesKey("protection_end")
        // Issue #257 review: observed-withdrawal counter and the re-grant time, so the comms
        // watermark restart does not depend on a harvest happening to run at the right moment.
        private val KEY_CONSENT_PAUSE_EPOCH = stringPreferencesKey("consent_pause_epoch")
        private val KEY_CONSENT_RESUMED_AT = stringPreferencesKey("consent_resumed_at")
        private val KEY_SCAN_SCOPE = stringPreferencesKey("scan_queue_scope")

        /**
         * Pure compare-and-set check for legacy `KEY_SCAN_SCOPE` initialization inside one DataStore
         * `edit {}` block: returns [candidateScope] ONLY when the live pairing still matches the
         * caller's expected `(deviceId, childId, enrollmentKey)` and `KEY_SCAN_SCOPE` is still absent.
         * Returns null on any pairing change or concurrent initialization so a delayed legacy caller
         * can never overwrite a replacement pairing's scan scope.
         */
        internal fun applyLegacyScanScopeCas(
            currentDeviceId: String?,
            currentChildId: String?,
            currentEnrollmentKey: String?,
            currentScanScope: String?,
            expectedDeviceId: String,
            expectedChildId: String,
            expectedEnrollmentKey: String?,
            candidateScope: String,
        ): String? {
            if (currentDeviceId != expectedDeviceId || currentChildId != expectedChildId) return null
            if (currentEnrollmentKey != expectedEnrollmentKey) return null
            if (!currentScanScope.isNullOrBlank()) return null
            return candidateScope
        }
        // Issue #221: the location grant the server was last told about (change detection).
        private val KEY_REPORTED_LOCATION_GRANT = stringPreferencesKey("reported_location_grant")

        /** ADR-0034 A2: what the last accepted capability report looked like, so a no-op resume is free. */
        private val KEY_REPORTED_CAPABILITIES = stringPreferencesKey("reported_capabilities")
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
