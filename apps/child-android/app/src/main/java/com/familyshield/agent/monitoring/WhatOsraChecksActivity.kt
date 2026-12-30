package com.familyshield.agent.monitoring

import android.content.Context
import android.content.Intent
import android.graphics.Color
import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.runtime.SideEffect
import androidx.core.view.WindowCompat
import com.familyshield.agent.R
import com.familyshield.agent.di.WorkerEntryPoint
import com.familyshield.agent.ui.pairing.OsraChecksPage
import com.familyshield.agent.ui.pairing.transparencyCardCopy
import com.familyshield.agent.ui.theme.OsraTheme
import dagger.hilt.android.EntryPointAccessors

/**
 * osra-security#219: a tap on the ongoing notice opens the same "What OSRA checks" card the first page shows, so the
 * child can read what runs and not only that it runs. Before pairing it opens OSRA Kids instead.
 */
class WhatOsraChecksActivity : ComponentActivity() {

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        val settings = EntryPointAccessors.fromApplication(applicationContext, WorkerEntryPoint::class.java).agentSettings()
        if (!settings.isSignAndUploadAllowedSync()) {
            packageManager.getLaunchIntentForPackage(packageName)?.let { startActivity(it) }
            finish()
            return
        }
        WindowCompat.setDecorFitsSystemWindows(window, false)
        // Up to Android 14 the theme paints both bars black, which hides the dark icons of the light page.
        @Suppress("DEPRECATION")
        window.statusBarColor = Color.TRANSPARENT
        @Suppress("DEPRECATION")
        window.navigationBarColor = Color.TRANSPARENT
        val card = transparencyCardCopy(this)
        val close = getString(R.string.c01_close)
        setContent {
            val darkTheme = isSystemInDarkTheme()
            SideEffect {
                val controller = WindowCompat.getInsetsController(window, window.decorView)
                controller.isAppearanceLightStatusBars = !darkTheme
                controller.isAppearanceLightNavigationBars = !darkTheme
            }
            OsraTheme.OsraTheme(darkTheme = darkTheme) { OsraChecksPage(card, close, onClose = ::finish) }
        }
    }

    companion object {
        fun intent(context: Context): Intent = Intent(context, WhatOsraChecksActivity::class.java)
            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP)
    }
}
