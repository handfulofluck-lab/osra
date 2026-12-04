package com.familyshield.agent.sos

import android.content.Context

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
 */
object SosPendingStore {

    private const val PREFS = "osra_sos_pending"

    fun save(context: Context, queued: SosAlertCodec.Queued) {
        val key = queued.alert.dedupeKey ?: return
        val encoded = SosPendingRecord.encode(SosAlertCodec.encode(queued))
        val prefs = prefs(context)
        val ids = (prefs.getStringSet(SosPendingRecord.PENDING_KEYS, emptySet()) ?: emptySet()).toMutableSet()
        ids += key
        val editor = prefs.edit().putStringSet(SosPendingRecord.PENDING_KEYS, ids)
        // A re-save of the same tap replaces its fields: an older record must not leave stale keys.
        for (name in prefs.all.keys.filter { it.startsWith(prefix(key)) }) editor.remove(name)
        editor.putString(SosPendingRecord.indexKey(key), encoded.keys.joinToString(SosPendingRecord.SEP.toString()))
        for ((name, value) in encoded) editor.putString(SosPendingRecord.fieldKey(key, name), value)
        editor.apply()
    }

    /** Every tap still waiting for a server answer, oldest write first is not guaranteed — order is not needed. */
    fun pending(context: Context): List<SosAlertCodec.Queued> {
        val prefs = prefs(context)
        val ids = prefs.getStringSet(SosPendingRecord.PENDING_KEYS, emptySet()) ?: emptySet()
        return ids.mapNotNull { key ->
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
        val prefs = prefs(context)
        val ids = (prefs.getStringSet(SosPendingRecord.PENDING_KEYS, emptySet()) ?: emptySet()).toMutableSet()
        ids -= key
        val editor = prefs.edit().putStringSet(SosPendingRecord.PENDING_KEYS, ids)
        for (name in prefs.all.keys.filter { it.startsWith(prefix(key)) }) editor.remove(name)
        editor.apply()
    }

    /** The storage prefix of one tap's fields, including the separator so `sos:1` never matches `sos:12`. */
    private fun prefix(dedupeKey: String): String =
        "r${SosPendingRecord.SEP}$dedupeKey${SosPendingRecord.SEP}"

    private fun prefs(context: Context) =
        context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
}
