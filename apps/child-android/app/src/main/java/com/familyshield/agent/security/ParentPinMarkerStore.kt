package com.familyshield.agent.security

import android.content.Context
import androidx.datastore.preferences.core.Preferences
import androidx.datastore.preferences.core.PreferencesSerializer
import androidx.datastore.preferences.core.booleanPreferencesKey
import androidx.datastore.preferences.core.stringPreferencesKey
import com.familyshield.agent.setup.SetupCompletionStore
import java.io.File
import kotlinx.coroutines.runBlocking
import okio.buffer
import okio.source

/**
 * Snapshot read from [ParentPinMarkerStore].
 *
 * Security invariant:
 * Stores ONLY the non-secret fact "a parent PIN was set for device id X" — never any PIN hash,
 * salt, length, or attempt count. Lives in app-private plain SharedPreferences outside backup
 * (`android:allowBackup="false"`), completely separate from DataStore's single early pairing
 * transition flag (`KEY_PAIRING_TRANSITION_PENDING`), and NEVER touches [SecureStore] (zero recursion).
 */
data class PinMarkerRead(
    val present: Boolean,
    val deviceId: String?,
    val readable: Boolean,
)

/** Persistence contract for the non-secret parent-PIN-set marker. */
interface ParentPinMarkerStore {
    /** Records "a parent PIN was set for [deviceId]" with a checked synchronous `.commit()`. */
    fun markPinSetCommitted(deviceId: String?): Boolean

    /** Reads the marker synchronously without touching [SecureStore]. */
    fun readMarker(): PinMarkerRead

    /**
     * Removes the marker via checked `.commit()`.
     * Called ONLY from `AgentSettings.clearPairing()` or a server-authorized unpair (`ParentPinStore.clear()`).
     * Never called from Retry, timers, attempt counts, or any child-initiated UI path.
     */
    fun clearCommitted(): Boolean
}

/** App-private plain SharedPreferences implementation of [ParentPinMarkerStore]. */
class SharedPrefsParentPinMarkerStore(
    private val context: Context,
) : ParentPinMarkerStore {
    override fun markPinSetCommitted(deviceId: String?): Boolean = runCatching {
        val prefs = context.applicationContext.getSharedPreferences(PREFS_FILE, Context.MODE_PRIVATE)
        val trimmed = deviceId?.trim()?.takeIf { it.isNotEmpty() }
        prefs.edit().apply {
            putBoolean(KEY_PIN_SET, true)
            if (trimmed != null) {
                putString(KEY_PIN_SET_DEVICE_ID, trimmed)
            }
        }.commit()
    }.getOrDefault(false)

    override fun readMarker(): PinMarkerRead = runCatching {
        val prefs = context.applicationContext.getSharedPreferences(PREFS_FILE, Context.MODE_PRIVATE)
        val present = prefs.getBoolean(KEY_PIN_SET, false)
        val deviceId = prefs.getString(KEY_PIN_SET_DEVICE_ID, null)?.trim()?.takeIf { it.isNotEmpty() }
        PinMarkerRead(present = present || deviceId != null, deviceId = deviceId, readable = true)
    }.getOrElse {
        PinMarkerRead(present = false, deviceId = null, readable = false)
    }

    override fun clearCommitted(): Boolean = runCatching {
        val prefs = context.applicationContext.getSharedPreferences(PREFS_FILE, Context.MODE_PRIVATE)
        prefs.edit()
            .remove(KEY_PIN_SET)
            .remove(KEY_PIN_SET_DEVICE_ID)
            .commit()
    }.getOrDefault(false)

    companion object {
        const val PREFS_FILE: String = "osra_parent_pin_marker_v1"
        private const val KEY_PIN_SET: String = "pin_set_flag"
        private const val KEY_PIN_SET_DEVICE_ID: String = "pin_set_device_id"
    }
}

/** Pure in-memory [ParentPinMarkerStore] for deterministic JVM tests. */
class InMemoryParentPinMarkerStore(
    initialPresent: Boolean = false,
    initialDeviceId: String? = null,
    @Volatile var failCommits: Boolean = false,
    @Volatile var failReads: Boolean = false,
) : ParentPinMarkerStore {
    @Volatile private var present: Boolean = initialPresent
    @Volatile private var deviceId: String? = initialDeviceId?.trim()?.takeIf { it.isNotEmpty() }
    @Volatile var commitCalls: Int = 0
        private set
    @Volatile var clearCalls: Int = 0
        private set

    override fun markPinSetCommitted(deviceId: String?): Boolean {
        commitCalls++
        if (failCommits) return false
        present = true
        deviceId?.trim()?.takeIf { it.isNotEmpty() }?.let { this.deviceId = it }
        return true
    }

    override fun readMarker(): PinMarkerRead {
        if (failReads) return PinMarkerRead(present = false, deviceId = null, readable = false)
        return PinMarkerRead(present = present || deviceId != null, deviceId = deviceId, readable = true)
    }

    override fun clearCommitted(): Boolean {
        clearCalls++
        if (failCommits) return false
        present = false
        deviceId = null
        return true
    }
}

/**
 * Synchronous plain-storage mirror of committed pairing presence, written ONLY in `AgentSettings.savePairing`
 * Step 4 after the final DataStore commit (never before Step 3) and on legacy adoption, and cleared ONLY
 * in `AgentSettings.clearPairing()`. Used solely to keep [SecureStoreOpener] first-open preservation
 * independent of [SecureStore] (zero recursion).
 */
object PriorPairingEvidenceStore {
    const val PREFS_FILE: String = "osra_prior_pairing_evidence_v1"
    private const val KEY_PRIOR_PAIRING_ACTIVE: String = "prior_pairing_active"
    private const val KEY_PRIOR_PAIRING_DEVICE_ID: String = "prior_pairing_device_id"

    fun markPairingCommitted(context: Context, deviceId: String?): Boolean = runCatching {
        val prefs = context.applicationContext.getSharedPreferences(PREFS_FILE, Context.MODE_PRIVATE)
        val trimmed = deviceId?.trim()?.takeIf { it.isNotEmpty() }
        prefs.edit().apply {
            putBoolean(KEY_PRIOR_PAIRING_ACTIVE, true)
            if (trimmed != null) putString(KEY_PRIOR_PAIRING_DEVICE_ID, trimmed)
        }.commit()
    }.getOrDefault(false)

    fun hasPriorPairing(context: Context): Boolean {
        val prefs = context.applicationContext.getSharedPreferences(PREFS_FILE, Context.MODE_PRIVATE)
        val active = prefs.getBoolean(KEY_PRIOR_PAIRING_ACTIVE, false)
        val deviceId = prefs.getString(KEY_PRIOR_PAIRING_DEVICE_ID, null)?.trim()?.takeIf { it.isNotEmpty() }
        return active || deviceId != null
    }

    fun clearCommitted(context: Context): Boolean = runCatching {
        val prefs = context.applicationContext.getSharedPreferences(PREFS_FILE, Context.MODE_PRIVATE)
        prefs.edit()
            .remove(KEY_PRIOR_PAIRING_ACTIVE)
            .remove(KEY_PRIOR_PAIRING_DEVICE_ID)
            .commit()
    }.getOrDefault(false)
}

/**
 * Independent prior-protection evidence checks.
 *
 * Never reads or opens [SecureStore] (zero recursion). Any read/parse failure fails safe by
 * returning `true` ("preserve primary encrypted file / treat prior protection as not ruled out"),
 * satisfying "Missing or unreadable evidence alone never establishes first use."
 */
object PriorProtectionEvidence {
    private const val DATASTORE_SUBPATH = "datastore/familyshield_settings.preferences_pb"

    private val PAIRING_STRING_KEYS = listOf(
        stringPreferencesKey("device_id"),
        stringPreferencesKey("child_id"),
        stringPreferencesKey("enrollment_key"),
        stringPreferencesKey("scan_scope"),
        stringPreferencesKey("pairing_format"),
        stringPreferencesKey("pairing_seal"),
        stringPreferencesKey("pairing_transition_pending"),
        stringPreferencesKey("device_token"),
        stringPreferencesKey("hmac_secret"),
    )
    private val KEY_PAIRING_REQUIRED = booleanPreferencesKey("pairing_required")

    /**
     * Returns `true` whenever prior protection is indicated OR evidence cannot safely be read;
     * returns `false` ONLY when every independent evidence source is readable and confirms no
     * prior PIN, no setup-completed record, and no prior pairing fields (positively established
     * never-paired first setup).
     */
    fun shouldPreserveEncryptedStoreOnOpen(context: Context): Boolean {
        val appContext = context.applicationContext
        val markerStore = SharedPrefsParentPinMarkerStore(appContext)
        return shouldPreserveEncryptedStoreOnOpen(
            readPinMarker = { markerStore.readMarker() },
            hasSetupCompleted = { SetupCompletionStore.hasAnyCompletedDevice(appContext) },
            hasPriorPairingMirror = { PriorPairingEvidenceStore.hasPriorPairing(appContext) },
            hasDataStorePairingFields = { hasPersistedDataStorePairingFields(File(appContext.filesDir, DATASTORE_SUBPATH)) },
        )
    }

    /** Pure deterministic entry point exercised directly by JVM tests. */
    fun shouldPreserveEncryptedStoreOnOpen(
        readPinMarker: () -> PinMarkerRead,
        hasSetupCompleted: () -> Boolean,
        hasPriorPairingMirror: () -> Boolean,
        hasDataStorePairingFields: () -> Boolean,
    ): Boolean = runCatching {
        val marker = readPinMarker()
        if (!marker.readable || marker.present) return@runCatching true
        if (hasSetupCompleted()) return@runCatching true
        if (hasPriorPairingMirror()) return@runCatching true
        if (hasDataStorePairingFields()) return@runCatching true
        false
    }.getOrDefault(true)

    /**
     * Checks whether an already-persisted DataStore file contains any prior pairing field.
     * Used as the upgrade fallback when an existing paired phone updates to this build and hits
     * a Keystore failure on its very first process open before the plain mirror prefs exist.
     * Throws on corrupt/unreadable files so the caller fails safe (`preserve = true`).
     */
    internal fun hasPersistedDataStorePairingFields(dsFile: File): Boolean {
        if (!dsFile.exists()) return false
        if (!dsFile.canRead()) throw IllegalStateException("DataStore file not readable")
        if (dsFile.length() == 0L) return false
        val prefs: Preferences = dsFile.inputStream().use { input ->
            runBlocking { PreferencesSerializer.readFrom(input.source().buffer()) }
        }
        return hasAnyPairingField(prefs)
    }

    internal fun hasAnyPairingField(prefs: Preferences): Boolean {
        if (prefs[KEY_PAIRING_REQUIRED] == true) return true
        return PAIRING_STRING_KEYS.any { key -> !prefs[key].isNullOrBlank() }
    }

    /** Independent synchronous setup-completed check for a specific device id (or any device if null). */
    fun hasSetupCompletedEvidence(context: Context, deviceId: String?): Boolean = runCatching {
        val appContext = context.applicationContext
        val trimmed = deviceId?.trim()?.takeIf { it.isNotEmpty() }
        if (trimmed != null) {
            SetupCompletionStore.isCompletedForDevice(appContext, trimmed)
        } else {
            SetupCompletionStore.hasAnyCompletedDevice(appContext)
        }
    }.getOrDefault(true)
}
