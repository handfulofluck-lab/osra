package com.familyshield.agent.vpn

import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.OnBackPressedCallback
import androidx.activity.compose.setContent
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawing
import androidx.compose.foundation.layout.windowInsetsPadding
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.style.TextAlign
import com.familyshield.agent.R
import com.familyshield.agent.di.WorkerEntryPoint
import com.familyshield.agent.ui.theme.OsraTheme
import com.familyshield.agent.ui.theme.OsraTokens
import dagger.hilt.android.EntryPointAccessors

/**
 * #1051 way A: the OSRA block page for a blocked site whose page is in front in a browser — the video itself can
 * come from a shared server the DNS filter leaves open (`googlevideo.com`), so the page is covered instead.
 * Raised by [SiteBlockGuard] through AccessibilityMonitorService's `onAddressRead` hook (the address the app
 * already reads); never over SOS, a Ring or a Lock. Its words are the existing localized `site_page_blocked`
 * string — no new copy. Back is swallowed so the browser page stays behind it; Home leaves as any screen does.
 * The page lifts by itself when protection is paused or ended while it is up.
 */
class SiteBlockActivity : ComponentActivity() {

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        onBackPressedDispatcher.addCallback(this, object : OnBackPressedCallback(true) {
            override fun handleOnBackPressed() {
                // The browser page behind is still a blocked site: Back does not return to it.
            }
        })
        setContent {
            OsraTheme.OsraTheme {
                SiteBlockScreen()
            }
        }
    }

    override fun onResume() {
        super.onResume()
        // Protection paused or ended while the page was up: nothing is blocked now, so the page goes.
        val paused = runCatching {
            EntryPointAccessors.fromApplication(applicationContext, WorkerEntryPoint::class.java)
                .consentState()
                .isPaused()
        }.getOrDefault(false)
        if (paused) finish()
    }
}

@Composable
internal fun SiteBlockScreen() {
    val palette = OsraTheme.LocalOsraPalette.current
    val spaces = OsraTokens.spaces
    Surface(
        modifier = Modifier.fillMaxSize(),
        color = palette.page,
        contentColor = palette.ink,
    ) {
        Box(
            modifier = Modifier
                .fillMaxSize()
                .windowInsetsPadding(WindowInsets.safeDrawing),
        ) {
            Column(
                modifier = Modifier
                    .fillMaxSize()
                    .padding(horizontal = spaces.lg, vertical = spaces.xl),
                verticalArrangement = Arrangement.Center,
                horizontalAlignment = Alignment.CenterHorizontally,
            ) {
                Text(
                    text = stringResource(R.string.site_page_blocked),
                    style = MaterialTheme.typography.headlineSmall,
                    color = palette.ink,
                    textAlign = TextAlign.Center,
                )
            }
        }
    }
}
