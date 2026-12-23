package com.familyshield.agent.setup

import android.content.SharedPreferences

/**
 * ADR-0076 (#1981): remembers which message preview disclosure the child agreed to.
 *
 * The server's answer names the current disclosure with an opaque id, made from the pairing and the consent record in
 * force. A new pairing, or consent withdrawn and given again, is a new id. Then the old agreement no longer counts, the
 * disclosure shows again, and no preview may be read before the new tap.
 *
 * Every doubt reads as "not agreed": no id from the server, nothing stored, or a store that cannot be read.
 */
class PreviewDisclosure(private val prefs: SharedPreferences) {

    /** True only when the child agreed to exactly the disclosure the server names now. */
    fun agreed(currentId: String?): Boolean =
        !currentId.isNullOrEmpty() && runCatching { prefs.getString(KEY, null) }.getOrNull() == currentId

    /**
     * Stores an agreement. [shownId] is the id that was current when the screen opened, not when the child tapped:
     * if it changed while the child was reading, the tap does not cover the new one and the screen shows again.
     * Returns whether the agreement is on disk. One that a restart would lose does not count.
     */
    fun recordAgreement(shownId: String?): Boolean {
        if (shownId.isNullOrEmpty()) return false
        if (runCatching { prefs.edit().putString(KEY, shownId).commit() }.getOrDefault(false)) return true
        // The refused write can still sit in memory and read as agreed until the next restart.
        forget()
        return false
    }

    /** Drops the agreement, for an unpaired phone. */
    fun forget() {
        runCatching { prefs.edit().remove(KEY).commit() }
    }

    companion object {
        const val PREFS = "message_preview_disclosure"
        private const val KEY = "agreed_id"
    }
}
