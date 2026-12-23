package com.familyshield.agent.setup

import android.content.SharedPreferences

/**
 * ADR-0076 (#1981): remembers which message preview disclosure was shown on this phone and passed.
 *
 * A tap shows that the notice was displayed and that someone went on. It is not the child's agreement: a parent often
 * sets up the phone, and a parent's consent stays the only basis (Karim, osra#617, 7993087753).
 *
 * The server's answer names the current disclosure with an opaque id, made from the pairing and the consent record in
 * force. A new pairing, or consent withdrawn and given again, is a new id. Then the old tap no longer counts, the
 * disclosure shows again, and no preview may be read before the new tap.
 *
 * Every doubt reads as "not passed": no id from the server, nothing stored, or a store that cannot be read.
 */
class PreviewDisclosure(private val prefs: SharedPreferences) {

    /** True only when exactly the disclosure the server names now was passed. */
    fun passed(currentId: String?): Boolean =
        !currentId.isNullOrEmpty() && runCatching { prefs.getString(KEY, null) }.getOrNull() == currentId

    /**
     * Stores that the notice was passed. [shownId] is the id that was current when the screen opened, not at the tap:
     * if it changed while the notice was open, the tap does not cover the new one and the screen shows again.
     * Returns whether that is on disk. One that a restart would lose does not count.
     */
    fun recordPassed(shownId: String?): Boolean {
        if (shownId.isNullOrEmpty()) return false
        if (runCatching { prefs.edit().putString(KEY, shownId).commit() }.getOrDefault(false)) return true
        // The refused write can still sit in memory and read as passed until the next restart.
        forget()
        return false
    }

    /** Drops the record, for an unpaired phone. */
    fun forget() {
        runCatching { prefs.edit().remove(KEY).commit() }
    }

    companion object {
        const val PREFS = "message_preview_disclosure"
        private const val KEY = "passed_id"
    }
}
