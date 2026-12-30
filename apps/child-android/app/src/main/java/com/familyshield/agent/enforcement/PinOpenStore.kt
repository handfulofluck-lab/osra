package com.familyshield.agent.enforcement

import android.annotation.SuppressLint
import android.content.Context
import android.content.SharedPreferences
import org.json.JSONArray
import org.json.JSONObject

/**
 * osra#2248: the running time after a parent PIN, and what the server must still hear about it. Both are in one file, so
 * a choice and its report are stored together or not at all.
 *
 * Plain preferences like [LockState]: times and ids, no secret, and readable before any encrypted store is open.
 * `AgentSettings.clearPairing` clears it, so nothing here ever reaches another family.
 */
object PinOpenStore {

    /** One report. [id] is that of the opening, also when it says that the time is over ([locked] not null). */
    data class Report(
        val id: String,
        val atElapsedMs: Long,
        val bootCount: Int?,
        val openMinutes: Int? = null,
        val locked: Boolean? = null,
    ) {
        val isUnlock: Boolean get() = locked == null
    }

    private const val PREFS = "osra_pin_open"
    private const val KEY_OPENING = "opening"
    private const val KEY_REPORTS = "reports"

    fun stored(context: Context): PinOpenTime.Stored = PinOpenTime.decode(prefs(context).getString(KEY_OPENING, null))

    /** Oldest first. An unreadable list is an empty one: a report must never keep a Lock away for ever. */
    fun reports(context: Context): List<Report> = runCatching {
        val list = JSONArray(prefs(context).getString(KEY_REPORTS, null) ?: "[]")
        (0 until list.length()).map { i ->
            with(list.getJSONObject(i)) {
                Report(
                    id = getString("id"),
                    atElapsedMs = getLong("at"),
                    bootCount = if (has("boot")) getInt("boot") else null,
                    openMinutes = if (has("minutes")) getInt("minutes") else null,
                    locked = if (has("locked")) getBoolean("locked") else null,
                )
            }
        }
    }.getOrDefault(emptyList())

    /** The parent's choice: [opening] is null when it has no end. False when the phone could not store it. */
    fun open(context: Context, opening: PinOpenTime.Opening?, report: Report): Boolean =
        write(context, opening?.let(PinOpenTime::encode), reports(context) + report)

    /** The time is over. [report] is null when the record could not be read and so has no id. */
    fun finish(context: Context, report: Report?): Boolean =
        write(context, null, reports(context) + listOfNotNull(report))

    /** The parent's last word changed what is left of the time. */
    fun keep(context: Context, stored: PinOpenTime.Stored): Boolean = when (stored) {
        PinOpenTime.Stored.Nothing -> write(context, null, reports(context))
        PinOpenTime.Stored.Unreadable -> true
        is PinOpenTime.Stored.Running -> write(context, PinOpenTime.encode(stored.opening), reports(context))
    }

    fun remove(context: Context, report: Report): Boolean =
        write(context, prefs(context).getString(KEY_OPENING, null), reports(context) - report)

    @SuppressLint("ApplySharedPref")
    @Synchronized
    fun clear(context: Context) {
        prefs(context).edit().clear().commit()
    }

    /** Android keeps a refused write in memory, so the old values are put back there. */
    @Synchronized
    private fun write(context: Context, opening: String?, reports: List<Report>): Boolean {
        val prefs = prefs(context)
        val before = prefs.getString(KEY_OPENING, null) to prefs.getString(KEY_REPORTS, null)
        val stored = prefs.edit().put(opening, encode(reports)).commit()
        if (!stored) prefs.edit().put(before.first, before.second).apply()
        return stored
    }

    private fun SharedPreferences.Editor.put(opening: String?, reports: String?) =
        putString(KEY_OPENING, opening).putString(KEY_REPORTS, reports)

    private fun encode(reports: List<Report>): String? = if (reports.isEmpty()) {
        null
    } else {
        JSONArray(
            reports.map { report ->
                JSONObject().put("id", report.id).put("at", report.atElapsedMs)
                    .putOpt("boot", report.bootCount).putOpt("minutes", report.openMinutes).putOpt("locked", report.locked)
            },
        ).toString()
    }

    private fun prefs(context: Context) = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
}
