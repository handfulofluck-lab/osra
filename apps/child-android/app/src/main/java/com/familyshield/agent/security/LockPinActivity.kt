package com.familyshield.agent.security

import android.graphics.Color
import androidx.activity.compose.setContent
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawing
import androidx.compose.foundation.layout.windowInsetsPadding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.SideEffect
import androidx.compose.runtime.mutableStateOf
import androidx.compose.ui.Modifier
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextDirection
import androidx.compose.ui.unit.dp
import androidx.core.view.WindowCompat
import com.familyshield.agent.R
import com.familyshield.agent.di.WorkerEntryPoint
import com.familyshield.agent.enforcement.PinOpenTime.Choice
import com.familyshield.agent.ui.theme.OsraTheme
import dagger.hilt.android.EntryPointAccessors

/**
 * osra#2024 and osra#2248: the parent PIN on the closed screen, and after the right one the question how long the phone
 * stays open. Same PIN, same count of wrong tries and no screenshots, like every gate.
 *
 * It lies in the closed screen's own task: every way out without a choice closes onto the closed screen, never Home. The
 * PIN opens only what the Lock closed, so it gives no grace for protected settings.
 */
class LockPinActivity : TamperGuardActivity() {

    private val notStored = mutableStateOf(false)

    override val lockGate: Boolean = true

    override fun onPinVerified(): Boolean {
        // The page draws behind the bars, or their dark icons would lie on Android's black strip.
        WindowCompat.setDecorFitsSystemWindows(window, false)
        @Suppress("DEPRECATION")
        window.statusBarColor = Color.TRANSPARENT
        @Suppress("DEPRECATION")
        window.navigationBarColor = Color.TRANSPARENT
        setContent {
            val darkTheme = isSystemInDarkTheme()
            SideEffect {
                val bars = WindowCompat.getInsetsController(window, window.decorView)
                bars.isAppearanceLightStatusBars = !darkTheme
                bars.isAppearanceLightNavigationBars = !darkTheme
            }
            OsraTheme.OsraTheme(darkTheme = darkTheme) { OpenTimePage(notStored.value, ::choose, ::finish) }
        }
        return true
    }

    /** A choice left on the screen would let the child choose. */
    override fun onStop() {
        super.onStop()
        if (!isChangingConfigurations) finish()
    }

    private fun choose(choice: Choice) {
        if (isFinishing) return
        val opened = runCatching {
            EntryPointAccessors.fromApplication(applicationContext, WorkerEntryPoint::class.java)
                .commandDispatcher().pinOpening.open(choice)
        }.getOrDefault(false)
        if (opened) finish() else notStored.value = true
    }
}

/** Nothing is chosen beforehand, and the choice without an end is the last one. */
@Composable
internal fun OpenTimePage(notStored: Boolean, choose: (Choice) -> Unit, close: () -> Unit) {
    val palette = OsraTheme.LocalOsraPalette.current
    val shape = RoundedCornerShape(OsraTheme.LocalOsraRadii.current.control)
    Surface(modifier = Modifier.fillMaxSize(), color = palette.page, contentColor = palette.ink) {
        Column(
            modifier = Modifier
                .windowInsetsPadding(WindowInsets.safeDrawing)
                .verticalScroll(rememberScrollState())
                .padding(24.dp),
            verticalArrangement = Arrangement.spacedBy(16.dp),
        ) {
            Text(
                text = stringResource(R.string.pin_open_title),
                style = MaterialTheme.typography.headlineMedium.copy(textDirection = TextDirection.Unspecified),
                modifier = Modifier.semantics { heading() },
            )
            Text(
                text = stringResource(R.string.pin_open_note),
                style = MaterialTheme.typography.bodyLarge.copy(textDirection = TextDirection.Unspecified),
            )
            if (notStored) Text(text = stringResource(R.string.sos_retry), color = palette.danger)
            Choice.entries.forEach { choice ->
                val size = Modifier.fillMaxWidth().heightIn(min = 72.dp)
                if (choice.minutes != null) {
                    Button(onClick = { choose(choice) }, modifier = size, shape = shape) { ChoiceText(choice) }
                } else {
                    OutlinedButton(
                        onClick = { choose(choice) },
                        modifier = size,
                        shape = shape,
                        border = BorderStroke(2.dp, palette.primary),
                        colors = ButtonDefaults.outlinedButtonColors(contentColor = palette.primary),
                    ) { ChoiceText(choice) }
                }
            }
            TextButton(onClick = close, modifier = Modifier.fillMaxWidth().heightIn(min = 48.dp)) {
                Text(text = stringResource(R.string.pin_gate_back), color = palette.ink, textAlign = TextAlign.Center)
            }
        }
    }
}

@Composable
private fun ChoiceText(choice: Choice) = Text(
    text = stringResource(
        when (choice) {
            Choice.MINUTES_15 -> R.string.pin_open_15_minutes
            Choice.HOUR_1 -> R.string.pin_open_1_hour
            Choice.UNTIL_LOCKED -> R.string.pin_open_until_locked
        },
    ),
    style = MaterialTheme.typography.titleMedium.copy(textDirection = TextDirection.Unspecified),
    textAlign = TextAlign.Center,
)
