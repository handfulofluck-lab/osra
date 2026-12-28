package com.familyshield.agent.setup

import android.content.Context
import android.content.Intent
import android.provider.Settings
import androidx.core.app.NotificationManagerCompat

/**
 * #2100: OSRA Kids' own notifications are asked for on their own, after their own sentence, never together with the
 * location. The setup stops for the question once; "Not now" and a no in Android's question are both an answer, and
 * the row stays in the list as recommended. The answer goes with the pairing ([clear]).
 */
object NotificationQuestion {
    /** [open]: still to be asked in this setup. A setup that was finished before is never reopened for it. */
    fun withAnswer(rows: List<OnboardingPolicy.Row>, open: Boolean): List<OnboardingPolicy.Row> = rows.map { row ->
        if (row.grant != OnboardingPolicy.Grant.NOTIFICATIONS) row else row.copy(required = row.granted || open)
    }

    /** Android answers "no" without showing anything once it stops asking; then only the settings page helps. */
    fun needsSettingsPage(
        granted: Boolean,
        answeredBefore: Boolean,
        couldExplainBefore: Boolean,
        couldExplainAfter: Boolean,
        answeredAfterMs: Long,
    ): Boolean = !granted && answeredBefore && !couldExplainBefore && !couldExplainAfter &&
        ApproximateLocation.noQuestionWasShown(answeredAfterMs)

    fun areOn(context: Context): Boolean = NotificationManagerCompat.from(context).areNotificationsEnabled()

    fun settingsIntent(context: Context): Intent =
        Intent(Settings.ACTION_APP_NOTIFICATION_SETTINGS).putExtra(Settings.EXTRA_APP_PACKAGE, context.packageName)

    fun isAnswered(context: Context): Boolean = prefs(context).getBoolean(KEY_ANSWERED, false)

    fun markAnswered(context: Context) {
        prefs(context).edit().putBoolean(KEY_ANSWERED, true).commit()
    }

    fun clear(context: Context) {
        prefs(context).edit().clear().commit()
    }

    private const val PREFS = "osra_notification_question"
    private const val KEY_ANSWERED = "answered"

    private fun prefs(context: Context) =
        context.applicationContext.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
}
