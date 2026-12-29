package com.familyshield.agent.security

import android.content.SharedPreferences
import org.junit.Assert.assertEquals
import org.junit.Test

/**
 * #792 (Antigravity B2), the row Antigravity's mutation pass found missing (`S2` survived): deleting the
 * `clearAttempts(...)` call in [ParentPinStore.set] and [ParentPinStore.clear] passed every suite.
 *
 * The defect it protects is concrete: a parent who mistyped the old PIN eight times, then set a new one, would find
 * the **new** PIN locked for an hour on the first typo, because the debt belonged to a PIN that no longer exists.
 *
 * Pure JUnit — no Robolectric, no Android runtime. [SecureStore] takes an opener, so the store here is a
 * [SharedPreferences] fake over a map (the same shape as `SecureStoreReopenTest`), and [PinAttemptStore] is pointed at
 * the **same** store the way `StorageModule` points it in production.
 *
 * Mutant: delete `clearAttempts(secureStore)` from `set()` (or `clear()`) → this row goes red.
 */
class ParentPinStoreClearsAttemptsTest {

    @Test
    fun `setting a new PIN wipes the wrong-try debt that belonged to the old one`() {
        val store = secureStore()
        val attempts = attemptStore(store)

        // Eight wrong tries on the old PIN: past the lockout threshold, with every field populated.
        attempts.write(
            PinLockout.State(
                failures = 8,
                lastFailureMs = 1_700_000_000_000L,
                lastFailureElapsedMs = 42_000L,
                lastFailureBootCount = 3,
                alertedAt = 4,
            ),
        )
        assertEquals("the debt is there before the PIN changes", 8, attempts.read().failures)

        ParentPinStore(store).set("123456")

        assertEquals(
            "a new PIN starts with no debt, so the first typo is not an hour-long lock",
            PinLockout.CLEARED,
            attempts.read(),
        )
    }

    @Test
    fun `clearing the PIN takes its debt with it`() {
        val store = secureStore()
        val attempts = attemptStore(store)
        ParentPinStore(store).set("123456")
        attempts.write(PinLockout.State(failures = 5, lastFailureMs = 1_000L, lastFailureElapsedMs = 2_000L))

        ParentPinStore(store).clear()

        assertEquals(
            "an unpair leaves no count behind for the next PIN to inherit",
            PinLockout.CLEARED,
            attempts.read(),
        )
    }

    /**
     * #1108 (Ahmed's R3, condition 6): a PIN set from the parent app replaces the old one, and only a stored and
     * read-back value clears the debt.
     */
    @Test
    fun `a PIN set from the parent app replaces the old one and starts with no debt`() {
        val store = secureStore()
        val attempts = attemptStore(store)
        val pins = ParentPinStore(store)
        pins.set("583921")
        attempts.write(PinLockout.State(failures = 8, lastFailureMs = 1_000L, lastFailureElapsedMs = 2_000L))

        val result = pins.setPrehashed(ParentPin.hash("4729"), "c1", 1_000L)

        assertEquals(ParentPinStore.SetPrehashedResult.STORED, result)
        assertEquals("the new PIN opens", true, pins.verify("4729"))
        assertEquals("the forgotten one no longer does", false, pins.verify("583921"))
        assertEquals(PinLockout.CLEARED, attempts.read())
    }

    @Test
    fun `a malformed value from the server changes nothing, not the PIN and not the debt`() {
        val store = secureStore()
        val attempts = attemptStore(store)
        val pins = ParentPinStore(store)
        pins.set("583921")
        val debt = PinLockout.State(failures = 3, lastFailureMs = 1_000L, lastFailureElapsedMs = 2_000L)
        attempts.write(debt)

        for (bad in listOf(null, "", "4729", "pbkdf2\$1000\$AAECAwQFBgcICQoLDA0ODw==\$v+4cs7lf1C6H2lW2gaHJtxZo6tqrt8lSvpspABHx26M=")) {
            assertEquals(ParentPinStore.SetPrehashedResult.INVALID_SHAPE, pins.setPrehashed(bad, "c1", 1_000L))
        }

        assertEquals("the old PIN still opens", true, pins.verify("583921"))
        assertEquals("the debt is untouched", debt.failures, attempts.read().failures)
    }

    @Test
    fun `a write that does not read back is reported, not claimed`() {
        // A store whose writes never land: the read-back check is what notices.
        val store = SecureStore(
            openerFactory = {
                SecureStoreOpener<SharedPreferences>(
                    openEncrypted = { NoopPrefs() },
                    openPlain = { NoopPrefs() },
                    empty = { NoopPrefs() },
                    deleteFile = { },
                    entries = { emptyMap() },
                    contains = { _, _ -> false },
                    putAll = { _, _ -> true },
                    log = { _, _ -> },
                )
            },
        )
        assertEquals(ParentPinStore.SetPrehashedResult.WRITE_FAILED, ParentPinStore(store).setPrehashed(ParentPin.hash("4729"), "c1", 1_000L))
    }

    @Test
    fun `a disk write that fails puts the old PIN back and keeps its debt`() {
        // Android's commit() changes the values in memory even when the disk refuses them, so reading back is not enough.
        val prefs = MapPrefs()
        val store = secureStore(prefs)
        val attempts = attemptStore(store)
        val pins = ParentPinStore(store)
        pins.set("583921")
        attempts.write(PinLockout.State(failures = 3, lastFailureMs = 1_000L, lastFailureElapsedMs = 2_000L))
        prefs.commitReports = false

        assertEquals(ParentPinStore.SetPrehashedResult.WRITE_FAILED, pins.setPrehashed(ParentPin.hash("4729"), "c1", 1_000L))

        assertEquals("the old PIN still opens", true, pins.verify("583921"))
        assertEquals(3, attempts.read().failures)
        prefs.commitReports = true
        assertEquals(
            "and the same command can still be applied when it is offered again",
            ParentPinStore.SetPrehashedResult.STORED,
            pins.setPrehashed(ParentPin.hash("4729"), "c1", 1_000L),
        )
    }

    @Test
    fun `the same reset again changes nothing, not a newer PIN and not its debt`() {
        val store = secureStore()
        val attempts = attemptStore(store)
        val pins = ParentPinStore(store)
        val hash = ParentPin.hash("4729")
        assertEquals(ParentPinStore.SetPrehashedResult.STORED, pins.setPrehashed(hash, "c1", 1_000L))
        pins.set("583921")
        attempts.write(PinLockout.State(failures = 3, lastFailureMs = 1_000L, lastFailureElapsedMs = 2_000L))

        assertEquals(ParentPinStore.SetPrehashedResult.ALREADY_APPLIED, pins.setPrehashed(hash, "c1", 1_000L))

        assertEquals(true, pins.verify("583921"))
        assertEquals(3, attempts.read().failures)
    }

    @Test
    fun `a reset issued before the last one applied cannot bring its PIN back`() {
        val pins = ParentPinStore(secureStore())
        assertEquals(ParentPinStore.SetPrehashedResult.STORED, pins.setPrehashed(ParentPin.hash("4729"), "c2", 2_000L))
        assertEquals(ParentPinStore.SetPrehashedResult.OUTDATED, pins.setPrehashed(ParentPin.hash("583921"), "c1", 1_000L))
        assertEquals(true, pins.verify("4729"))
        assertEquals("a newer one is applied", ParentPinStore.SetPrehashedResult.STORED, pins.setPrehashed(ParentPin.hash("583921"), "c3", 3_000L))
    }

    @Test
    fun `an unpair forgets which reset was applied`() {
        val pins = ParentPinStore(secureStore())
        pins.setPrehashed(ParentPin.hash("4729"), "c2", 2_000L)
        pins.clear()
        assertEquals(ParentPinStore.SetPrehashedResult.STORED, pins.setPrehashed(ParentPin.hash("583921"), "c1", 1_000L))
    }

    @Test
    fun `a PIN set from the parent app leaves the same note as one set on the phone`() {
        val marker = InMemoryParentPinMarkerStore()
        val prefs = MapPrefs()
        val pins = ParentPinStore(secureStore(prefs), marker) { true }

        assertEquals(ParentPinStore.SetPrehashedResult.STORED, pins.setPrehashed(ParentPin.hash("4729"), "c1", 1_000L))

        assertEquals(true, marker.readMarker().present)
        assertEquals(ParentPinStatus.SET, pins.resolveStatus())
        // With the note, a PIN that disappears later reads as lost, never as "no PIN was ever set".
        prefs.edit().remove(SecureStore.KEY_PARENT_PIN).commit()
        assertEquals(ParentPinStatus.UNVERIFIABLE, pins.resolveStatus())
    }

    @Test
    fun `a write that fails leaves no note of a PIN`() {
        val marker = InMemoryParentPinMarkerStore()
        val pins = ParentPinStore(secureStore(MapPrefs().apply { commitReports = false }), marker) { false }

        assertEquals(ParentPinStore.SetPrehashedResult.WRITE_FAILED, pins.setPrehashed(ParentPin.hash("4729"), "c1", 1_000L))

        assertEquals(false, marker.readMarker().present)
    }

    @Test
    fun `a store that cannot be read takes no PIN from the parent app`() {
        val broken = SecureStore(
            openerFactory = {
                SecureStoreOpener<SharedPreferences>(
                    openEncrypted = { throw IllegalStateException("keystore") },
                    openPlain = { MapPrefs() },
                    empty = { NoopPrefs() },
                    deleteFile = { },
                    entries = { emptyMap() },
                    contains = { _, _ -> false },
                    putAll = { _, _ -> true },
                    log = { _, _ -> },
                )
            },
        )
        val marker = InMemoryParentPinMarkerStore()

        assertEquals(
            ParentPinStore.SetPrehashedResult.WRITE_FAILED,
            ParentPinStore(broken, marker) { false }.setPrehashed(ParentPin.hash("4729"), "c1", 1_000L),
        )
        assertEquals(false, marker.readMarker().present)
    }

    /** [PinAttemptStore] over the same store, exactly as `StorageModule.providePinAttemptStorage` wires it. */
    private fun attemptStore(store: SecureStore) = PinAttemptStore(
        object : PinAttemptStorage {
            override fun get(key: String): String? = store.getString(key)
            override fun put(key: String, value: String?) = store.putString(key, value)
        },
    )

    private fun secureStore(prefs: MapPrefs = MapPrefs()): SecureStore = SecureStore(
        openerFactory = {
            SecureStoreOpener<SharedPreferences>(
                openEncrypted = { prefs },
                openPlain = { MapPrefs() },
                empty = { NoopPrefs() },
                deleteFile = { },
                entries = { prefs -> prefs.all.filterValues { it is String }.mapValues { it.value as String } },
                contains = { prefs, key -> prefs.contains(key) },
                putAll = { prefs, values ->
                    prefs.edit().apply { values.forEach { (k, v) -> putString(k, v) } }.commit()
                },
                log = { _, _ -> },
            )
        },
    )

    private class MapPrefs : SharedPreferences {
        private val values = HashMap<String, Any?>()

        /** What `commit()` answers; false is a disk that refused the write. */
        var commitReports = true

        override fun getAll(): MutableMap<String, *> = HashMap(values)
        override fun getString(key: String?, defValue: String?): String? = values[key] as? String ?: defValue
        @Suppress("UNCHECKED_CAST")
        override fun getStringSet(key: String?, defValues: MutableSet<String>?): MutableSet<String>? =
            values[key] as? MutableSet<String> ?: defValues
        override fun getInt(key: String?, defValue: Int): Int = values[key] as? Int ?: defValue
        override fun getLong(key: String?, defValue: Long): Long = values[key] as? Long ?: defValue
        override fun getFloat(key: String?, defValue: Float): Float = values[key] as? Float ?: defValue
        override fun getBoolean(key: String?, defValue: Boolean): Boolean = values[key] as? Boolean ?: defValue
        override fun contains(key: String?): Boolean = values.containsKey(key)
        override fun edit(): SharedPreferences.Editor = Editor()
        override fun registerOnSharedPreferenceChangeListener(l: SharedPreferences.OnSharedPreferenceChangeListener?) = Unit
        override fun unregisterOnSharedPreferenceChangeListener(l: SharedPreferences.OnSharedPreferenceChangeListener?) = Unit

        private inner class Editor : SharedPreferences.Editor {
            private val pending = HashMap<String, Any?>()
            private val removals = HashSet<String>()

            override fun putString(key: String?, value: String?) = apply { if (key != null && value != null) pending[key] = value }
            override fun putStringSet(key: String?, values: MutableSet<String>?) = apply { if (key != null && values != null) pending[key] = values }
            override fun putInt(key: String?, value: Int) = apply { if (key != null) pending[key] = value }
            override fun putLong(key: String?, value: Long) = apply { if (key != null) pending[key] = value }
            override fun putFloat(key: String?, value: Float) = apply { if (key != null) pending[key] = value }
            override fun putBoolean(key: String?, value: Boolean) = apply { if (key != null) pending[key] = value }
            override fun remove(key: String?) = apply { if (key != null) removals.add(key) }

            override fun clear() = apply {
                values.keys.toList().forEach { removals.add(it) }
                pending.clear()
            }

            override fun commit(): Boolean {
                removals.forEach { values.remove(it) }
                values.putAll(pending)
                return commitReports
            }

            override fun apply() {
                commit()
            }
        }
    }

    /** The store `SecureStore` uses when the encrypted one cannot be opened; unused here but required by the opener. */
    private class NoopPrefs : SharedPreferences {
        override fun getAll(): MutableMap<String, *> = HashMap<String, Any?>()
        override fun getString(key: String?, defValue: String?): String? = defValue
        override fun getStringSet(key: String?, defValues: MutableSet<String>?): MutableSet<String>? = defValues
        override fun getInt(key: String?, defValue: Int): Int = defValue
        override fun getLong(key: String?, defValue: Long): Long = defValue
        override fun getFloat(key: String?, defValue: Float): Float = defValue
        override fun getBoolean(key: String?, defValue: Boolean): Boolean = defValue
        override fun contains(key: String?): Boolean = false
        override fun edit(): SharedPreferences.Editor = object : SharedPreferences.Editor {
            override fun putString(key: String?, value: String?) = this
            override fun putStringSet(key: String?, values: MutableSet<String>?) = this
            override fun putInt(key: String?, value: Int) = this
            override fun putLong(key: String?, value: Long) = this
            override fun putFloat(key: String?, value: Float) = this
            override fun putBoolean(key: String?, value: Boolean) = this
            override fun remove(key: String?) = this
            override fun clear() = this
            override fun commit(): Boolean = true
            override fun apply() = Unit
        }
        override fun registerOnSharedPreferenceChangeListener(l: SharedPreferences.OnSharedPreferenceChangeListener?) = Unit
        override fun unregisterOnSharedPreferenceChangeListener(l: SharedPreferences.OnSharedPreferenceChangeListener?) = Unit
    }
}
