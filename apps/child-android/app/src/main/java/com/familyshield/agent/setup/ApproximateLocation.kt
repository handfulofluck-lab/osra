package com.familyshield.agent.setup

import android.content.Context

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

    fun isKept(context: Context): Boolean = prefs(context).getBoolean(KEY_KEPT, false)

    fun keep(context: Context) {
        prefs(context).edit().putBoolean(KEY_KEPT, true).commit()
    }

    fun clear(context: Context) {
        prefs(context).edit().clear().commit()
    }

    private const val PREFS = "osra_approximate_location"
    private const val KEY_KEPT = "kept"

    private fun prefs(context: Context) =
        context.applicationContext.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
}
