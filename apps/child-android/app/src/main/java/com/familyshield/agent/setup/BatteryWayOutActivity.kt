package com.familyshield.agent.setup

import android.content.Context
import android.content.Intent
import android.graphics.Color
import android.os.Build
import android.os.Bundle
import android.os.SystemClock
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.runtime.SideEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.core.view.WindowCompat
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.lifecycleScope
import androidx.lifecycle.repeatOnLifecycle
import com.familyshield.agent.R
import com.familyshield.agent.data.AgentSettings
import com.familyshield.agent.data.ConsentState
import com.familyshield.agent.data.RuleRepository
import com.familyshield.agent.security.DeviceAdminManager
import com.familyshield.agent.security.ParentPinStatus
import com.familyshield.agent.security.ParentPinStore
import com.familyshield.agent.security.TamperGuardActivity
import com.familyshield.agent.ui.pairing.OnboardingPermissionStepScreen
import com.familyshield.agent.ui.pairing.PermissionStepCopy
import com.familyshield.agent.ui.theme.OsraTheme
import dagger.hilt.android.AndroidEntryPoint
import javax.inject.Inject
import kotlinx.coroutines.Job
import kotlinx.coroutines.launch

/**
 * ADR-0098: "Set the battery in 3 steps", one button at a time. See [BatteryWayOutPolicy] for the phones that get it.
 *
 * - The parent PIN is asked before step 1. It allows step 1, for 2 minutes and only while this page
 *   stays open. Each PIN sends its own alert to every parent.
 * - Turning Device admin on again never needs a PIN ([EXTRA_TURN_ON], from the home page).
 * - What the page shows is read from the phone each time it comes back, and while it says that a setting is on, every
 *   second.
 */
@AndroidEntryPoint
class BatteryWayOutActivity : ComponentActivity() {

    @Inject lateinit var settings: AgentSettings
    @Inject lateinit var rules: RuleRepository
    @Inject lateinit var consent: ConsentState
    @Inject lateinit var pinStore: ParentPinStore
    @Inject lateinit var deviceAdmin: DeviceAdminManager

    private lateinit var steps: BatteryWayOutSteps
    private var asking = false
    private var waitingForSetting: Job? = null
    private var page by mutableStateOf(BatteryWayOutPolicy.Page.TURN_ADMIN_OFF)

    private val pinLauncher = registerForActivityResult(ActivityResultContracts.StartActivityForResult()) { result ->
        asking = false
        if (result.resultCode == RESULT_OK) steps.pinAccepted() else finish()
    }

    private val adminLauncher = registerForActivityResult(ActivityResultContracts.StartActivityForResult()) {
        asking = false
        deviceAdmin.applyUninstallProtection()
        refresh()
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        steps = BatteryWayOutSteps(
            context = applicationContext,
            deviceAdmin = deviceAdmin,
            turnOnOnly = intent.getBooleanExtra(EXTRA_TURN_ON, false),
            listOpened = savedInstanceState?.getBoolean(STATE_LIST_OPENED) == true,
            busy = { BatteryWayOut.busy(applicationContext, rules.isInternetPaused(), consent.isPaused()) },
            pinStatus = ::pinStatus,
            nowMs = SystemClock::elapsedRealtime,
        )
        asking = savedInstanceState?.getBoolean(STATE_ASKING) == true
        WindowCompat.setDecorFitsSystemWindows(window, false)
        @Suppress("DEPRECATION")
        window.statusBarColor = Color.TRANSPARENT
        @Suppress("DEPRECATION")
        window.navigationBarColor = Color.TRANSPARENT
        refresh()
        lookWhilePageSaysOn()
        if (savedInstanceState == null && !isFinishing) {
            if (page == BatteryWayOutPolicy.Page.TURN_ADMIN_OFF) {
                askForPin()
            } else if (intent.getBooleanExtra(EXTRA_TURN_ON, false)) {
                turnAdminOn()
            }
        }
        setContent {
            val darkTheme = isSystemInDarkTheme()
            SideEffect {
                val controller = WindowCompat.getInsetsController(window, window.decorView)
                controller.isAppearanceLightStatusBars = !darkTheme
                controller.isAppearanceLightNavigationBars = !darkTheme
            }
            OsraTheme.OsraTheme(darkTheme = darkTheme) {
                val shown = page
                OnboardingPermissionStepScreen(
                    copy = batteryWayOutCopy(this, shown),
                    onGrant = { onMainButton(shown) },
                    onSkip = if (shown == BatteryWayOutPolicy.Page.STILL_OFF) ::turnAdminOn else null,
                )
            }
        }
    }

    override fun onSaveInstanceState(outState: Bundle) {
        super.onSaveInstanceState(outState)
        outState.putBoolean(STATE_LIST_OPENED, steps.listOpened)
        outState.putBoolean(STATE_ASKING, asking)
    }

    override fun onResume() {
        super.onResume()
        waitingForSetting?.cancel()
        if (!asking) refresh()
    }

    /** The page was left or the screen went off: the PIN no longer allows step 1. */
    override fun onStop() {
        steps.left()
        super.onStop()
    }

    /** A setting can go off while the page stands there and says that it is on. */
    private fun lookWhilePageSaysOn() {
        lifecycleScope.launch {
            repeatOnLifecycle(Lifecycle.State.RESUMED) {
                BatteryWayOutPolicy.lookWhilePageSaysOn(page = { page }, asking = { asking }, look = ::refresh)
            }
        }
    }

    private fun refresh() {
        val before = page
        page = steps.page() ?: return finish()
        // Takes back today's notice on the child's phone.
        if (page == BatteryWayOutPolicy.Page.DONE && before != page) {
            lifecycleScope.launch {
                BatteryExemptionWatchdog.check(applicationContext, settings, BatteryExemptionWatchdog.REASON_HEALTH_SAMPLE)
            }
        }
    }

    private fun pinStatus(): ParentPinStatus {
        val deviceId = settings.deviceIdSync()
        return pinStore.resolveStatus(deviceId, SetupCompletionStore.isCompletedForDevice(applicationContext, deviceId))
    }

    private fun askForPin() {
        asking = true
        pinLauncher.launch(
            Intent(this, TamperGuardActivity::class.java)
                .putExtra(TamperGuardActivity.EXTRA_REASON, TamperGuardActivity.REASON_BATTERY),
        )
    }

    private fun onMainButton(shown: BatteryWayOutPolicy.Page) {
        when (shown) {
            BatteryWayOutPolicy.Page.TURN_ADMIN_OFF -> turnAdminOff()
            BatteryWayOutPolicy.Page.OPEN_LIST, BatteryWayOutPolicy.Page.STILL_OFF -> {
                steps.listOpened = true
                if (runCatching { startActivity(BatterySwitchPolicy.listIntent()) }.isSuccess) comeBackByItself()
            }
            BatteryWayOutPolicy.Page.TURN_ADMIN_ON -> turnAdminOn()
            BatteryWayOutPolicy.Page.DONE -> finish()
        }
    }

    /** Where a phone doesn't let the app come to the front, the parent comes back with the Back button as before. */
    private fun comeBackByItself() {
        waitingForSetting?.cancel()
        waitingForSetting = lifecycleScope.launch {
            BatteryWayOutPolicy.comeBackByItself(steps::settingHeld, steps.busy, ::comeToFront, BatteryWayOut::closePages)
        }
    }

    private fun comeToFront() {
        runCatching {
            startActivity(
                Intent(this, BatteryWayOutActivity::class.java)
                    .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP or Intent.FLAG_ACTIVITY_SINGLE_TOP),
            )
        }
    }

    private fun turnAdminOff() {
        when (steps.turnAdminOff()) {
            BatteryWayOutSteps.AdminOff.DONE -> page = BatteryWayOutPolicy.Page.OPEN_LIST
            BatteryWayOutSteps.AdminOff.ASK_PIN -> askForPin()
            BatteryWayOutSteps.AdminOff.CLOSE -> finish()
        }
    }

    private fun turnAdminOn() {
        asking = true
        runCatching { adminLauncher.launch(deviceAdmin.requestAdminIntent()) }.onFailure { asking = false }
    }

    companion object {
        private const val EXTRA_TURN_ON = "turn_device_admin_on"
        private const val STATE_LIST_OPENED = "list_opened"
        private const val STATE_ASKING = "asking"

        fun intent(context: Context, turnAdminOn: Boolean): Intent =
            Intent(context, BatteryWayOutActivity::class.java).putExtra(EXTRA_TURN_ON, turnAdminOn)
    }
}

/** Everything the page says at [shown]. */
internal fun batteryWayOutCopy(context: Context, shown: BatteryWayOutPolicy.Page): PermissionStepCopy {
    val step = when (shown) {
        BatteryWayOutPolicy.Page.TURN_ADMIN_OFF -> 0
        BatteryWayOutPolicy.Page.OPEN_LIST, BatteryWayOutPolicy.Page.STILL_OFF -> 1
        BatteryWayOutPolicy.Page.TURN_ADMIN_ON -> 2
        BatteryWayOutPolicy.Page.DONE -> 3
    }
    return PermissionStepCopy(
        brandLabel = context.getString(R.string.brand_header),
        progressLine = context.getString(
            R.string.onboarding_progress,
            OnboardingPolicy.formatWesternInt(step),
            OnboardingPolicy.formatWesternInt(3),
        ),
        title = context.getString(R.string.battery_way_out_title),
        whyOneSentence = context.getString(
            when (shown) {
                BatteryWayOutPolicy.Page.STILL_OFF -> R.string.battery_way_out_still_off
                BatteryWayOutPolicy.Page.TURN_ADMIN_ON -> R.string.battery_way_out_last_step
                BatteryWayOutPolicy.Page.DONE -> R.string.battery_way_out_done
                else -> R.string.battery_way_out_why
            },
        ),
        grantButton = context.getString(
            when (shown) {
                BatteryWayOutPolicy.Page.TURN_ADMIN_OFF -> R.string.battery_way_out_admin_off
                BatteryWayOutPolicy.Page.OPEN_LIST, BatteryWayOutPolicy.Page.STILL_OFF -> R.string.miui_battery_saver_button
                BatteryWayOutPolicy.Page.TURN_ADMIN_ON -> R.string.battery_way_out_admin_on
                BatteryWayOutPolicy.Page.DONE -> R.string.c01_close
            },
        ),
        listHint = if (step == 1) {
            OnboardingPolicy.batteryListHintRes(true, Build.MANUFACTURER)?.let { context.getString(it) }
        } else {
            null
        },
        reasonFirst = shown == BatteryWayOutPolicy.Page.STILL_OFF,
        skipLabel = if (shown == BatteryWayOutPolicy.Page.STILL_OFF) context.getString(R.string.battery_way_out_admin_on) else null,
    )
}
