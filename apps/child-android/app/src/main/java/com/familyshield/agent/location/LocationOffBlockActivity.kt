package com.familyshield.agent.location

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.location.LocationManager
import android.net.Uri
import android.os.Bundle
import android.os.SystemClock
import android.provider.Settings
import androidx.activity.ComponentActivity
import androidx.activity.OnBackPressedCallback
import androidx.activity.compose.setContent
import androidx.annotation.StringRes
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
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
import androidx.compose.runtime.Composable
import androidx.compose.runtime.mutableStateOf
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.core.content.ContextCompat
import com.familyshield.agent.R
import com.familyshield.agent.commands.LockActivity
import com.familyshield.agent.commands.LockEmergencyDialPolicy
import com.familyshield.agent.commands.VisibleScreens
import com.familyshield.agent.di.WorkerEntryPoint
import com.familyshield.agent.enforcement.OwnPageInFront
import com.familyshield.agent.network.dto.ParentCallContactDto
import com.familyshield.agent.sos.SosActivity
import com.familyshield.agent.ui.callparent.CallParentChooser
import com.familyshield.agent.ui.callparent.CallParentDecision
import com.familyshield.agent.ui.callparent.CallParentNoNumberDialog
import com.familyshield.agent.ui.callparent.CallParentPolicy
import com.familyshield.agent.ui.theme.OsraTheme
import com.familyshield.agent.ui.theme.OsraTokens
import dagger.hilt.android.EntryPointAccessors

/**
 * Full-screen ADR-0038 block shown when system location services are turned off (#1438).
 *
 * - Keeps the status bar visible so the child can pull down Quick Settings and turn location on.
 * - Provides a direct "Open location settings" button (`Settings.ACTION_LOCATION_SOURCE_SETTINGS`).
 * - Keeps Emergency call, Call a parent and SOS (#2030) directly reachable. The SOS page comes back here.
 * - Lifts automatically the moment system location is turned back on (via both
 *   `MODE_CHANGED_ACTION`/`PROVIDERS_CHANGED_ACTION` receiver and [LocationOffController] listener).
 */
class LocationOffBlockActivity : ComponentActivity() {

    private val callParentChoices = mutableStateOf<List<ParentCallContactDto>>(emptyList())
    // #1440 (via batch #1498): no verified parent number yet, so explain instead of opening an empty dialer.
    private val showNoParentNumberDialog = mutableStateOf(false)
    private var receiverRegistered = false

    private val restoredListener: () -> Unit = {
        runOnUiThread {
            if (!isFinishing && !isDestroyed) finish()
        }
    }

    private val locationModeReceiver = object : BroadcastReceiver() {
        override fun onReceive(context: Context?, intent: Intent?) {
            checkAndLiftIfRestored()
        }
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        if (checkAndLiftIfRestored()) return

        onBackPressedDispatcher.addCallback(this, object : OnBackPressedCallback(true) {
            override fun handleOnBackPressed() {
                // Stay blocked while location is still off; lift automatically if location is back on.
                checkAndLiftIfRestored()
            }
        })

        setContent {
            OsraTheme.OsraTheme {
                LocationOffBlockScreen(
                    onOpenLocationSettings = ::openLocationSettings,
                    onEmergencyCall = ::openEmergencyDialer,
                    onCallParent = ::openCallParent,
                    onSendSos = ::openSos,
                )
                if (callParentChoices.value.isNotEmpty()) {
                    CallParentChooser(
                        title = stringResource(R.string.c02_call_parent),
                        closeLabel = stringResource(R.string.c02_rules_close),
                        contacts = callParentChoices.value,
                        onDismiss = { callParentChoices.value = emptyList() },
                        onContactSelected = { contact ->
                            callParentChoices.value = emptyList()
                            openParentDialer(contact.phoneE164)
                        },
                    )
                }
                if (showNoParentNumberDialog.value) {
                    CallParentNoNumberDialog(
                        title = stringResource(R.string.call_parent_no_number_title),
                        body = stringResource(R.string.call_parent_no_number_body),
                        closeLabel = stringResource(R.string.c02_rules_close),
                        onDismiss = { showNoParentNumberDialog.value = false },
                    )
                }
            }
        }
    }

    override fun onStart() {
        super.onStart()
        onStartedVisible()
        LocationOffController.registerRestoredListener(restoredListener)
        if (!receiverRegistered) {
            val filter = IntentFilter().apply {
                addAction(LocationManager.MODE_CHANGED_ACTION)
                addAction(LocationManager.PROVIDERS_CHANGED_ACTION)
            }
            runCatching {
                ContextCompat.registerReceiver(
                    this,
                    locationModeReceiver,
                    filter,
                    ContextCompat.RECEIVER_EXPORTED,
                )
                receiverRegistered = true
            }
        }
        checkAndLiftIfRestored()
    }

    override fun onResume() {
        super.onResume()
        checkAndLiftIfRestored()
    }

    override fun onStop() {
        LocationOffController.unregisterRestoredListener(restoredListener)
        if (receiverRegistered) {
            runCatching { unregisterReceiver(locationModeReceiver) }
            receiverRegistered = false
        }
        onStoppedVisible()
        super.onStop()
    }

    private fun checkAndLiftIfRestored(): Boolean {
        val entry = runCatching {
            EntryPointAccessors.fromApplication(applicationContext, WorkerEntryPoint::class.java)
        }.getOrNull()
        val locationOn = LocationOffState.isSystemLocationEnabled(this)
        if (entry != null) {
            val settings = entry.agentSettings()
            val transition = LocationOffController.evaluate(
                context = applicationContext,
                paired = settings.isManagedToStartNewSync(),
                deviceId = settings.deviceIdSync(),
                consentPaused = entry.consentState().isPaused(),
                locationEnabled = locationOn,
                launchBlockIfOff = false,
            )
            if (transition is LocationOffPolicy.Transition.TurnedBackOn ||
                transition is LocationOffPolicy.Transition.StillOn ||
                transition is LocationOffPolicy.Transition.NotActive
            ) {
                finish()
                return true
            }
        } else if (locationOn || !LocationOffState.isActive(this)) {
            finish()
            return true
        }
        return false
    }

    private fun openLocationSettings() {
        val locationIntent = Intent(Settings.ACTION_LOCATION_SOURCE_SETTINGS)
            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        // Before the start: the new page can be in front before this line returns.
        LocationPageOpening.opened(SystemClock.uptimeMillis())
        if (runCatching { startActivity(locationIntent) }.isFailure) {
            LocationPageOpening.cancel()
            runCatching {
                startActivity(Intent(Settings.ACTION_SETTINGS).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
            }
        }
    }

    private fun openEmergencyDialer() {
        LockActivity.dialerOpening.tapped(SystemClock.elapsedRealtime(), SystemClock.uptimeMillis())
        val emergencyIntent = Intent(LockEmergencyDialPolicy.EMERGENCY_DIALER_ACTION)
            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        val canResolve = emergencyIntent.resolveActivity(packageManager) != null
        if (LockEmergencyDialPolicy.selectEmergencyRoute(canResolve) == LockEmergencyDialPolicy.EmergencyRoute.SYSTEM_EMERGENCY_DIALER) {
            if (runCatching { startActivity(emergencyIntent) }.isSuccess) return
        }
        runCatching {
            startActivity(Intent(Intent.ACTION_DIAL).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
        }
    }

    private fun openSos() {
        SosActivity.noteOpening()
        runCatching {
            startActivity(Intent(this, SosActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
        }
    }

    private fun openCallParent() {
        val rules = EntryPointAccessors.fromApplication(
            applicationContext,
            WorkerEntryPoint::class.java,
        ).ruleRepository()
        when (val decision = CallParentPolicy.decide(rules.cachedRules()?.parentCall?.contacts.orEmpty())) {
            is CallParentDecision.NoNumber -> showNoParentNumberDialog.value = true
            is CallParentDecision.Dial -> openParentDialer(decision.phoneE164)
            is CallParentDecision.Choose -> callParentChoices.value = decision.contacts
        }
    }

    private fun openParentDialer(phoneE164: String?) {
        LockActivity.dialerOpening.tapped(SystemClock.elapsedRealtime(), SystemClock.uptimeMillis())
        runCatching {
            startActivity(Intent(Intent.ACTION_DIAL).apply {
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                phoneE164?.let { data = Uri.parse(CallParentPolicy.dialUri(it)) }
            })
        }
    }

    companion object {
        private val visible = VisibleScreens()

        val isShowing: Boolean
            get() = visible.isShowing

        /** Our window in front is this page: it is visible, and no other page of ours came after it or is beside it. */
        internal val isOursInFront: Boolean
            get() = isShowing && OwnPageInFront.isLast(LocationOffBlockActivity::class.java.name)

        internal fun onStartedVisible() = visible.started()
        internal fun onStoppedVisible() = visible.stopped()
    }
}

@Composable
internal fun LocationOffBlockScreen(
    onOpenLocationSettings: () -> Unit,
    onEmergencyCall: () -> Unit,
    onCallParent: () -> Unit,
    onSendSos: () -> Unit,
) {
    val palette = OsraTheme.LocalOsraPalette.current
    val radii = OsraTheme.LocalOsraRadii.current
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
                    .verticalScroll(rememberScrollState())
                    .padding(horizontal = spaces.lg, vertical = spaces.xl),
                verticalArrangement = Arrangement.Center,
                horizontalAlignment = Alignment.CenterHorizontally,
            ) {
                Surface(
                    shape = RoundedCornerShape(50),
                    color = palette.warnContainer,
                    border = BorderStroke(1.dp, palette.border),
                ) {
                    Text(
                        text = stringResource(R.string.location_off_block_pill),
                        style = MaterialTheme.typography.labelLarge.copy(fontWeight = FontWeight.SemiBold),
                        color = palette.onWarnContainer,
                        textAlign = TextAlign.Center,
                        modifier = Modifier.padding(horizontal = spaces.md, vertical = spaces.xs),
                    )
                }
                Spacer(modifier = Modifier.height(spaces.lg))
                Text(
                    text = stringResource(R.string.location_off_block_title),
                    style = MaterialTheme.typography.headlineMedium,
                    color = palette.ink,
                    textAlign = TextAlign.Center,
                )
                Spacer(modifier = Modifier.height(spaces.sm))
                Text(
                    text = stringResource(R.string.location_off_block_body),
                    style = MaterialTheme.typography.bodyLarge,
                    color = palette.muted,
                    textAlign = TextAlign.Center,
                )
                Spacer(modifier = Modifier.height(spaces.xl))
                Button(
                    onClick = onOpenLocationSettings,
                    modifier = Modifier
                        .fillMaxWidth()
                        .heightIn(min = OsraTokens.sizes.primaryButtonHeight),
                    shape = RoundedCornerShape(radii.control),
                    colors = ButtonDefaults.buttonColors(
                        containerColor = palette.primary,
                        contentColor = palette.onPrimary,
                    ),
                ) {
                    Text(
                        text = stringResource(R.string.location_off_open_settings),
                        textAlign = TextAlign.Center,
                    )
                }
                Spacer(modifier = Modifier.height(spaces.md))
                // In the order of the Lock page. SOS is a calm row, as there: a page about a setting is not a danger.
                HelpButton(R.string.lock_emergency_call, onEmergencyCall)
                Spacer(modifier = Modifier.height(spaces.xs))
                HelpButton(R.string.c02_call_parent, onCallParent)
                Spacer(modifier = Modifier.height(spaces.xs))
                HelpButton(R.string.c02_send_sos_row, onSendSos)
                Spacer(modifier = Modifier.height(spaces.sm))
                Text(
                    text = stringResource(R.string.c02_emergency_note),
                    style = MaterialTheme.typography.bodySmall,
                    color = palette.muted,
                    textAlign = TextAlign.Center,
                )
            }
        }
    }
}

@Composable
private fun HelpButton(@StringRes label: Int, onClick: () -> Unit) {
    val palette = OsraTheme.LocalOsraPalette.current
    OutlinedButton(
        onClick = onClick,
        modifier = Modifier
            .fillMaxWidth()
            .heightIn(min = 48.dp),
        shape = RoundedCornerShape(OsraTheme.LocalOsraRadii.current.control),
        border = BorderStroke(1.dp, palette.border),
        colors = ButtonDefaults.outlinedButtonColors(contentColor = palette.ink),
    ) {
        Text(
            text = stringResource(label),
            textAlign = TextAlign.Center,
        )
    }
}
