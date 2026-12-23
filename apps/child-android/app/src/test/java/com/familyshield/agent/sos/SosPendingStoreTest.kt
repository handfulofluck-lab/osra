package com.familyshield.agent.sos

import com.familyshield.agent.network.dto.AlertDto
import android.content.SharedPreferences
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import kotlin.concurrent.thread
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * #1507 (S2): the record index is one `Set` in one key, and two saves really can meet — the activity
 * writes at the tap while the worker writes the next hop. Codex reproduced the lost update on the JVM
 * at `78a30b1c`; this row drives the same interleaving through a gated in-memory
 * `SharedPreferences`, so the lock in [SosPendingStore] has a test that fails without it.
 *
 * Fault caught: drop the `synchronized` block around the read-modify-write and the first thread's key
 * is overwritten by the second one's snapshot.
 */
class SosPendingStoreTest {

    private fun queued(key: String) = SosAlertCodec.Queued(
        alert = AlertDto(
            childId = "child-1",
            deviceId = "dev-1",
            severity = "critical",
            category = "sos",
            title = "SOS from Pixel",
            body = "Your child pressed the SOS button",
            metadata = mapOf("deviceId" to "dev-1"),
            dedupeKey = key,
        ),
        tappedAtMs = 1_796_123_597_000L,
        retryIndex = 0,
    )

    @Test
    fun `two saves that interleave keep both taps`() {
        val prefs = GatedPrefs()
        val firstRead = CountDownLatch(1)
        val release = CountDownLatch(1)
        // Park the first save between "read the index" and "write the index", the window Codex used.
        prefs.gate = {
            firstRead.countDown()
            release.await(5, TimeUnit.SECONDS)
        }

        val first = thread { SosPendingStore.save(prefs, queued("sos:dev-1:1")) }
        assertTrue("the first save must reach the index read", firstRead.await(5, TimeUnit.SECONDS))

        val second = thread { SosPendingStore.save(prefs, queued("sos:dev-1:2")) }
        // Give the second save time to arrive at the store and wait for the lock.
        Thread.sleep(150)
        release.countDown()

        first.join(5_000)
        second.join(5_000)

        val keys = SosPendingStore.pending(prefs).mapNotNull { it.alert.dedupeKey }.toSet()
        assertEquals(setOf("sos:dev-1:1", "sos:dev-1:2"), keys)
    }

    /** #2030: "Your phone had no internet for too long" must not be said when it had. */
    @Test
    fun `a network seen while a tap waited is remembered for that tap only, until it is removed`() {
        val prefs = GatedPrefs()
        SosPendingStore.save(prefs, queued("sos:dev-1:1"))
        SosPendingStore.save(prefs, queued("sos:dev-1:2"))
        SosPendingStore.markInternet(prefs, "sos:dev-1:1")
        SosPendingStore.markInternet(prefs, "sos:dev-1:3")
        SosPendingStore.advance(prefs, queued("sos:dev-1:1").copy(retryIndex = 1))

        assertEquals(listOf(true, false, false), (1..3).map { SosPendingStore.hadInternet(prefs, "sos:dev-1:$it") })
        SosPendingStore.remove(prefs, "sos:dev-1:1")
        assertEquals(false, SosPendingStore.hadInternet(prefs, "sos:dev-1:1"))
    }

    @Test
    fun `a delivered tap is dropped and the other stays`() {
        val prefs = GatedPrefs()
        SosPendingStore.save(prefs, queued("sos:dev-1:1"))
        SosPendingStore.save(prefs, queued("sos:dev-1:2"))

        SosPendingStore.remove(prefs, "sos:dev-1:1")

        val keys = SosPendingStore.pending(prefs).mapNotNull { it.alert.dedupeKey }.toSet()
        assertEquals(setOf("sos:dev-1:2"), keys)
        assertTrue(
            "no field of the removed tap may survive",
            prefs.getAll().keys.none { it.startsWith("r${SosPendingRecord.SEP}sos:dev-1:1${SosPendingRecord.SEP}") },
        )
    }

    @Test
    fun `an older retry cannot rewind a saved tap`() {
        val prefs = GatedPrefs()
        val tap = queued("sos:dev-1:1")
        SosPendingStore.save(prefs, tap)
        SosPendingStore.advance(prefs, tap.copy(retryIndex = 3))
        SosPendingStore.advance(prefs, tap.copy(retryIndex = 2))
        SosPendingStore.save(prefs, tap)

        assertEquals(listOf(tap.copy(retryIndex = 3)), SosPendingStore.pending(prefs))
    }

    @Test
    fun `an in-flight retry cannot restore a delivered tap`() {
        val prefs = GatedPrefs()
        val tap = queued("sos:dev-1:1")
        SosPendingStore.save(prefs, tap)
        SosPendingStore.remove(prefs, "sos:dev-1:1")
        SosPendingStore.advance(prefs, tap.copy(retryIndex = 1))

        assertTrue(SosPendingStore.pending(prefs).isEmpty())
    }

    /** In-memory `SharedPreferences` whose first index read can be held open. */
    private class GatedPrefs : SharedPreferences {
        private val values = LinkedHashMap<String, Any?>()
        var gate: (() -> Unit)? = null

        override fun getAll(): MutableMap<String, *> = LinkedHashMap(values)

        override fun getString(key: String, defValue: String?): String? = values[key] as? String ?: defValue

        override fun getStringSet(key: String, defValues: Set<String>?): Set<String>? {
            @Suppress("UNCHECKED_CAST")
            val snapshot = (values[key] as? Set<String>)?.toSet() ?: defValues
            val gate = gate
            if (gate != null) {
                this.gate = null
                gate()
            }
            return snapshot
        }

        override fun getInt(key: String, defValue: Int): Int = values[key] as? Int ?: defValue
        override fun getLong(key: String, defValue: Long): Long = values[key] as? Long ?: defValue
        override fun getFloat(key: String, defValue: Float): Float = values[key] as? Float ?: defValue
        override fun getBoolean(key: String, defValue: Boolean): Boolean = values[key] as? Boolean ?: defValue
        override fun contains(key: String): Boolean = values.containsKey(key)
        override fun edit(): SharedPreferences.Editor = Editor()
        override fun registerOnSharedPreferenceChangeListener(
            listener: SharedPreferences.OnSharedPreferenceChangeListener,
        ) = Unit

        override fun unregisterOnSharedPreferenceChangeListener(
            listener: SharedPreferences.OnSharedPreferenceChangeListener,
        ) = Unit

        private inner class Editor : SharedPreferences.Editor {
            private val puts = LinkedHashMap<String, Any?>()
            private val removes = mutableSetOf<String>()
            private var clear = false

            override fun putString(key: String, value: String?) = apply { puts[key] = value }
            override fun putStringSet(key: String, values: MutableSet<String>?) = apply { puts[key] = values }
            override fun putInt(key: String, value: Int) = apply { puts[key] = value }
            override fun putLong(key: String, value: Long) = apply { puts[key] = value }
            override fun putFloat(key: String, value: Float) = apply { puts[key] = value }
            override fun putBoolean(key: String, value: Boolean) = apply { puts[key] = value }
            override fun remove(key: String) = apply { removes += key }
            override fun clear() = apply { clear = true }

            override fun commit(): Boolean {
                synchronized(values) {
                    if (clear) values.clear()
                    for (key in removes) values.remove(key)
                    values.putAll(puts)
                }
                return true
            }

            override fun apply() {
                commit()
            }
        }
    }
}
