package com.familyshield.agent.setup

import android.Manifest
import android.content.Context
import android.content.pm.PackageManager
import androidx.core.content.ContextCompat
import com.familyshield.agent.data.AgentSettings
import com.familyshield.agent.security.TamperAlertWorker

/**
 * #2100: since Android 12 the location question has a second choice, "Approximate". The app works with it, but Locate
 * then shows a wide area. So the location step stays open once, says so, and offers the exact location again or
 * "Keep approximate location"; the answer belongs to the pairing and goes with it ([clear]).
 */
object ApproximateLocation {
    /** True only when nothing but the choice is open: "Allow all the time" is still asked for first. */
    fun isOnlyApproximate(hasFine: Boolean, hasCoarse: Boolean): Boolean = hasCoarse && !hasFine

    /** The location row counts as done once the exact location is there or the approximate one was chosen knowingly. */
    fun withChoice(rows: List<OnboardingPolicy.Row>, onlyApproximate: Boolean, kept: Boolean): List<OnboardingPolicy.Row> =
        rows.map { row ->
            if (row.grant != OnboardingPolicy.Grant.LOCATION) row
            else row.copy(granted = row.granted && (!onlyApproximate || kept))
        }

    /**
     * Android stops showing its question after two refusals and answers "no" at once. Then only the app's page in
     * Settings has the switch. [couldExplainBefore] and [couldExplainAfter] are `shouldShowRequestPermissionRationale`:
     * false on both sides of a "no" means that no question was on the screen, or that somebody went back without an
     * answer. Only the time tells the two apart ([noQuestionWasShown]).
     */
    fun needsAppInfoPage(
        wasOnlyApproximate: Boolean,
        hasFineNow: Boolean,
        couldExplainBefore: Boolean,
        couldExplainAfter: Boolean,
        answeredAfterMs: Long,
    ): Boolean = wasOnlyApproximate && !hasFineNow && !couldExplainBefore && !couldExplainAfter &&
        noQuestionWasShown(answeredAfterMs)

    /** Android's own "no" comes back at once; a person needs longer to read the question and go back. */
    fun noQuestionWasShown(answeredAfterMs: Long): Boolean = answeredAfterMs < 1_000L

    /** "Keep approximate location" was chosen, and the exact location was not switched off since. */
    fun isKept(context: Context): Boolean =
        prefs(context).getBoolean(KEY_KEPT, false) && !isSwitchedOff(context)

    /** The exact location was on after the setup and is off now. Only the exact location ends this. */
    fun isSwitchedOff(context: Context): Boolean = prefs(context).getLong(KEY_SWITCHED_OFF_AT, 0L) > 0L

    /**
     * Remembers whether the exact location was seen after the setup, and calls [tellParent] once when only the
     * approximate one is left. A family that chose approximate during the setup never had the exact one here, so
     * nobody is told. The time is stored before [tellParent] and the mark after it: a stop in between repeats the
     * same time, and the server keeps one alert for it.
     */
    fun watch(context: Context, hasFine: Boolean, hasCoarse: Boolean, nowMs: Long, tellParent: (Long) -> Unit) {
        synchronized(this) {
            val stored = prefs(context)
            if (hasFine) {
                val upToDate = stored.getBoolean(KEY_EXACT_SEEN, false) && !stored.contains(KEY_SWITCHED_OFF_AT) &&
                    !stored.contains(KEY_KEPT)
                if (!upToDate) stored.edit().clear().putBoolean(KEY_EXACT_SEEN, true).commit()
                return
            }
            if (!isOnlyApproximate(hasFine, hasCoarse) || !stored.getBoolean(KEY_EXACT_SEEN, false)) return
            if (stored.getBoolean(KEY_PARENT_TOLD, false)) return
            val since = stored.getLong(KEY_SWITCHED_OFF_AT, 0L).takeIf { it > 0L } ?: nowMs
            if (!stored.edit().putLong(KEY_SWITCHED_OFF_AT, since).commit()) return
            tellParent(since)
            stored.edit().putBoolean(KEY_PARENT_TOLD, true).commit()
        }
    }

    /** [watch] for a paired phone whose setup was completed once. Called with the other permission checks. */
    suspend fun check(context: Context, settings: AgentSettings) {
        if (!settings.isSignAndUploadAllowed()) return
        val deviceId = settings.deviceId()
        SetupCompletionStore.seedUpgradeLatchIfNeeded(context, deviceId)
        if (!SetupCompletionStore.isCompletedForDevice(context, deviceId)) return
        watch(
            context,
            hasFine = holds(context, Manifest.permission.ACCESS_FINE_LOCATION),
            hasCoarse = holds(context, Manifest.permission.ACCESS_COARSE_LOCATION),
            nowMs = System.currentTimeMillis(),
        ) { since ->
            TamperAlertWorker.enqueue(context, TamperAlertWorker.TYPE_PRECISE_LOCATION_OFF, eventAtMs = since)
        }
    }

    fun keep(context: Context) {
        prefs(context).edit().putBoolean(KEY_KEPT, true).commit()
    }

    fun clear(context: Context) {
        prefs(context).edit().clear().commit()
    }

    private const val PREFS = "osra_approximate_location"
    private const val KEY_KEPT = "kept"
    private const val KEY_EXACT_SEEN = "exact_seen"
    private const val KEY_SWITCHED_OFF_AT = "switched_off_at_ms"
    private const val KEY_PARENT_TOLD = "parent_told"

    private fun holds(context: Context, permission: String) =
        ContextCompat.checkSelfPermission(context, permission) == PackageManager.PERMISSION_GRANTED

    private fun prefs(context: Context) =
        context.applicationContext.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
}
