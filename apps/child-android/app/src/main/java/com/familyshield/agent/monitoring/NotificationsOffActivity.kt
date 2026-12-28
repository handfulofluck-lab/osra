package com.familyshield.agent.monitoring

import android.content.Context
import android.content.Intent
import android.graphics.Color
import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.runtime.SideEffect
import androidx.core.app.ActivityCompat
import androidx.core.view.WindowCompat
import com.familyshield.agent.R
import com.familyshield.agent.ui.disclosure.DisclosureCopy
import com.familyshield.agent.ui.disclosure.DisclosureScreen
import com.familyshield.agent.ui.theme.OsraTheme

/**
 * osra-security#219: what the child sees after OSRA Kids' notifications were turned off. "Not now" and Back always
 * work, so SOS and urgent help stay within reach.
 */
class NotificationsOffActivity : ComponentActivity() {

    private var rationaleBefore = false

    private val permission = registerForActivityResult(ActivityResultContracts.RequestPermission()) { granted ->
        if (MonitoringNoticePolicy.openSettingsAfterPrompt(granted, rationaleBefore, rationale())) openSettings()
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        rationaleBefore = savedInstanceState?.getBoolean(KEY_RATIONALE) ?: false
        WindowCompat.setDecorFitsSystemWindows(window, false)
        // Up to Android 14 the theme paints both bars black, which hides the dark icons of the light page.
        @Suppress("DEPRECATION")
        window.statusBarColor = Color.TRANSPARENT
        @Suppress("DEPRECATION")
        window.navigationBarColor = Color.TRANSPARENT
        val copy = DisclosureCopy(
            title = getString(R.string.notifications_off_title),
            intro = getString(R.string.notifications_off_body),
            points = emptyList(),
            closing = null,
            privacyPolicy = null,
            whoAgrees = null,
            agree = getString(R.string.c05_grant_notifications_button),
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
                DisclosureScreen(copy = copy, onAgree = ::ask, onNotNow = { finish() })
            }
        }
    }

    override fun onSaveInstanceState(outState: Bundle) {
        super.onSaveInstanceState(outState)
        outState.putBoolean(KEY_RATIONALE, rationaleBefore)
    }

    override fun onResume() {
        super.onResume()
        if (MonitoringNoticeWatch.check(this, "notifications screen")) finish()
    }

    private fun rationale(): Boolean =
        ActivityCompat.shouldShowRequestPermissionRationale(this, android.Manifest.permission.POST_NOTIFICATIONS)

    private fun ask() {
        if (MonitoringNotice.ask(this) == MonitoringNoticePolicy.Ask.SYSTEM_PROMPT) {
            rationaleBefore = rationale()
            permission.launch(android.Manifest.permission.POST_NOTIFICATIONS)
        } else {
            openSettings()
        }
    }

    private fun openSettings() {
        runCatching { startActivity(MonitoringNotice.settingsIntent(this)) }
    }

    companion object {
        private const val KEY_RATIONALE = "rationale_before"

        fun intent(context: Context): Intent = Intent(context, NotificationsOffActivity::class.java)
            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP)
    }
}
