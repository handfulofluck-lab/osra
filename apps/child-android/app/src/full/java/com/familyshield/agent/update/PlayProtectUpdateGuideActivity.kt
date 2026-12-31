package com.familyshield.agent.update

import android.content.Context
import android.content.Intent
import android.os.Bundle
import android.provider.Settings
import android.util.Log
import androidx.activity.ComponentActivity
import androidx.activity.compose.BackHandler
import androidx.activity.compose.setContent
import androidx.compose.animation.animateColorAsState
import androidx.compose.animation.core.LinearEasing
import androidx.compose.animation.core.RepeatMode
import androidx.compose.animation.core.animateFloat
import androidx.compose.animation.core.infiniteRepeatable
import androidx.compose.animation.core.rememberInfiniteTransition
import androidx.compose.animation.core.tween
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.background
import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawingPadding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.Card
import androidx.compose.material3.CardDefaults
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.SideEffect
import androidx.compose.runtime.getValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.scale
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.core.content.IntentCompat
import androidx.core.view.WindowCompat
import com.familyshield.agent.R
import com.familyshield.agent.ui.theme.OsraTheme

/**
 * #1646: short pre-install guide shown on the Child Full build right before Android's system
 * installer opens, walking the user through Google Play Protect's scan -> "Install anyway" -> done
 * sequence. Shown before every update that needs a tap (not only the first).
 *
 * Not exported. If the user dismisses or backs out without launching the installer confirmation,
 * [UpdateDeclinedNotifier] alerts the parent at once (subject to the one-alert-per-version rule).
 */
class PlayProtectUpdateGuideActivity : ComponentActivity() {

    private var confirmationIntent: Intent? = null
    private var controller: PlayProtectGuideDismissalController? = null

    override fun onCreate(savedInstanceState: Bundle?) {
        requestWindowFeature(android.view.Window.FEATURE_NO_TITLE)
        super.onCreate(savedInstanceState)
        actionBar?.hide()
        WindowCompat.setDecorFitsSystemWindows(window, false)

        confirmationIntent = IntentCompat.getParcelableExtra(
            intent,
            EXTRA_CONFIRMATION_INTENT,
            Intent::class.java,
        )
        val targetVersion = intent.getLongExtra(EXTRA_TARGET_VERSION, 0L)
        val sessionId = intent.getIntExtra(EXTRA_SESSION_ID, -1)
        val guideController = PlayProtectGuideDismissalController(
            targetVersion = targetVersion,
            sessionId = sessionId,
        )
        controller = guideController
        if (!guideController.onCreate(hasConfirmationIntent = confirmationIntent != null, onFinish = ::finish)) {
            Log.w(TAG, "missing confirmation intent; finishing guide")
            return
        }

        val reduceMotion = runCatching {
            Settings.Global.getFloat(contentResolver, Settings.Global.ANIMATOR_DURATION_SCALE, 1f) == 0f
        }.getOrDefault(false)

        setContent {
            val darkTheme = isSystemInDarkTheme()
            SideEffect {
                val controller = WindowCompat.getInsetsController(window, window.decorView)
                controller.isAppearanceLightStatusBars = !darkTheme
                controller.isAppearanceLightNavigationBars = !darkTheme
            }
            OsraTheme.OsraTheme(darkTheme = darkTheme) {
                BackHandler { dismissWithoutInstalling() }
                PlayProtectUpdateGuideScreen(
                    reduceMotion = reduceMotion,
                    onContinue = { launchInstallerAndFinish() },
                    onNotNow = { dismissWithoutInstalling() },
                )
            }
        }
    }

    override fun onDestroy() {
        controller?.onDestroy(isFinishing)
        super.onDestroy()
    }

    private fun launchInstallerAndFinish() {
        val guideController = controller ?: return finish()
        guideController.onContinue(
            launchInstaller = {
                val next = confirmationIntent ?: return@onContinue false
                runCatching {
                    startActivity(next)
                    true
                }.onFailure { err ->
                    Log.w(TAG, "failed to open system installer confirmation", err)
                }.getOrDefault(false)
            },
            onMarkConfirmationPrompted = { sessionId, targetVersion ->
                FullUpdateState(this).markConfirmationPrompted(sessionId, targetVersion)
            },
            onFinish = ::finish,
        )
    }

    private fun dismissWithoutInstalling() {
        val guideController = controller ?: return finish()
        guideController.onExplicitDismiss(
            onReportDismissed = { targetVersion, reason ->
                UpdateDeclinedNotifier.reportDeclined(
                    context = this,
                    targetVersion = targetVersion,
                    reason = reason,
                )
            },
            onFinish = ::finish,
        )
    }

    companion object {
        private const val TAG = "PlayProtectGuide"
        const val EXTRA_CONFIRMATION_INTENT = "com.osratech.child.full.EXTRA_CONFIRMATION_INTENT"
        const val EXTRA_TARGET_VERSION = "com.osratech.child.full.EXTRA_TARGET_VERSION"

        private const val EXTRA_SESSION_ID = "com.osratech.child.full.GUIDE_UPDATE_SESSION_ID"

        fun createIntent(context: Context, confirmation: Intent, targetVersion: Long, sessionId: Int): Intent =
            Intent(context, PlayProtectUpdateGuideActivity::class.java)
                .putExtra(EXTRA_CONFIRMATION_INTENT, confirmation)
                .putExtra(EXTRA_TARGET_VERSION, targetVersion)
                .putExtra(EXTRA_SESSION_ID, sessionId)
                .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
    }
}

@Composable
internal fun PlayProtectUpdateGuideScreen(
    reduceMotion: Boolean,
    onContinue: () -> Unit,
    onNotNow: () -> Unit,
) {
    val palette = OsraTheme.LocalOsraPalette.current
    val radii = OsraTheme.LocalOsraRadii.current
    val activeStep = if (reduceMotion) {
        1
    } else {
        val transition = rememberInfiniteTransition(label = "playProtectGuide")
        val progress by transition.animateFloat(
            initialValue = 0f,
            targetValue = 3f,
            animationSpec = infiniteRepeatable(
                animation = tween(durationMillis = 5400, easing = LinearEasing),
                repeatMode = RepeatMode.Restart,
            ),
            label = "stepProgress",
        )
        progress.toInt().coerceIn(0, 2)
    }
    val pulseScale = if (reduceMotion) {
        1f
    } else {
        val transition = rememberInfiniteTransition(label = "playProtectPulse")
        val scale by transition.animateFloat(
            initialValue = 0.96f,
            targetValue = 1.06f,
            animationSpec = infiniteRepeatable(
                animation = tween(durationMillis = 900),
                repeatMode = RepeatMode.Reverse,
            ),
            label = "pulseScale",
        )
        scale
    }

    Surface(
        modifier = Modifier.fillMaxSize(),
        color = palette.page,
    ) {
        Column(
            modifier = Modifier
                .fillMaxSize()
                .safeDrawingPadding()
                .verticalScroll(rememberScrollState())
                .padding(horizontal = 24.dp, vertical = 24.dp),
            verticalArrangement = Arrangement.spacedBy(20.dp),
            horizontalAlignment = Alignment.CenterHorizontally,
        ) {
            Spacer(modifier = Modifier.height(4.dp))

            Text(
                text = stringResource(R.string.full_update_guide_title),
                style = MaterialTheme.typography.headlineSmall,
                color = palette.ink,
                textAlign = TextAlign.Center,
            )

            Text(
                text = stringResource(R.string.full_update_guide_body),
                style = MaterialTheme.typography.bodyMedium,
                color = palette.muted,
                textAlign = TextAlign.Center,
            )

            Card(
                modifier = Modifier.fillMaxWidth(),
                shape = RoundedCornerShape(radii.card),
                colors = CardDefaults.cardColors(containerColor = palette.card),
                border = if (palette.cardBorder != OsraTheme.Transparent) {
                    BorderStroke(1.dp, palette.cardBorder)
                } else {
                    BorderStroke(1.dp, palette.line)
                },
            ) {
                Column(
                    modifier = Modifier
                        .fillMaxWidth()
                        .padding(16.dp),
                    verticalArrangement = Arrangement.spacedBy(12.dp),
                ) {
                    PlayProtectAnimatedStage(
                        activeStep = activeStep,
                        pulseScale = pulseScale,
                    )

                    PlayProtectStepRow(
                        number = "1",
                        label = stringResource(R.string.full_update_guide_step_scan),
                        active = activeStep == 0,
                        completed = activeStep > 0,
                    )
                    PlayProtectStepRow(
                        number = "2",
                        label = stringResource(R.string.full_update_guide_step_install_anyway),
                        active = activeStep == 1,
                        completed = activeStep > 1,
                    )
                    PlayProtectStepRow(
                        number = "3",
                        label = stringResource(R.string.full_update_guide_step_done),
                        active = activeStep == 2,
                        completed = false,
                    )
                }
            }

            Spacer(modifier = Modifier.height(4.dp))

            Button(
                onClick = onContinue,
                modifier = Modifier
                    .fillMaxWidth()
                    .heightIn(min = 52.dp),
                shape = RoundedCornerShape(radii.control),
                colors = ButtonDefaults.buttonColors(
                    containerColor = palette.primary,
                    contentColor = palette.onPrimary,
                ),
            ) {
                Text(
                    text = stringResource(R.string.full_update_guide_continue),
                    style = MaterialTheme.typography.labelLarge,
                    textAlign = TextAlign.Center,
                )
            }

            TextButton(
                onClick = onNotNow,
                modifier = Modifier
                    .fillMaxWidth()
                    .heightIn(min = 48.dp),
            ) {
                Text(
                    text = stringResource(R.string.full_update_guide_not_now),
                    style = MaterialTheme.typography.labelLarge,
                    color = palette.muted,
                    textAlign = TextAlign.Center,
                )
            }
        }
    }
}

@Composable
private fun PlayProtectAnimatedStage(
    activeStep: Int,
    pulseScale: Float,
) {
    val palette = OsraTheme.LocalOsraPalette.current
    val radii = OsraTheme.LocalOsraRadii.current
    val stageBg by animateColorAsState(
        targetValue = when (activeStep) {
            2 -> palette.ok.copy(alpha = 0.14f)
            1 -> palette.primary.copy(alpha = 0.12f)
            else -> palette.tint
        },
        label = "stageBg",
    )
    val badgeColor = when (activeStep) {
        2 -> palette.ok
        1 -> palette.primary
        else -> palette.warn
    }
    val stepTitle = when (activeStep) {
        0 -> stringResource(R.string.full_update_guide_anim_scan_title)
        1 -> stringResource(R.string.full_update_guide_anim_tap_button)
        else -> stringResource(R.string.full_update_guide_anim_done_title)
    }

    Box(
        modifier = Modifier
            .fillMaxWidth()
            .clip(RoundedCornerShape(radii.control))
            .background(stageBg)
            .padding(horizontal = 16.dp, vertical = 20.dp)
            .semantics(mergeDescendants = true) {},
        contentAlignment = Alignment.Center,
    ) {
        Column(
            horizontalAlignment = Alignment.CenterHorizontally,
            verticalArrangement = Arrangement.spacedBy(10.dp),
        ) {
            Box(
                modifier = Modifier
                    .size(48.dp)
                    .scale(if (activeStep == 0 || activeStep == 1) pulseScale else 1f)
                    .clip(CircleShape)
                    .background(badgeColor),
                contentAlignment = Alignment.Center,
            ) {
                Text(
                    text = when (activeStep) {
                        0 -> "1"
                        1 -> "2"
                        else -> "✓"
                    },
                    style = MaterialTheme.typography.titleMedium,
                    color = palette.onPrimary,
                    fontWeight = FontWeight.Bold,
                )
            }

            if (activeStep == 1) {
                Surface(
                    shape = RoundedCornerShape(radii.control),
                    color = palette.primary,
                    modifier = Modifier.scale(pulseScale),
                ) {
                    Text(
                        text = stepTitle,
                        style = MaterialTheme.typography.labelLarge,
                        color = palette.onPrimary,
                        modifier = Modifier.padding(horizontal = 16.dp, vertical = 8.dp),
                        textAlign = TextAlign.Center,
                    )
                }
            } else {
                Text(
                    text = stepTitle,
                    style = MaterialTheme.typography.titleSmall,
                    color = palette.ink,
                    textAlign = TextAlign.Center,
                )
            }
        }
    }
}

@Composable
private fun PlayProtectStepRow(
    number: String,
    label: String,
    active: Boolean,
    completed: Boolean,
) {
    val palette = OsraTheme.LocalOsraPalette.current
    val circleColor by animateColorAsState(
        targetValue = when {
            completed -> palette.ok
            active -> palette.primary
            else -> palette.line
        },
        label = "stepCircle",
    )
    val textColor = if (active || completed) palette.ink else palette.muted

    Row(
        modifier = Modifier
            .fillMaxWidth()
            .alpha(if (active || completed) 1f else 0.72f),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Box(
            modifier = Modifier
                .size(28.dp)
                .clip(CircleShape)
                .background(circleColor),
            contentAlignment = Alignment.Center,
        ) {
            Text(
                text = if (completed) "✓" else number,
                style = MaterialTheme.typography.labelMedium,
                color = if (active || completed) palette.onPrimary else palette.ink,
                fontWeight = FontWeight.Bold,
            )
        }
        Spacer(modifier = Modifier.width(12.dp))
        Text(
            text = label,
            style = MaterialTheme.typography.bodyMedium,
            fontWeight = if (active) FontWeight.SemiBold else FontWeight.Normal,
            color = textColor,
            modifier = Modifier.weight(1f),
        )
    }
}
