package com.familyshield.agent.setup

import android.app.Activity
import android.content.Context
import android.content.Intent
import android.graphics.Color
import android.icu.text.ListFormatter
import android.os.Bundle
import android.text.BidiFormatter
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.activity.result.contract.ActivityResultContract
import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.runtime.SideEffect
import androidx.core.view.WindowCompat
import com.familyshield.agent.R
import com.familyshield.agent.ui.disclosure.DisclosureCopy
import com.familyshield.agent.ui.disclosure.DisclosureScreen
import com.familyshield.agent.ui.theme.OsraTheme
import java.util.Locale

/**
 * ADR-0021 decision 6 (#442): the prominent disclosure shown before Accessibility, usage access, background location
 * and the web filter. It opens nothing itself. It returns the topic when the person taps Agree, and nothing otherwise, so a
 * caller can only reach Android's screen through [Contract]'s non-null result.
 *
 * Agreement is not stored and is nobody's consent on record, because a parent often sets up this phone: the screen shows every time one of these is about to be opened, also after a restart.
 * The one switch it leads to, whether app information is sent, is set by the caller ([AppInfoSharing]).
 */
class DisclosureActivity : ComponentActivity() {

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        setResult(RESULT_CANCELED)
        val topic = DisclosureTopic.fromName(intent.getStringExtra(EXTRA_TOPIC))
        if (topic == null) {
            finish()
            return
        }
        WindowCompat.setDecorFitsSystemWindows(window, false)
        // Up to Android 14 the theme paints both bars black, which hides the dark icons of the light page.
        @Suppress("DEPRECATION")
        window.statusBarColor = Color.TRANSPARENT
        @Suppress("DEPRECATION")
        window.navigationBarColor = Color.TRANSPARENT
        val copy = DisclosureCopy(
            title = getString(topic.titleRes),
            intro = getString(topic.introRes),
            points = topic.pointRes.map { getString(it) },
            closing = topic.closingRes?.let { getString(it) },
            names = topic.namesRes?.let { appNames(resources.getStringArray(it), resources.configuration.locales[0]) },
            paragraphs = topic.paragraphRes.map { getString(it) },
            privacyPolicy = PrivacyPolicyLink.label(this),
            whoAgrees = getString(R.string.disclosure_who_agrees),
            agree = getString(R.string.disclosure_agree),
            notNow = getString(R.string.disclosure_not_now),
        )
        setContent {
            val darkTheme = isSystemInDarkTheme()
            SideEffect {
                val controller = WindowCompat.getInsetsController(window, window.decorView)
                controller.isAppearanceLightStatusBars = !darkTheme
                controller.isAppearanceLightNavigationBars = !darkTheme
            }
            OsraTheme.OsraTheme(darkTheme = darkTheme) {
                DisclosureScreen(
                    copy = copy,
                    onAgree = {
                        setResult(RESULT_OK, Intent().putExtra(EXTRA_TOPIC, topic.name))
                        finish()
                    },
                    onNotNow = { finish() },
                    onPrivacyPolicy = { PrivacyPolicyLink.open(this) },
                )
            }
        }
    }

    /** Launches the disclosure; the result is the agreed topic, or null for Not now, Back and anything else. */
    class Contract : ActivityResultContract<DisclosureTopic, DisclosureTopic?>() {
        override fun createIntent(context: Context, input: DisclosureTopic): Intent =
            Intent(context, DisclosureActivity::class.java).putExtra(EXTRA_TOPIC, input.name)

        override fun parseResult(resultCode: Int, intent: Intent?): DisclosureTopic? =
            DisclosureTopic.agreed(resultCode == Activity.RESULT_OK, intent?.getStringExtra(EXTRA_TOPIC))
    }

    companion object {
        const val EXTRA_TOPIC = "disclosure_topic"

        /** Each name on its own, so that a list of Latin names runs from right to left in Arabic and Urdu too. */
        internal fun appNames(names: Array<String>, locale: Locale): String {
            val bidi = BidiFormatter.getInstance(locale)
            return ListFormatter.getInstance(locale).format(names.map { bidi.unicodeWrap(it) })
        }
    }
}
