package com.familyshield.agent.sos

import android.content.Context
import android.content.SharedPreferences

/**
 * #1507 (S2, child 1499, 4 Dec): a durable copy of every SOS that is still waiting for delivery.
 *
 * Why this exists: the retry chain lives in WorkManager, and a MIUI force-stop removes the app's
 * jobs. The tap at 14:33 enqueued correctly (`handoff=queue queued=true`) and the job then never ran
 * even after the network returned, because nothing outside JobScheduler held the alert. This store
 * does, and [SosPendingRequeue] hands it back to WorkManager on the next app start or boot.
 *
 * Plain SharedPreferences, the same pattern as [com.familyshield.agent.location.LocationOffState]:
 * small, synchronous enough for a tap, and it survives the process that wrote it.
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

    internal fun save(prefs: SharedPreferences, queued: SosAlertCodec.Queued) {
        val key = queued.alert.dedupeKey ?: return
        val encoded = SosPendingRecord.encode(SosAlertCodec.encode(queued))
        synchronized(lock) {
            val ids = (prefs.getStringSet(SosPendingRecord.PENDING_KEYS, emptySet()) ?: emptySet()).toMutableSet()
            ids += key
            val editor = prefs.edit().putStringSet(SosPendingRecord.PENDING_KEYS, ids)
            // A re-save of the same tap replaces its fields: an older record must not leave stale keys.
            for (name in prefs.all.keys.filter { it.startsWith(prefix(key)) }) editor.remove(name)
            editor.putString(
                SosPendingRecord.indexKey(key),
                encoded.keys.joinToString(SosPendingRecord.SEP.toString()),
            )
            for ((name, value) in encoded) editor.putString(SosPendingRecord.fieldKey(key, name), value)
            editor.apply()
        }
    }

    /** Every tap still waiting for a server answer; order is not needed. */
    fun pending(context: Context): List<SosAlertCodec.Queued> = pending(prefs(context))

    internal fun pending(prefs: SharedPreferences): List<SosAlertCodec.Queued> = synchronized(lock) {
        val ids = prefs.getStringSet(SosPendingRecord.PENDING_KEYS, emptySet()) ?: emptySet()
        ids.mapNotNull { key ->
            val names = prefs.getString(SosPendingRecord.indexKey(key), null) ?: return@mapNotNull null
            val stored = names.split(SosPendingRecord.SEP).filter { it.isNotEmpty() }.mapNotNull { name ->
                prefs.getString(SosPendingRecord.fieldKey(key, name), null)?.let { name to it }
            }.toMap()
            // A record that no longer decodes is dropped rather than posted half-built.
            SosAlertCodec.decode(SosPendingRecord.decode(stored))
        }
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
        editor.apply()
    }

    /** The storage prefix of one tap's fields, including the separator so `sos:1` never matches `sos:12`. */
    private fun prefix(dedupeKey: String): String =
        "r${SosPendingRecord.SEP}$dedupeKey${SosPendingRecord.SEP}"

    private fun prefs(context: Context) =
        context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
}
