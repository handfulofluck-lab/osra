package com.familyshield.agent.sos

import android.content.Context
import android.content.SharedPreferences

/**
 * #1507 (S2, child 1499, 4 Dec): a durable copy of every SOS that is still waiting for delivery.
 *
 * WorkManager owns live retries. This copy lets [SosPendingRequeue] recover a tap if the
 * scheduler loses its job, even after the process dies.
 *
 * Writes are synchronous and called from IO so the record reaches disk before scheduling.
 *
 * **Every mutation holds one lock, read-modify-write included.** The index is a `Set` in one key, and
 * the activity's save can run at the same moment as the worker's save for the next hop; without the
 * lock the second write overwrites the first one's key and a tap disappears (Codex, 13:13 4 Dec,
 * reproduced on the JVM). The `SharedPreferences` overloads exist so that interleaving is testable
 * without Android — `SosPendingStoreTest` drives them with a gated in-memory double.
 */
object SosPendingStore {

    private const val PREFS = "osra_sos_pending"

    /** One lock for the whole process: SharedPreferences itself is process-local, so this is enough. */
    private val lock = Any()

    fun save(context: Context, queued: SosAlertCodec.Queued) = save(prefs(context), queued)

    internal fun save(prefs: SharedPreferences, queued: SosAlertCodec.Queued) =
        update(prefs, queued, advancing = false)

    fun advance(context: Context, queued: SosAlertCodec.Queued) = advance(prefs(context), queued)

    internal fun advance(prefs: SharedPreferences, queued: SosAlertCodec.Queued) =
        update(prefs, queued, advancing = true)

    private fun update(prefs: SharedPreferences, queued: SosAlertCodec.Queued, advancing: Boolean) {
        val key = queued.alert.dedupeKey ?: return
        val encoded = SosPendingRecord.encode(SosAlertCodec.encode(queued))
        synchronized(lock) {
            val ids = (prefs.getStringSet(SosPendingRecord.PENDING_KEYS, emptySet()) ?: emptySet()).toMutableSet()
            if (advancing) {
                val current = if (key in ids) read(prefs, key) else null
                if (current == null || queued.retryIndex <= current.retryIndex) return
            } else if (!ids.add(key) && (read(prefs, key)?.retryIndex ?: 0) > 0) {
                return // Its retries have begun. Before that, the alert after the countdown replaces the saved press.
            }
            val editor = prefs.edit().putStringSet(SosPendingRecord.PENDING_KEYS, ids)
            // A re-save of the same tap replaces its fields: an older record must not leave stale keys.
            for (name in prefs.all.keys.filter { it.startsWith(prefix(key)) }) editor.remove(name)
            editor.putString(
                SosPendingRecord.indexKey(key),
                encoded.keys.joinToString(SosPendingRecord.SEP.toString()),
            )
            for ((name, value) in encoded) editor.putString(SosPendingRecord.fieldKey(key, name), value)
            check(editor.commit()) { "Could not persist pending SOS" }
        }
    }

    /** Every tap still waiting for a server answer; order is not needed. */
    fun pending(context: Context): List<SosAlertCodec.Queued> = pending(prefs(context))

    internal fun pending(prefs: SharedPreferences): List<SosAlertCodec.Queued> = synchronized(lock) {
        val ids = prefs.getStringSet(SosPendingRecord.PENDING_KEYS, emptySet()) ?: emptySet()
        ids.mapNotNull { key -> read(prefs, key) }
    }

    private fun read(prefs: SharedPreferences, key: String): SosAlertCodec.Queued? {
        val names = prefs.getString(SosPendingRecord.indexKey(key), null) ?: return null
        val stored = names.split(SosPendingRecord.SEP).filter { it.isNotEmpty() }.mapNotNull { name ->
            prefs.getString(SosPendingRecord.fieldKey(key, name), null)?.let { name to it }
        }.toMap()
        return SosAlertCodec.decode(SosPendingRecord.decode(stored))
    }

    fun remove(context: Context, dedupeKey: String?) {
        val key = dedupeKey ?: return
        remove(prefs(context), key)
    }

    internal fun remove(prefs: SharedPreferences, dedupeKey: String) = synchronized(lock) {
        val ids = (prefs.getStringSet(SosPendingRecord.PENDING_KEYS, emptySet()) ?: emptySet()).toMutableSet()
        ids -= dedupeKey
        val editor = prefs.edit().putStringSet(SosPendingRecord.PENDING_KEYS, ids)
        for (name in prefs.all.keys.filter { it.startsWith(prefix(dedupeKey)) }) editor.remove(name)
        check(editor.commit()) { "Could not clear pending SOS" }
    }

    /** The storage prefix of one tap's fields, including the separator so `sos:1` never matches `sos:12`. */
    private fun prefix(dedupeKey: String): String =
        "r${SosPendingRecord.SEP}$dedupeKey${SosPendingRecord.SEP}"

    private fun prefs(context: Context) =
        context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
}
