package com.familyshield.agent.data

import android.content.Context
import android.content.SharedPreferences
import androidx.datastore.core.DataStore
import androidx.datastore.preferences.core.Preferences
import androidx.datastore.preferences.core.emptyPreferences
import androidx.datastore.preferences.core.stringPreferencesKey
import androidx.room.Room
import com.familyshield.agent.data.db.FamilyShieldDatabase
import com.familyshield.agent.security.NoopSharedPreferences
import com.familyshield.agent.security.PinAttemptStorage
import com.familyshield.agent.security.PinAttemptStore
import com.familyshield.agent.security.SecureStore
import com.familyshield.agent.security.SecureStoreOpener
import kotlinx.coroutines.flow.MutableStateFlow
import org.junit.Assert.assertTrue

/** The real settings and the real database, in memory. [restart] is a new start of the app on the same phone. */
class PairedPhone(private val context: Context) {
    private val disk = object : DataStore<Preferences> {
        override val data = MutableStateFlow(emptyPreferences())
        override suspend fun updateData(transform: suspend (Preferences) -> Preferences): Preferences =
            run { beforeWrite(); transform(data.value) }.also { data.value = it }
    }
    val db: FamilyShieldDatabase =
        Room.inMemoryDatabaseBuilder(context, FamilyShieldDatabase::class.java).allowMainThreadQueries().build()

    var settings: AgentSettings = open()
        private set

    /** The encrypted file cannot be opened. */
    var locked = false

    /** Runs before each write of the settings. */
    @Volatile var beforeWrite: suspend () -> Unit = {}

    fun restart() { settings = open() }

    /** The first pairing, or the next one after a removal. */
    suspend fun pair(id: String) {
        if (settings.deviceId() != null) settings.clearPairing()
        assertTrue(settings.savePairing("https://example.test", "jwt-$id", id, "child-$id", "hmac-$id"))
    }

    /** Moves the time of the present pairing; null = an older version saved it. */
    suspend fun movePairedAt(ms: Long?) {
        val key = stringPreferencesKey("paired_at")
        disk.updateData { it.toMutablePreferences().apply { if (ms == null) remove(key) else set(key, ms.toString()) } }
    }

    private fun open() = AgentSettings(
        context = context,
        secure = SecureStore {
            SecureStoreOpener<SharedPreferences>(
                openEncrypted = { check(!locked); context.getSharedPreferences("test_secure", Context.MODE_PRIVATE) },
                openPlain = { context.getSharedPreferences("test_plain", Context.MODE_PRIVATE) },
                empty = { NoopSharedPreferences() },
                deleteFile = {},
                entries = { emptyMap() },
                contains = { store, key -> store.contains(key) },
                putAll = { _, _ -> },
                preservePrimaryOnFailure = { true },
            )
        },
        pinAttempts = PinAttemptStore(object : PinAttemptStorage {
            override fun get(key: String): String? = null
            override fun put(key: String, value: String?) = Unit
        }),
        store = disk,
        markUpgradeMigrated = {},
        testAfterClearHook = {},
        testAfterSaveHook = {},
    )
}
