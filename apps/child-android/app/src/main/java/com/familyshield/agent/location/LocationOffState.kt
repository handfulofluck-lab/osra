package com.familyshield.agent.location

import android.content.Context
import android.location.LocationManager
import androidx.core.location.LocationManagerCompat

/**
 * Persisted state for #1438 (child device location services turned off).
 *
 * Stored in plain SharedPreferences (same pattern as [com.familyshield.agent.enforcement.LockState])
 * so [LocationOffController], [com.familyshield.agent.services.AccessibilityMonitorService],
 * [com.familyshield.agent.services.LocationService], and [LocationOffBlockActivity] share one
 * durable source of truth across process restarts and simultaneous broadcasts.
 */
object LocationOffState {
    private const val PREFS = "osra_location_off_state"
    private const val KEY_IS_OFF = "is_off"
    private const val KEY_OFF_AT_MS = "off_at_ms"
    private const val KEY_RESTORED_AT_MS = "restored_at_ms"

    fun isActive(context: Context): Boolean =
        prefs(context).getBoolean(KEY_IS_OFF, false)

    fun offAtMs(context: Context): Long =
        prefs(context).getLong(KEY_OFF_AT_MS, 0L)

    fun restoredAtMs(context: Context): Long =
        prefs(context).getLong(KEY_RESTORED_AT_MS, 0L)

    fun markTurnedOff(context: Context, eventAtMs: Long) {
        prefs(context).edit()
            .putBoolean(KEY_IS_OFF, true)
            .putLong(KEY_OFF_AT_MS, eventAtMs)
            .apply()
    }

    fun markTurnedBackOn(context: Context, eventAtMs: Long) {
        prefs(context).edit()
            .putBoolean(KEY_IS_OFF, false)
            .putLong(KEY_RESTORED_AT_MS, eventAtMs)
            .apply()
    }

    /** Clears the latch without firing a recovery alert (unpair, incomplete setup, consent pause). */
    fun clear(context: Context) {
        prefs(context).edit()
            .putBoolean(KEY_IS_OFF, false)
            .remove(KEY_OFF_AT_MS)
            .apply()
    }

    /**
     * Authoritative OS-level Location toggle check (`LocationManagerCompat.isLocationEnabled`).
     * Defaults to `true` only if the system service itself cannot be read so a broken service lookup
     * cannot lock out a phone falsely.
     */
    fun isSystemLocationEnabled(context: Context): Boolean {
        val manager = context.getSystemService(LocationManager::class.java) ?: return true
        return runCatching { LocationManagerCompat.isLocationEnabled(manager) }.getOrDefault(true)
    }

    private fun prefs(context: Context) =
        context.applicationContext.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
}
