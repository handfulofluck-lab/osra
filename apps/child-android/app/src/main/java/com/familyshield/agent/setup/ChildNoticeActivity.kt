package com.familyshield.agent.setup

import android.content.Context
import android.content.Intent
import android.graphics.Color
import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.compose.BackHandler
import androidx.activity.compose.setContent
import androidx.annotation.RawRes
import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.SideEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.text.style.TextDirection
import androidx.core.view.WindowCompat
import com.familyshield.agent.R
import com.familyshield.agent.ui.disclosure.DisclosureCopy
import com.familyshield.agent.ui.disclosure.DisclosureScreen
import com.familyshield.agent.ui.theme.OsraTheme

/**
 * #1374: shows the child the notice of the legal pack, on the disclosure layout (#442). It asks for nothing: the
 * child can close it on the first page, and Child home opens it again at any time.
 */
class ChildNoticeActivity : ComponentActivity() {

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        val teen = intent.getBooleanExtra(EXTRA_TEEN, false)
        val pages = ChildNotice.pages(raw(R.raw.child_notice), raw(R.raw.child_notice_teen), teen)
        WindowCompat.setDecorFitsSystemWindows(window, false)
        // Up to Android 14 the theme paints both bars black, which hides the dark icons of the light page.
        @Suppress("DEPRECATION")
        window.statusBarColor = Color.TRANSPARENT
        @Suppress("DEPRECATION")
        window.navigationBarColor = Color.TRANSPARENT
        setContent {
            val darkTheme = isSystemInDarkTheme()
            SideEffect {
                val controller = WindowCompat.getInsetsController(window, window.decorView)
                controller.isAppearanceLightStatusBars = !darkTheme
                controller.isAppearanceLightNavigationBars = !darkTheme
            }
            var page by rememberSaveable { mutableIntStateOf(0) }
            val last = page == pages.lastIndex
            LaunchedEffect(page) {
                ChildNoticeStore.recordDisplayed(this@ChildNoticeActivity, teenPage = teen && last)
                ChildNoticeReminder.cancel(this@ChildNoticeActivity)
            }
            BackHandler(enabled = page > 0) { page -= 1 }
            OsraTheme.OsraTheme(darkTheme = darkTheme) {
                // A new page starts at the top.
                key(page) {
                    DisclosureScreen(
                        copy = DisclosureCopy(
                            title = getString(R.string.child_notice_title),
                            intro = pages[page].first(),
                            points = emptyList(),
                            closing = pages[page].drop(1).joinToString("\n\n").ifEmpty { null },
                            whoAgrees = null,
                            agree = getString(if (last) R.string.c01_close else R.string.c01_next_label),
                            notNow = getString(if (page == 0) R.string.c01_close else R.string.setup_back),
                            // English words also on a right-to-left phone, until a translation is approved.
                            wordsDirection = TextDirection.Ltr,
                        ),
                        onAgree = { if (last) finish() else page += 1 },
                        onNotNow = { if (page == 0) finish() else page -= 1 },
                    )
                }
            }
        }
    }

    private fun raw(@RawRes id: Int): String = resources.openRawResource(id).bufferedReader().use { it.readText() }

    companion object {
        private const val EXTRA_TEEN = "teen"

        fun intent(context: Context, teen: Boolean): Intent =
            Intent(context, ChildNoticeActivity::class.java).putExtra(EXTRA_TEEN, teen)
    }
}
