package com.familyshield.agent.setup

import android.content.Context
import android.content.SharedPreferences
import androidx.datastore.core.DataStore
import androidx.datastore.preferences.core.Preferences
import androidx.datastore.preferences.core.booleanPreferencesKey
import androidx.datastore.preferences.core.edit
import androidx.datastore.preferences.core.emptyPreferences
import androidx.datastore.preferences.core.stringPreferencesKey
import com.familyshield.agent.data.AgentSettings
import com.familyshield.agent.enforcement.BlockRaiseCheck
import com.familyshield.agent.enforcement.BlockRaiseCheckPolicy
import com.familyshield.agent.network.DeviceAuthInterceptor
import com.familyshield.agent.network.SignatureInterceptor
import com.familyshield.agent.security.PinAttemptStorage
import com.familyshield.agent.security.PinAttemptStore
import com.familyshield.agent.security.SecureStore
import com.familyshield.agent.security.SecureStoreOpener
import com.familyshield.agent.security.TamperAlertWorker
import java.io.File
import java.io.IOException
import java.util.Collections
import java.util.concurrent.atomic.AtomicBoolean
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.map
import kotlinx.coroutines.runBlocking
import okhttp3.OkHttpClient
import okhttp3.Protocol
import okhttp3.Request
import okhttp3.RequestBody.Companion.toRequestBody
import okhttp3.Response
import okhttp3.ResponseBody.Companion.toResponseBody
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import org.mockito.Mockito

/**
 * Which pairing question each caller asks: signing and sending, staying armed, starting anew, collecting.
 */
class CallerCapabilitySplitTest {

    private class FakePrefs(
        private val backing: MutableMap<String, Any?> = Collections.synchronizedMap(mutableMapOf()),
        private val unavailable: AtomicBoolean = AtomicBoolean(false),
    ) : SharedPreferences {
        override fun getAll(): MutableMap<String, *> {
            if (unavailable.get()) throw IllegalStateException("Keystore unavailable")
            return HashMap(backing)
        }
        override fun getString(key: String?, defValue: String?): String? {
            if (unavailable.get()) throw IllegalStateException("Keystore unavailable")
            return (backing[key] as? String) ?: defValue
        }
        override fun getStringSet(key: String?, defValues: MutableSet<String>?): MutableSet<String>? = defValues
        override fun getInt(key: String?, defValue: Int): Int = (backing[key] as? Int) ?: defValue
        override fun getLong(key: String?, defValue: Long): Long = (backing[key] as? Long) ?: defValue
        override fun getFloat(key: String?, defValue: Float): Float = (backing[key] as? Float) ?: defValue
        override fun getBoolean(key: String?, defValue: Boolean): Boolean = (backing[key] as? Boolean) ?: defValue
        override fun contains(key: String?): Boolean {
            if (unavailable.get()) throw IllegalStateException("Keystore unavailable")
            return backing.containsKey(key)
        }
        override fun registerOnSharedPreferenceChangeListener(l: SharedPreferences.OnSharedPreferenceChangeListener?) = Unit
        override fun unregisterOnSharedPreferenceChangeListener(l: SharedPreferences.OnSharedPreferenceChangeListener?) = Unit
        override fun edit(): SharedPreferences.Editor = object : SharedPreferences.Editor {
            private val pending = mutableMapOf<String, Any?>()
            private var cleared = false
            override fun putString(key: String?, value: String?) = apply { if (key != null) pending[key] = value }
            override fun putStringSet(key: String?, values: MutableSet<String>?) = this
            override fun putInt(key: String?, value: Int) = apply { if (key != null) pending[key] = value }
            override fun putLong(key: String?, value: Long) = apply { if (key != null) pending[key] = value }
            override fun putFloat(key: String?, value: Float) = apply { if (key != null) pending[key] = value }
            override fun putBoolean(key: String?, value: Boolean) = apply { if (key != null) pending[key] = value }
            override fun remove(key: String?) = apply { if (key != null) pending[key] = null }
            override fun clear() = apply { cleared = true }
            override fun commit(): Boolean {
                if (unavailable.get()) throw IllegalStateException("Keystore unavailable")
                if (cleared) backing.clear()
                pending.forEach { (k, v) -> if (v == null) backing.remove(k) else backing[k] = v }
                return true
            }
            override fun apply() {
                commit()
            }
        }
    }

    private class FakeDataStore(initial: Preferences = emptyPreferences()) : DataStore<Preferences> {
        val state = MutableStateFlow(initial)
        var failReads = false
        override val data: Flow<Preferences> = state.map {
            if (failReads) throw IOException("simulated DataStore failure")
            it
        }
        override suspend fun updateData(transform: suspend (t: Preferences) -> Preferences): Preferences {
            if (failReads) throw IOException("simulated DataStore failure")
            val next = transform(state.value)
            state.value = next
            return next
        }
    }

    private fun buildSettings(
        storeBacking: MutableMap<String, Any?> = Collections.synchronizedMap(mutableMapOf()),
        secureUnavailable: AtomicBoolean = AtomicBoolean(false),
        dataStore: FakeDataStore = FakeDataStore(),
    ): AgentSettings {
        val secure = SecureStore {
            if (secureUnavailable.get()) {
                SecureStoreOpener(
                    openEncrypted = { throw IllegalStateException("Keystore temporarily unavailable") },
                    openPlain = { FakePrefs() },
                    empty = { com.familyshield.agent.security.NoopSharedPreferences() },
                    deleteFile = {},
                    entries = { s -> s.all.filterValues { it is String }.mapValues { it.value as String } },
                    contains = { s, k -> s.contains(k) },
                    putAll = { s, vals -> s.edit().apply { vals.forEach { (k, v) -> putString(k, v) } }.commit() },
                    log = { _, _ -> },
                )
            } else {
                SecureStoreOpener(
                    openEncrypted = { FakePrefs(storeBacking, secureUnavailable) },
                    openPlain = { FakePrefs() },
                    empty = { com.familyshield.agent.security.NoopSharedPreferences() },
                    deleteFile = {},
                    entries = { s -> s.all.filterValues { it is String }.mapValues { it.value as String } },
                    contains = { s, k -> s.contains(k) },
                    putAll = { s, vals -> s.edit().apply { vals.forEach { (k, v) -> putString(k, v) } }.commit() },
                    log = { _, _ -> },
                )
            }
        }
        val pinMap = mutableMapOf<String, String?>()
        val pinStore = PinAttemptStore(object : PinAttemptStorage {
            override fun get(key: String): String? = pinMap[key]
            override fun put(key: String, value: String?) {
                if (value == null) pinMap.remove(key) else pinMap[key] = value
            }
        })
        return AgentSettings(
            context = Mockito.mock(Context::class.java),
            secure = secure,
            pinAttempts = pinStore,
            store = dataStore,
            markUpgradeMigrated = {},
            testAfterClearHook = {},
            testAfterSaveHook = {},
        )
    }

    @Test
    fun `a token moved in from the plain settings is noted, and a new pairing removes the note`() = runBlocking {
        val backing: MutableMap<String, Any?> = Collections.synchronizedMap(mutableMapOf())
        val dataStore = FakeDataStore()
        dataStore.edit { it[stringPreferencesKey("device_token")] = "old-token" }
        val settings = buildSettings(backing, AtomicBoolean(false), dataStore)

        assertEquals("old-token", settings.deviceToken())
        assertEquals("1", backing[SecureStore.KEY_TOKEN_MOVED_IN])

        assertTrue(settings.savePairing("https://example.test", "new-token", "dev-1", "child-1", "secret"))
        assertEquals("new-token", backing[SecureStore.KEY_DEVICE_TOKEN])
        assertNull(backing[SecureStore.KEY_TOKEN_MOVED_IN])
    }

    @Test
    fun `source guard forbids deprecated pairing getters outside AgentSettings`() {
        val appDir = locateAppDir()
        val roots = listOf("src/main/java", "src/full/java", "src/play/java")
        val forbidden = listOf(
            Regex("""\.isPaired\b\s*\("""),
            Regex("""\.isPairedSync\s*\("""),
            Regex("""\.deviceTokenSync\s*\("""),
            Regex("""\.hmacSecretSync\s*\("""),
            Regex("""\.deviceToken\s*\("""),
            Regex("""\.hmacSecret\s*\("""),
        )
        // Single documented digest-only fallback exception in RepairHandoffCoordinator.pairingIdentityOf.
        val allowedRawTokenExceptions = setOf("RepairHandoffCoordinator.kt")
        var repairHandoffDeviceTokenHits = 0
        val violations = mutableListOf<String>()
        for (root in roots) {
            val dir = File(appDir, root)
            if (!dir.isDirectory) continue
            dir.walkTopDown().filter { it.isFile && it.extension == "kt" }.forEach { file ->
                if (file.name == "AgentSettings.kt") return@forEach
                val stripped = stripComments(file.readText())
                stripped.lineSequence().forEachIndexed { idx, line ->
                    for (pattern in forbidden) {
                        if (pattern.containsMatchIn(line)) {
                            if (file.name in allowedRawTokenExceptions && pattern.pattern == """\.deviceToken\s*\(""") {
                                repairHandoffDeviceTokenHits++
                            } else {
                                violations += "${file.relativeTo(appDir)}:${idx + 1}: ${line.trim()}"
                            }
                        }
                    }
                }
            }
        }
        assertEquals(
            "RepairHandoffCoordinator.kt must retain exactly one digest-only .deviceToken() fallback call",
            1,
            repairHandoffDeviceTokenHits,
        )
        assertTrue(
            "Found forbidden legacy pairing getter callers:\n${violations.joinToString("\n")}",
            violations.isEmpty(),
        )
    }

    @Test
    fun `signature and bearer headers are sent only in the verified state`() = runBlocking {
        val secureMap = Collections.synchronizedMap(mutableMapOf<String, Any?>())
        val unavailable = AtomicBoolean(false)
        val dataStore = FakeDataStore()
        val settings = buildSettings(secureMap, unavailable, dataStore)

        val capturedRequests = mutableListOf<Request>()
        val client = OkHttpClient.Builder()
            .addInterceptor(DeviceAuthInterceptor { settings.verifiedDeviceTokenSync() })
            .addInterceptor(SignatureInterceptor { settings.verifiedHmacSecretSync() })
            .addInterceptor { chain ->
                capturedRequests += chain.request()
                Response.Builder()
                    .request(chain.request())
                    .protocol(Protocol.HTTP_1_1)
                    .code(200)
                    .message("OK")
                    .body("{}".toResponseBody())
                    .build()
            }
            .build()

        // 1) Orphan SecureStore token + secret with empty DataStore (S0).
        secureMap["device_token"] = "orphan-jwt"
        secureMap["hmac_secret"] = "orphan-hmac"
        val orphanDecision = settings.classifyPairingState()
        assertEquals(PairingLifecycleState.UNPAIRED, orphanDecision.state)
        assertFalse(settings.isSignAndUploadAllowed())
        assertFalse(settings.isSignAndUploadAllowedSync())
        assertNull(settings.verifiedDeviceTokenSync())
        assertNull(settings.verifiedHmacSecretSync())

        client.newCall(
            Request.Builder()
                .url("https://api.example.test/v1/alerts/internal")
                .post("{}".toRequestBody())
                .build(),
        ).execute().close()
        assertNull(capturedRequests.last().header("Authorization"))
        assertNull(capturedRequests.last().header("X-FamilyShield-Signature"))

        // 2) Full S1 paired -> both headers present.
        assertTrue(
            settings.savePairing(
                baseUrl = "https://api.example.test",
                deviceJwt = "jwt-live",
                deviceId = "dev-1",
                childId = "child-1",
                hmacSecret = "secret-live",
            ),
        )
        assertEquals(PairingLifecycleState.PAIRED, settings.classifyPairingState().state)
        assertEquals("jwt-live", settings.verifiedDeviceTokenSync())
        assertEquals("secret-live", settings.verifiedHmacSecretSync())
        client.newCall(
            Request.Builder()
                .url("https://api.example.test/v1/alerts/internal")
                .post("{}".toRequestBody())
                .build(),
        ).execute().close()
        assertEquals("Bearer jwt-live", capturedRequests.last().header("Authorization"))
        assertNotNull(capturedRequests.last().header("X-FamilyShield-Signature"))

        // 3) S2 temporary unavailability -> verified token/hmac drop to null -> zero auth/HMAC headers.
        unavailable.set(true)
        val s2Decision = settings.classifyPairingState()
        assertEquals(PairingLifecycleState.TEMPORARILY_UNAVAILABLE, s2Decision.state)
        assertFalse(settings.isSignAndUploadAllowed())
        assertNull(settings.verifiedDeviceTokenSync())
        assertNull(settings.verifiedHmacSecretSync())
        client.newCall(
            Request.Builder()
                .url("https://api.example.test/v1/alerts/internal")
                .post("{}".toRequestBody())
                .build(),
        ).execute().close()
        assertNull(capturedRequests.last().header("Authorization"))
        assertNull(capturedRequests.last().header("X-FamilyShield-Signature"))

        // 4) S3 (pairing_required=true) -> zero auth/HMAC headers.
        unavailable.set(false)
        dataStore.edit { it[booleanPreferencesKey("pairing_required")] = true }
        val s3Decision = settings.classifyPairingState()
        assertEquals(PairingLifecycleState.PAIRING_REQUIRED, s3Decision.state)
        assertFalse(settings.isSignAndUploadAllowed())
        assertNull(settings.verifiedDeviceTokenSync())
        assertNull(settings.verifiedHmacSecretSync())
        client.newCall(
            Request.Builder()
                .url("https://api.example.test/v1/alerts/internal")
                .post("{}".toRequestBody())
                .build(),
        ).execute().close()
        assertNull(capturedRequests.last().header("Authorization"))
        assertNull(capturedRequests.last().header("X-FamilyShield-Signature"))
    }

    @Test
    fun `decision 2 and 3 managed and mayCollect tri-state matrix across S0 through S4 and unclassified`() = runBlocking {
        val secureMap = Collections.synchronizedMap(mutableMapOf<String, Any?>())
        val unavailable = AtomicBoolean(false)
        val dataStore = FakeDataStore()
        val settings = buildSettings(secureMap, unavailable, dataStore)

        // Before first classify(): initial in-memory snapshot is UNCLASSIFIED (NO_CHANGE, starts nothing new, collects nothing).
        assertEquals(ManagedDecision.NO_CHANGE, settings.currentDecisionSnapshot().managed)
        assertFalse(settings.mayCollectSync(consentCurrent = true, scopeStillCurrent = true))
        // Lazy read-only classify on empty readable stores -> S0 UNMANAGED (never permanently stuck NO_CHANGE).
        assertEquals(ManagedDecision.UNMANAGED, settings.managedDecisionSync())
        assertFalse(settings.isManagedToStartNewSync())
        assertFalse(settings.isManagedWhenAlreadyActiveSync())

        // S0 Unpaired: UNMANAGED -> both start-new and keep-active false, no collection.
        assertEquals(ManagedDecision.UNMANAGED, settings.managedDecision())
        assertFalse(settings.isManagedToStartNewSync())
        assertFalse(settings.isManagedWhenAlreadyActiveSync())
        assertFalse(settings.mayCollect(consentCurrent = true, scopeStillCurrent = true))

        // S1 Paired: MANAGED + mayCollect iff consent && scope current.
        assertTrue(settings.savePairing("https://api.example.test", "tok-1", "dev-1", "child-1", "sec-1"))
        assertEquals(ManagedDecision.MANAGED, settings.managedDecision())
        assertTrue(settings.isManagedToStartNewSync())
        assertTrue(settings.isManagedWhenAlreadyActiveSync())
        assertTrue(settings.mayCollect(consentCurrent = true, scopeStillCurrent = true))
        assertTrue(settings.mayCollectSync(consentCurrent = true, scopeStillCurrent = true))
        assertFalse(settings.mayCollectSync(consentCurrent = false, scopeStillCurrent = true))
        assertFalse(settings.mayCollectSync(consentCurrent = true, scopeStillCurrent = false))

        // S2 SecureStore temporarily unavailable AFTER S1 in same process -> stays MANAGED and mayCollect stays true (Decision 3).
        unavailable.set(true)
        assertEquals(PairingLifecycleState.TEMPORARILY_UNAVAILABLE, settings.classifyPairingState().state)
        assertEquals(ManagedDecision.MANAGED, settings.managedDecisionSync())
        assertTrue(settings.isManagedToStartNewSync())
        assertTrue(settings.isManagedWhenAlreadyActiveSync())
        assertTrue(settings.mayCollect(consentCurrent = true, scopeStillCurrent = true))
        assertTrue(settings.mayCollectSync(consentCurrent = true, scopeStillCurrent = true))

        // S2 with DataStore read failure -> NO_CHANGE ("start nothing new, stop nothing running", mayCollect=false).
        dataStore.failReads = true
        assertEquals(ManagedDecision.NO_CHANGE, settings.managedDecision())
        assertFalse(settings.isManagedToStartNewSync())
        assertTrue(settings.isManagedWhenAlreadyActiveSync())
        assertFalse(settings.mayCollect(consentCurrent = true, scopeStillCurrent = true))
        dataStore.failReads = false

        // S2 cold-start in a fresh process (unverified in-process) -> stays MANAGED but mayCollect == false.
        val coldSettings = buildSettings(secureMap, unavailable, FakeDataStore(dataStore.state.value))
        assertEquals(PairingLifecycleState.TEMPORARILY_UNAVAILABLE, coldSettings.classifyPairingState().state)
        assertEquals(ManagedDecision.MANAGED, coldSettings.managedDecisionSync())
        assertFalse(coldSettings.mayCollect(consentCurrent = true, scopeStillCurrent = true))
        assertFalse(coldSettings.mayCollectSync(consentCurrent = true, scopeStillCurrent = true))

        // S3 PAIRING_REQUIRED -> remains MANAGED (local protection armed), mayCollect == false, canSignAndUpload == false.
        unavailable.set(false)
        dataStore.edit { it[booleanPreferencesKey("pairing_required")] = true }
        assertEquals(PairingLifecycleState.PAIRING_REQUIRED, settings.classifyPairingState().state)
        assertEquals(ManagedDecision.MANAGED, settings.managedDecisionSync())
        assertTrue(settings.isManagedWhenAlreadyActiveSync())
        assertFalse(settings.isSignAndUploadAllowed())
        assertFalse(settings.mayCollect(consentCurrent = true, scopeStillCurrent = true))

        // S0 after confirmed clearPairing() -> returns to UNMANAGED.
        settings.clearPairing()
        assertEquals(ManagedDecision.UNMANAGED, settings.managedDecision())
        assertFalse(settings.isManagedToStartNewSync())
        assertFalse(settings.isManagedWhenAlreadyActiveSync())
    }

    /**
     * The behaviour beside the wiring row in `BlockRaiseCheckPolicyTest`: a lost block screen comes back while
     * the pairing storage cannot be read, and does not on a phone that is not paired.
     * Mutant: treat "cannot be read" as "not paired" and the first half goes red.
     */
    @Test
    fun `a lost block screen is raised again while pairing storage cannot be read, not on an unpaired phone`() = runBlocking {
        val secureMap = Collections.synchronizedMap(mutableMapOf<String, Any?>())
        val unavailable = AtomicBoolean(false)
        val dataStore = FakeDataStore()
        val paired = buildSettings(secureMap, unavailable, dataStore)
        assertTrue(paired.savePairing("https://api.example.test", "tok-1", "dev-1", "child-1", "sec-1"))

        unavailable.set(true)
        paired.classifyPairingState()
        assertTrue("same process", raisesLostScreen(paired))
        val restarted = buildSettings(secureMap, unavailable, FakeDataStore(dataStore.state.value))
        assertTrue("after a restart of the app", raisesLostScreen(restarted))
        dataStore.failReads = true
        paired.classifyPairingState()
        assertTrue("neither store can be read", raisesLostScreen(paired))

        val neverPaired = buildSettings(Collections.synchronizedMap(mutableMapOf()), AtomicBoolean(false), FakeDataStore())
        assertFalse("never paired", raisesLostScreen(neverPaired))
        dataStore.failReads = false
        unavailable.set(false)
        paired.clearPairing()
        assertFalse("pairing removed", raisesLostScreen(paired))
    }

    /** Everything else asks for the extra raise, so only the pairing answer decides. */
    private fun raisesLostScreen(settings: AgentSettings): Boolean = BlockRaiseCheckPolicy.shouldRaiseAgain(
        BlockRaiseCheck(
            raisedAtMs = 10_000L,
            nowMs = 11_200L,
            launcherInFront = true,
            ownWindowShowing = false,
            stillBlocked = true,
            consentPaused = false,
            paired = settings.isManagedWhenAlreadyActiveSync(),
            setupComplete = true,
            childLeftAtMs = 0L,
            screenOn = true,
            keyguardLocked = false,
            sosShowing = false,
            inCall = false,
            locked = false,
            ringing = false,
            askParentShowing = false,
            parentPinShowing = false,
            filterRecoveryNeeded = false,
            permissionPromptShowing = false,
        ),
    )

    @Test
    fun `tamper alert gate holds only for same pairing in S2 and discards S0 S3 or mismatch`() {
        val s1 = PairingClassifier.classify(
            PairingSnapshot(
                initialized = true,
                settingsReadable = true,
                secureReadable = true,
                deviceId = "dev-1",
                childId = "child-1",
                enrollmentKey = "env-1",
                scanScope = "child-1:dev-1",
                pairingFormat = PairingSeal.FORMAT_V1,
                pairingSeal = PairingSeal.compute("tok", "sec", "dev-1", "child-1", "env-1", "child-1:dev-1"),
                deviceToken = "tok",
                hmacSecret = "sec",
            ),
        )
        val s2Same = PairingClassifier.classify(
            PairingSnapshot(
                initialized = true,
                settingsReadable = true,
                secureReadable = false,
                deviceId = "dev-1",
                childId = "child-1",
                inProcessVerifiedScope = "child-1:dev-1",
            ),
        )
        val s3 = PairingClassifier.classify(
            PairingSnapshot(
                initialized = true,
                settingsReadable = true,
                secureReadable = true,
                pairingRequiredFlag = true,
                deviceId = "dev-1",
                childId = "child-1",
            ),
        )
        val s0 = PairingClassifier.classify(
            PairingSnapshot(initialized = true, settingsReadable = true, secureReadable = true),
        )

        assertEquals(
            TamperAlertWorker.AlertGateAction.SEND,
            TamperAlertWorker.evaluateAlertGate(s1, "dev-1", "child-1", "dev-1"),
        )
        assertEquals(
            TamperAlertWorker.AlertGateAction.RETRY_SAME_PAIRING,
            TamperAlertWorker.evaluateAlertGate(s2Same, "dev-1", "child-1", "dev-1"),
        )
        assertEquals(
            TamperAlertWorker.AlertGateAction.DISCARD,
            TamperAlertWorker.evaluateAlertGate(s1, "dev-2", "child-1", "dev-1"),
        )
        assertEquals(
            TamperAlertWorker.AlertGateAction.DISCARD,
            TamperAlertWorker.evaluateAlertGate(s3, "dev-1", "child-1", "dev-1"),
        )
        assertEquals(
            TamperAlertWorker.AlertGateAction.DISCARD,
            TamperAlertWorker.evaluateAlertGate(s0, null, null, "dev-1"),
        )
    }

    @Test
    fun `and UI routing keep S2 retry non-destructive S3 reconnect and SOS or emergency call separate`() {
        val s1 = PairingClassifier.classify(
            PairingSnapshot(
                initialized = true,
                settingsReadable = true,
                secureReadable = true,
                deviceId = "dev-1",
                childId = "child-1",
                enrollmentKey = "env-1",
                scanScope = "child-1:dev-1",
                pairingFormat = PairingSeal.FORMAT_V1,
                pairingSeal = PairingSeal.compute("tok", "sec", "dev-1", "child-1", "env-1", "child-1:dev-1"),
                deviceToken = "tok",
                hmacSecret = "sec",
            ),
        )
        val s2 = PairingClassifier.classify(
            PairingSnapshot(
                initialized = true,
                settingsReadable = true,
                secureReadable = false,
                deviceId = "dev-1",
                childId = "child-1",
            ),
        )
        val s3 = PairingClassifier.classify(
            PairingSnapshot(
                initialized = true,
                settingsReadable = true,
                secureReadable = true,
                pairingRequiredFlag = true,
                deviceId = "dev-1",
                childId = "child-1",
            ),
        )
        val s4 = PairingClassifier.classify(
            PairingSnapshot(
                initialized = true,
                settingsReadable = true,
                secureReadable = true,
                transitionPendingFlag = "tok-flag",
                saveLockHeld = true,
            ),
        )
        val s0 = PairingClassifier.classify(
            PairingSnapshot(initialized = true, settingsReadable = true, secureReadable = true),
        )

        assertEquals(PairingUiRoute.PAIRED_ACTIVE, resolvePairingUiRoute(s1))
        assertEquals(PairingUiRoute.TEMPORARILY_UNAVAILABLE_RETRY, resolvePairingUiRoute(s2))
        assertEquals(PairingUiRoute.TEMPORARILY_UNAVAILABLE_RETRY, resolvePairingUiRoute(s4))
        assertEquals(PairingUiRoute.PAIRING_REQUIRED_RECONNECT, resolvePairingUiRoute(s3))
        assertEquals(PairingUiRoute.UNPAIRED, resolvePairingUiRoute(s0))

        val appDir = locateAppDir()
        val pairingSrc = File(appDir, "src/main/java/com/familyshield/agent/setup/PairingActivity.kt").readText()
        val executePair = pairingSrc.substringAfter("private fun executePair(").substringBefore("private fun showSetPin()")
        assertTrue(executePair.contains("PairingClassifier.canStartSave(entryDecision)"))
        assertTrue(executePair.indexOf("PairingClassifier.canStartSave(entryDecision)") < executePair.indexOf("claim("))

        val retryView = pairingSrc.substringAfter("private fun showTemporarilyUnavailableRetry()")
            .substringBefore("private fun showForm(")
        assertFalse(retryView.contains("clearPairing("))
        assertFalse(retryView.contains("savePairing("))

        val sosSrc = File(appDir, "src/main/java/com/familyshield/agent/sos/SosActivity.kt").readText()
        assertTrue(sosSrc.contains("SosPairingPolicy.step(settings, deviceId, childId)"))
        assertTrue(sosSrc.contains("pairing = { SosPairingPolicy.step(settings, it.deviceId, it.childId) }"))
        val sosDelivery = File(appDir, "src/main/java/com/familyshield/agent/sos/SosDelivery.kt").readText()
        assertTrue(sosDelivery.contains("decision.canSignAndUpload -> SosPairingStep.SEND"))
        // Emergency call / dialer paths remain unconditional without isManaged/canSignAndUpload gating.
        val blockSrc = File(appDir, "src/main/java/com/familyshield/agent/enforcement/BlockActivity.kt").readText()
        val lockSrc = File(appDir, "src/main/java/com/familyshield/agent/enforcement/LockState.kt").readText()
        assertTrue(blockSrc.contains("Intent.ACTION_DIAL"))
        assertTrue(pairingSrc.contains("Intent.ACTION_DIAL"))
        assertTrue(lockSrc.contains("isEmergencyOrSystemExempt"))
    }

    private fun stripComments(src: String): String {
        val noBlock = src.replace(Regex("/\\*[\\s\\S]*?\\*/"), " ")
        return noBlock.lineSequence().joinToString("\n") { line ->
            val idx = line.indexOf("//")
            if (idx >= 0) line.substring(0, idx) else line
        }
    }

    private fun locateAppDir(): File {
        var dir: File? = File(System.getProperty("user.dir")).absoluteFile
        while (dir != null) {
            val candidate = File(dir, "src/main/java/com/familyshield/agent/data/AgentSettings.kt")
            if (candidate.isFile) return dir
            val nested = File(dir, "app/src/main/java/com/familyshield/agent/data/AgentSettings.kt")
            if (nested.isFile) return File(dir, "app")
            dir = dir.parentFile
        }
        error("Could not locate app directory from ${System.getProperty("user.dir")}")
    }
}
