package com.familyshield.agent.vpn

import android.content.Intent
import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.OnBackPressedCallback
import androidx.activity.compose.setContent
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawing
import androidx.compose.foundation.layout.windowInsetsPadding
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import com.familyshield.agent.R
import com.familyshield.agent.di.WorkerEntryPoint
import com.familyshield.agent.ui.theme.OsraTheme
import com.familyshield.agent.ui.theme.OsraTokens
import dagger.hilt.android.EntryPointAccessors

/**
 * #1051 way A: the OSRA block page for a blocked site whose page is in front in a browser — the video itself can
 * come from a shared server the DNS filter leaves open (`googlevideo.com`), so the page is covered instead.
 * Raised by [SiteBlockGuard] through AccessibilityMonitorService's `onAddressRead` hook (the address the app
 * already reads); never over SOS, a Ring or a Lock. Its words are existing localized strings — no new copy.
 *
 * Leaving: the child sees "Exit to Home screen" ([R.string.block_exit_home], the same button the app-block page
 * uses), and Back does what Home does (lead 8275957538): it goes to the launcher, never back to the blocked page.
 * The page lifts by itself when protection is paused or ended while it is up, and also when the parent unblocks
 * the site (or allows it) while the page is showing: the rule update is checked against the address that raised
 * the page and, when the site is no longer blocked, the page closes at once.
 */
class SiteBlockActivity : ComponentActivity() {

    /** The address-bar text that raised the page; the unblock check looks at the same text. */
    private var address: String? = null

    private var rulesListener: (() -> Unit)? = null

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        address = intent?.getStringExtra(EXTRA_ADDRESS)
        onBackPressedDispatcher.addCallback(this, object : OnBackPressedCallback(true) {
            override fun handleOnBackPressed() {
                // Back does what Home does: the blocked page behind is never reached again.
                goHome()
            }
        })
        setContent {
            OsraTheme.OsraTheme {
                SiteBlockScreen(onExit = ::goHome)
            }
        }
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        // singleTask: a newer address read arrives on this instance. Follow the page now in front.
        address = intent.getStringExtra(EXTRA_ADDRESS)
        dismissIfNoLongerBlocked()
    }

    override fun onStart() {
        super.onStart()
        val entry = runCatching {
            EntryPointAccessors.fromApplication(applicationContext, WorkerEntryPoint::class.java)
        }.getOrNull()
        if (entry != null) {
            val listener: () -> Unit = {
                runOnUiThread {
                    if (!isFinishing && !isDestroyed) dismissIfNoLongerBlocked()
                }
            }
            rulesListener = listener
            entry.ruleRepository().addRulesChangedListener(listener)
        }
        dismissIfNoLongerBlocked()
    }

    override fun onStop() {
        val listener = rulesListener
        rulesListener = null
        if (listener != null) {
            runCatching {
                EntryPointAccessors.fromApplication(applicationContext, WorkerEntryPoint::class.java)
                    .ruleRepository()
                    .removeRulesChangedListener(listener)
            }
        }
        super.onStop()
    }

    override fun onResume() {
        super.onResume()
        dismissIfNoLongerBlocked()
    }

    /**
     * The page goes by itself when nothing blocks this page any more: protection paused or ended, or the parent
     * unblocked the site (or allowed it) while the page is up. If the rule cannot be read, the page stays.
     */
    private fun dismissIfNoLongerBlocked() {
        if (isFinishing || isDestroyed) return
        val entry = runCatching {
            EntryPointAccessors.fromApplication(applicationContext, WorkerEntryPoint::class.java)
        }.getOrNull() ?: return
        val paused = runCatching { entry.consentState().isPaused() }.getOrDefault(false)
        if (paused) {
            finish()
            return
        }
        val shownAddress = address ?: return
        val stillBlocked = runCatching {
            SiteBlockPolicy.blockedRuleFor(shownAddress, entry.ruleRepository().cachedRules()) != null
        }.getOrDefault(true)
        if (!stillBlocked) finish()
    }

    private fun goHome() {
        val homeIntent = Intent(Intent.ACTION_MAIN).apply {
            addCategory(Intent.CATEGORY_HOME)
            flags = Intent.FLAG_ACTIVITY_NEW_TASK
        }
        runCatching { startActivity(homeIntent) }
        finish()
    }

    companion object {
        const val EXTRA_ADDRESS = "com.familyshield.agent.vpn.extra.SITE_BLOCK_ADDRESS"
    }
}

@Composable
internal fun SiteBlockScreen(onExit: () -> Unit) {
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
                Spacer(modifier = Modifier.height(spaces.md))
                TextButton(
                    onClick = onExit,
                    modifier = Modifier.heightIn(min = 48.dp),
                ) {
                    Text(
                        text = stringResource(R.string.block_exit_home),
                        style = MaterialTheme.typography.labelLarge,
                        color = palette.primary,
                        textAlign = TextAlign.Center,
                    )
                }
            }
        }
    }
}
