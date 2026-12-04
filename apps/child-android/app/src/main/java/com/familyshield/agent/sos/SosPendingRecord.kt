package com.familyshield.agent.sos

/**
 * #1507 (S2, child 1499, 4 Dec): the queued SOS flattened for durable storage.
 *
 * WorkManager's own database is the queue, and on MIUI a force-stop drops every job the app owns —
 * after that there is nothing left to retry, which is exactly what the 14:33 tap showed: the worker
 * never ran and no copy of the alert survived outside JobScheduler. This record is that copy.
 *
 * Pure and JVM-tested: [SosPendingStore] only moves these strings in and out of SharedPreferences,
 * so the part that can corrupt an SOS is testable without Android.
 *
 * Tags keep the codec's own types intact (`SosAlertCodec.encode` carries Strings, an Int and a
 * Long). The separator is a control character no field value, key or bundle id can contain, so a
 * value with commas, dots or newlines survives untouched.
 */
object SosPendingRecord {

    /** Field separator. `\u0001` never appears in a package name, a title, or a codec key. */
    const val SEP: Char = '\u0001'

    /** One codec field, prefixed with its type tag so decode restores the original type. */
    fun encode(values: Map<String, Any>): Map<String, String> =
        values.entries.associate { (name, value) ->
            name to when (value) {
                is Long -> "l$SEP$value"
                is Int -> "i$SEP$value"
                is String -> "s$SEP$value"
                // The codec emits Strings, one Int and one Long; anything else is stringified rather
                // than dropped, so an alert is never made unreadable by an unexpected type.
                else -> "s$SEP$value"
            }
        }

    /** Inverse of [encode]; an entry with no type tag is skipped rather than guessed at. */
    fun decode(stored: Map<String, String>): Map<String, Any> =
        stored.entries.mapNotNull { (name, tagged) ->
            val at = tagged.indexOf(SEP)
            if (at <= 0) return@mapNotNull null
            val text = tagged.substring(at + 1)
            val value: Any? = when (tagged.substring(0, at)) {
                "l" -> text.toLongOrNull()
                "i" -> text.toIntOrNull()
                else -> text
            }
            if (value == null) null else name to value
        }.toMap()

    /** The storage key of one field, namespaced so two taps on one phone never share a slot. */
    fun fieldKey(dedupeKey: String, name: String): String = "r$SEP$dedupeKey$SEP$name"

    /** The names of the fields stored for this tap. */
    fun indexKey(dedupeKey: String): String = "r$SEP$dedupeKey$SEP#fields"

    /** The one prefs key that lists every tap still waiting for delivery. */
    const val PENDING_KEYS: String = "pending"
}
