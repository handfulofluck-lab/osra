package com.familyshield.agent.security

import android.content.Intent
import android.content.res.Configuration
import android.net.Uri
import android.os.Bundle
import android.os.SystemClock
import android.provider.Settings
import android.text.InputType
import android.view.Gravity
import android.view.View
import android.view.WindowManager
import android.widget.Button
import android.widget.EditText
import android.widget.ImageView
import android.widget.LinearLayout
import android.widget.ScrollView
import android.widget.TextView
import androidx.activity.ComponentActivity
import androidx.activity.OnBackPressedCallback
import com.familyshield.agent.R
import dagger.hilt.android.AndroidEntryPoint
import javax.inject.Inject

/**
 * osra-security#24: the gate's five-try rule, kept as the local name the wiring test reads.
 */
private const val MAX_ATTEMPTS = PinLockout.MAX_ATTEMPTS

/**
 * Full-screen parent-PIN gate (ADR-0010 §3). Launched by the accessibility service over the OS
 * screens that remove protection (deactivate admin, uninstall, app info) and by the in-app
 * "Re-pair" / "Remove protection" actions. A correct PIN grants a [TamperScreenPolicy.GRACE_MS]
 * window during which the guard stands down so the parent can finish what they opened; anything
 * else sends the child back to the launcher.
 *
 * Deliberately plain views (no Compose) and no network: it must come up instantly on a low-end
 * phone and work with the agent's data cleared of everything but the secure store.
 */
@AndroidEntryPoint
open class TamperGuardActivity : ComponentActivity() {

    @Inject lateinit var pinStore: ParentPinStore

    /** osra-security#24: the wrong-PIN count is persisted, so reopening this screen does not reset it. */
    @Inject lateinit var attemptStore: PinAttemptStore

    @Inject lateinit var settings: com.familyshield.agent.data.AgentSettings

    @Inject lateinit var rules: com.familyshield.agent.data.RuleRepository

    /** The banner under the field; a field so [refreshLockoutUi] can refresh it on a `singleTask` re-entry. */
    private lateinit var errorView: TextView

    /** [syncUnlockEnabled] is local to `onCreate`; [refreshLockoutUi] calls it through this on resume. */
    private var syncUnlockEnabledRef: (() -> Unit)? = null

    /** Refreshes unverifiable-PIN hold controls (`Retry`, `Call a parent`, `Emergency call`) in place. */
    private var syncGateModeRef: ((ParentPinStatus) -> Unit)? = null

    private var gatePinStatus: ParentPinStatus = ParentPinStatus.SET

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        window.addFlags(WindowManager.LayoutParams.FLAG_SECURE)
        // Back is the same as "Go back": never a way through. A dispatcher callback, because Android 16 no longer
        // calls onBackPressed() for an app that targets it, and its default would only close this screen and
        // show the protected one underneath.
        onBackPressedDispatcher.addCallback(this, object : OnBackPressedCallback(true) {
            override fun handleOnBackPressed() {
                goHome()
            }
        })
        val reason = intent.getStringExtra(EXTRA_REASON) ?: REASON_SETTINGS
        // Plan 1.7 (found on the Flip4, TR-17): the ring screen sits over the lock screen, so the PIN gate it
        // opens must too — otherwise the keyguard comes up instead and the parent cannot stop the ring.
        if (reason == REASON_RING && android.os.Build.VERSION.SDK_INT >= android.os.Build.VERSION_CODES.O_MR1) {
            setShowWhenLocked(true)
            setTurnScreenOn(true)
        }

        val look = GuardPageLook(resources.displayMetrics.density, GuardPageLook.isDark(resources.configuration))
        look.window(window)
        val markView = ImageView(this).apply { look.mark(this) }
        val pin = EditText(this).apply {
            hint = GuardPageLook.hintInOwnDirection(getString(R.string.pin_gate_hint))
            Digits.acceptIn(this, InputType.TYPE_CLASS_NUMBER or InputType.TYPE_NUMBER_VARIATION_PASSWORD, ParentPin.MAX_LENGTH)
            textSize = 24f
            gravity = Gravity.CENTER
            look.field(this)
        }
        // Codex on #792: this text was once 2.37:1 on its ground. GuardPageLookTest holds the 4.5:1 floor.
        errorView = TextView(this).apply {
            look.error(this)
            gravity = Gravity.CENTER
            textDirection = View.TEXT_DIRECTION_LOCALE
        }
        val titleView = TextView(this).apply {
            text = getString(R.string.pin_gate_title)
            look.title(this)
            gravity = Gravity.CENTER
            textDirection = View.TEXT_DIRECTION_LOCALE
        }
        val reasonView = TextView(this).apply {
            text = getString(
                when (reason) {
                    REASON_REPAIR -> R.string.pin_gate_reason_repair
                    REASON_REMOVE -> R.string.pin_gate_reason_remove
                    REASON_RING -> R.string.pin_gate_reason_ring
                    REASON_PARENT_SETTINGS, REASON_BATTERY -> R.string.pin_gate_reason_parent_settings
                    REASON_ALREADY_SET -> R.string.pin_gate_reason_already_set
                    else -> R.string.pin_gate_reason_settings
                },
            )
            look.text(this)
            gravity = Gravity.CENTER
            textDirection = View.TEXT_DIRECTION_LOCALE
            setPadding(0, 24, 0, 40)
        }
        val unlock = Button(this).apply {
            text = getString(R.string.pin_gate_continue)
            look.filled(this)
        }
        val retryButton = Button(this).apply {
            text = getString(R.string.sos_retry)
            look.filled(this)
            visibility = View.GONE
        }
        val callParentButton = Button(this).apply {
            text = getString(R.string.c01_call_parent)
            look.outlined(this)
            visibility = View.GONE
        }
        val emergencyCallButton = Button(this).apply {
            text = getString(R.string.lock_emergency_call)
            look.outlined(this)
            visibility = View.GONE
        }
        val emergencyNote = TextView(this).apply {
            text = getString(R.string.c02_emergency_note)
            look.note(this)
            gravity = Gravity.CENTER
            textDirection = View.TEXT_DIRECTION_LOCALE
            visibility = View.GONE
        }
        val back = Button(this).apply {
            text = getString(R.string.pin_gate_back)
            look.outlined(this)
        }

        // osra-security#17: Continue stays disabled until the field holds a length the PIN can have, so
        // an empty submit never reaches the verifier at all. The verifier fails closed on its own now;
        // this is the other half — a button that cannot be pressed with nothing typed.
        //
        // Two silences here are deliberate, both decided by the UI/UX Bureau on #761 and both worth
        // keeping rather than "improving":
        //  - **no explanatory line** under a disabled button. Every phone's own passcode screen behaves
        //    this way, a parent reads a greyed Continue beside an empty field correctly, and extra words
        //    on this particular screen are read mostly by the child.
        //  - **no printed 4–8 digit rule**. Printing it here tells the person who is not meant to pass
        //    this gate what shape the secret has; the rule belongs where the PIN is set, and it is there.
        //
        // There is also no IME submit path: the field sets `inputType` and a length filter and nothing
        // else, so the keyboard's Done only hides the keyboard and the button is the only way in.
        fun syncUnlockEnabled() {
            // #792 (Antigravity S1): the length was the only condition, so typing four digits re-enabled
            // Continue during a lockout — the tap was still refused, but the button contradicted the notice.
            val longEnough = pin.text.length in ParentPin.MIN_LENGTH..ParentPin.MAX_LENGTH
            val mode = TamperGuardPinGatePolicy.decide(
                pinStatus = gatePinStatus,
                locked = PinLockout.isLocked(lockedState(), SystemClock.elapsedRealtime()),
            )
            unlock.isEnabled = mode == TamperGuardPinGatePolicy.Mode.ALLOW_PIN_ENTRY && longEnough
        }
        fun syncGateMode(status: ParentPinStatus) {
            gatePinStatus = status
            val unverifiable = status == ParentPinStatus.UNVERIFIABLE
            titleView.text = getString(
                if (unverifiable) R.string.pin_gate_unverifiable_title else R.string.pin_gate_title,
            )
            reasonView.visibility = if (unverifiable) View.GONE else View.VISIBLE
            pin.isEnabled = !unverifiable
            pin.visibility = if (unverifiable) View.GONE else View.VISIBLE
            unlock.visibility = if (unverifiable) View.GONE else View.VISIBLE
            retryButton.visibility = if (unverifiable) View.VISIBLE else View.GONE
            callParentButton.visibility = if (unverifiable) View.VISIBLE else View.GONE
            emergencyCallButton.visibility = if (unverifiable) View.VISIBLE else View.GONE
            emergencyNote.visibility = if (unverifiable) View.VISIBLE else View.GONE
            if (unverifiable) {
                pin.text.clear()
                errorView.text = getString(R.string.pin_gate_unverifiable_message)
            }
            syncUnlockEnabled()
        }
        pin.addTextChangedListener(object : android.text.TextWatcher {
            override fun beforeTextChanged(s: CharSequence?, start: Int, count: Int, after: Int) = Unit
            override fun onTextChanged(s: CharSequence?, start: Int, before: Int, count: Int) =
                syncUnlockEnabled()

            override fun afterTextChanged(s: android.text.Editable?) = Unit
        })
        syncUnlockEnabledRef = { syncUnlockEnabled() }
        syncGateModeRef = { status -> syncGateMode(status) }
        syncGateMode(resolveGatePinStatus())

        retryButton.setOnClickListener {
            pinStore.reopenIfUnreadable()
            refreshLockoutUi()
        }
        callParentButton.setOnClickListener { openParentOrEmergencyDialer(preferParentContact = true) }
        emergencyCallButton.setOnClickListener { openParentOrEmergencyDialer(preferParentContact = false) }

        // osra-security#24: reopening the screen must not hand back a fresh set of tries. The notice is
        // shown immediately, and Continue stays off for as long as the lockout lasts.
        //
        // Two clocks, and only one of them decides: a window is measured on `elapsedRealtime`, which a
        // changed wall clock cannot move. A reboot restarts it, so `anchored` re-anchors the window to a full
        // one from this read — a reboot costs a window, never more than one.
        if (gatePinStatus != ParentPinStatus.UNVERIFIABLE && PinLockout.isLocked(lockedState(), SystemClock.elapsedRealtime())) {
            errorView.text = noticeText()
            unlock.isEnabled = false
        }

        unlock.setOnClickListener {
            // The wall clock is only ever handed to the grace window and the alert; nothing here compares it.
            val now = System.currentTimeMillis()
            val elapsed = SystemClock.elapsedRealtime()
            // osra-security#24: a closed gate refuses **every** PIN, the right one included. Checking this
            // before verify() is what makes the back-off a lockout rather than a message.
            val state = lockedState()
            if (PinLockout.isLocked(state, elapsed)) {
                pin.text.clear()
                errorView.text = noticeText()
                return@setOnClickListener
            }
            val currentStatus = resolveGatePinStatus()
            if (currentStatus == ParentPinStatus.UNVERIFIABLE) {
                pin.text.clear()
                syncGateMode(ParentPinStatus.UNVERIFIABLE)
                return@setOnClickListener
            }
            val entered = pin.text.toString()
            if (pinStore.verify(entered)) {
                // The only thing that resets the count.
                attemptStore.clear()
                if (opensSettings(reason)) TamperState.grantGrace(this, now + TamperScreenPolicy.GRACE_MS)
                if (intent.getBooleanExtra(EXTRA_MANAGE_SPACE, false)) {
                    openManagementScreen(this)
                }
                // #1304 (Ahmed on #1305): a parent who unlocked a Settings screen is often looking for the way to
                // remove OSRA. One line tells them where it is, instead of uninstalling inside the grace window.
                SettingsGuardPostUnlockHint.messageRes(reason, intent.getBooleanExtra(EXTRA_MANAGE_SPACE, false))
                    ?.let { android.widget.Toast.makeText(applicationContext, it, android.widget.Toast.LENGTH_LONG).show() }
                setResult(RESULT_OK)
                finish()
            } else {
                // a read failure during verify() must NOT count an attempt or fire lockout.
                if (resolveGatePinStatus() == ParentPinStatus.UNVERIFIABLE) {
                    pin.text.clear()
                    syncGateMode(ParentPinStatus.UNVERIFIABLE)
                    return@setOnClickListener
                }
                val failed = PinLockout.recordFailure(state, now, elapsed, bootCount())
                if (PinLockout.shouldAlert(failed)) {
                    // One alert per lockout: the parent is told the gate is closed, not told again for each
                    // further attempt inside the same closed gate.
                    attemptStore.write(PinLockout.markedAlerted(failed))
                    TamperAlertWorker.enqueueAndPostImmediately(
                        this,
                        // #792 (Antigravity B1): the lockout has its own type. Sent as TYPE_GUARD_TRIGGERED it
                        // carried a window of 5+ and TamperAlertWorker.bodyFor replaced this sentence with the
                        // five-attempt aggregation, so the parent never read the lock duration.
                        TamperAlertWorker.TYPE_PIN_LOCKOUT,
                        detail = "Parent PIN locked for ${PinLockout.lockWindowMs(failed.failures) / 60_000} minute(s) " +
                            "after ${failed.failures} wrong tries.",
                        eventAtMs = failed.lastFailureMs,
                        attemptCount = failed.failures,
                    )
                } else {
                    attemptStore.write(failed)
                }
                pin.text.clear()
                val attempts = failed.failures
                // #484: the fifth wrong PIN still lands Home. The lockout is what the next open reports.
                if (attempts >= MAX_ATTEMPTS) goHome()
                // #792's notice first: while the gate is shut, the child is told how long, not just "too many".
                // The two sentences below are main's (#725's Arabic campaign) and are kept as they are.
                errorView.text = when {
                    PinLockout.isLocked(failed, SystemClock.elapsedRealtime()) -> noticeText()
                    attempts >= MAX_ATTEMPTS -> getString(R.string.pin_gate_too_many)
                    else -> getString(R.string.pin_gate_wrong)
                }
            }
        }
        back.setOnClickListener { goHome() }

        val basePad = (24 * resources.displayMetrics.density).toInt()
        val contentContainer = LinearLayout(this@TamperGuardActivity).apply {
            orientation = LinearLayout.VERTICAL
            gravity = Gravity.CENTER
            // N1 (Antigravity): the background comes from the same palette as the text, so both move together.
            setBackgroundColor(look.page)
            setPadding(basePad, basePad, basePad, basePad)
            addView(markView)
            addView(titleView)
            addView(reasonView)
            addView(pin)
            addView(errorView)
            addView(unlock)
            addView(retryButton)
            addView(callParentButton)
            addView(emergencyCallButton)
            addView(emergencyNote)
            addView(back)
        }
        val scrollRoot = ScrollView(this).apply {
            isFillViewport = true
            clipToPadding = false
            setBackgroundColor(look.page)
            addView(contentContainer)
        }
        var keyboardHeight = 0
        // With large text Continue began above the keyboard and ended under it (A33, Arabic at 200 %).
        contentContainer.addOnLayoutChangeListener { _, _, _, _, _, _, _, _, _ ->
            if (keyboardHeight > 0 && unlock.visibility == View.VISIBLE) scrollRoot.post {
                val target = GuardPageLook.scrollAboveKeyboard(
                    now = scrollRoot.scrollY,
                    fieldTop = pin.top,
                    buttonBottom = unlock.bottom + basePad / 2,
                    visibleHeight = scrollRoot.height - keyboardHeight,
                )
                scrollRoot.scrollTo(0, target)
            }
        }
        // bounded dp padding + non-compounding SystemBarPadding insets.
        androidx.core.view.ViewCompat.setOnApplyWindowInsetsListener(contentContainer) { view, insets ->
            val bars = insets.getInsets(
                androidx.core.view.WindowInsetsCompat.Type.systemBars() or
                    androidx.core.view.WindowInsetsCompat.Type.displayCutout() or
                    androidx.core.view.WindowInsetsCompat.Type.ime(),
            )
            val p = com.familyshield.agent.setup.SystemBarPadding.of(basePad, bars.left, bars.top, bars.right, bars.bottom)
            view.setPadding(p.left, p.top, p.right, p.bottom)
            keyboardHeight = insets.getInsets(androidx.core.view.WindowInsetsCompat.Type.ime()).bottom
            // The keyboard needs the room, so that Continue stays in reach.
            markView.visibility = if (insets.isVisible(androidx.core.view.WindowInsetsCompat.Type.ime())) View.GONE else View.VISIBLE
            insets
        }
        setContentView(scrollRoot)
        androidx.core.view.ViewCompat.requestApplyInsets(scrollRoot)
    }

    // #533 review: the guard's debounce reads these — it may skip a protection screen only while the gate is in
    // front. onPause completes before the next activity resumes, so a screen that comes back over a paused gate
    // is always judged.
    //
    // #792 (Antigravity S1): both guard activities are `singleTask`, so a re-entry through Recents or
    // `onNewIntent` never re-runs `onCreate`. A lockout that expired while the screen was backgrounded left its
    // banner up with Continue disabled, and a live one kept the button in whatever state the field last set.
    // Both are refreshed from the stored state on every resume.
    override fun onResume() {
        super.onResume()
        GuardGateState.lastResumedMs = System.currentTimeMillis()
        GuardGateState.showing = true
        onSharingChanged(isInMultiWindowMode)
        refreshLockoutUi()
    }

    /**
     * The banner and the button, from the stored state — see [onResume] (#792, Antigravity S1).
     *
     * Codex on #792: running this only in `onResume` leaves both stale for the rest of the window. A screen
     * that stays in front when the lockout ends keeps "locked" text above a Continue that only becomes
     * pressable once the parent types again or leaves and returns. So the refresh also schedules itself for
     * the instant the window ends — one delayed post, cancelled whenever the state says unlocked and in
     * [onDestroy], which keeps it from outliving the screen.
     */
    private fun resolveGatePinStatus(): ParentPinStatus {
        val deviceId = if (::settings.isInitialized) settings.deviceIdSync() else null
        val setupDone = com.familyshield.agent.setup.SetupCompletionStore.isCompletedForDevice(applicationContext, deviceId)
        return pinStore.resolveStatus(deviceId = deviceId, setupCompletedOnce = setupDone)
    }

    private fun openParentOrEmergencyDialer(preferParentContact: Boolean) {
        val phoneE164 = if (preferParentContact && ::rules.isInitialized) {
            rules.cachedRules()?.parentCall?.contacts?.firstOrNull()?.phoneE164?.trim()?.takeIf { it.isNotEmpty() }
        } else {
            null
        }
        runCatching {
            startActivity(
                Intent(Intent.ACTION_DIAL).apply {
                    addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                    if (phoneE164 != null) {
                        data = Uri.parse(com.familyshield.agent.ui.callparent.CallParentPolicy.dialUri(phoneE164))
                    }
                },
            )
        }
    }

    private fun refreshLockoutUi() {
        if (!::errorView.isInitialized) return
        val status = resolveGatePinStatus()
        syncGateModeRef?.invoke(status)
        if (status == ParentPinStatus.UNVERIFIABLE) {
            lockoutRefresh?.let { handler.removeCallbacks(it) }
            lockoutRefresh = null
            return
        }
        val elapsed = SystemClock.elapsedRealtime()
        val state = lockedState()
        val locked = PinLockout.isLocked(state, elapsed)
        errorView.text = if (locked) noticeText() else ""
        syncUnlockEnabledRef?.invoke()
        lockoutRefresh?.let { handler.removeCallbacks(it) }
        lockoutRefresh = null
        if (!locked) return
        // A quarter second past the boundary: the reachability check is `now - lastFailure < window`, so
        // posting exactly at the boundary can land one millisecond early and re-arm itself forever.
        val delayMs = PinLockout.remainingMs(state, elapsed) + LOCKOUT_REFRESH_SLACK_MS
        handler.postDelayed(
            Runnable {
                lockoutRefresh = null
                refreshLockoutUi()
            }.also { lockoutRefresh = it },
            delayMs,
        )
    }

    /** Posts the lockout re-check; see [refreshLockoutUi]. Main looper: it touches views. */
    private val handler = android.os.Handler(android.os.Looper.getMainLooper())
    private var lockoutRefresh: Runnable? = null

    /** A quarter second of slack past the window; see the delay in [refreshLockoutUi]. */
    private val LOCKOUT_REFRESH_SLACK_MS = 250L

    private fun bootCount(): Int = runCatching {
        Settings.Global.getInt(contentResolver, Settings.Global.BOOT_COUNT, PinLockout.NO_BOOT)
    }.getOrDefault(PinLockout.NO_BOOT)

    /** The stored state with a window carried across a reboot re-anchored to now (#792, Claude's condition). */
    private fun lockedState(): PinLockout.State {
        val stored = attemptStore.read()
        val state = PinLockout.anchored(stored, System.currentTimeMillis(), SystemClock.elapsedRealtime(), bootCount())
        if (state != stored) attemptStore.write(state)
        return state
    }

    private fun noticeText(): String {
        val minutes = PinLockout.remainingMinutes(lockedState(), SystemClock.elapsedRealtime())
        return resources.getQuantityString(R.plurals.pin_locked_notice, minutes, minutes)
    }

    override fun onPause() {
        GuardGateState.showing = false
        GuardGateState.multiWindow = false
        super.onPause()
    }

    override fun onMultiWindowModeChanged(isInMultiWindowMode: Boolean, newConfig: Configuration) {
        super.onMultiWindowModeChanged(isInMultiWindowMode, newConfig)
        onSharingChanged(isInMultiWindowMode)
    }

    /** A re-check posted for a lockout boundary must not outlive the screen (see [refreshLockoutUi]). */
    override fun onDestroy() {
        lockoutRefresh?.let { handler.removeCallbacks(it) }
        lockoutRefresh = null
        super.onDestroy()
    }

    private fun goHome() {
        com.familyshield.agent.setup.DeviceSetupHandoffGate.clear()
        if (guardGate) GuardGateState.lastDismissedHomeMs = System.currentTimeMillis()
        setResult(RESULT_CANCELED)
        if (guardGate && com.familyshield.agent.services.AccessibilityMonitorService.requestSettingsTaskTeardownOnDismiss()) {
            // #1717: the accessibility service raised an opaque cover and will pop the stale
            // protected Settings/MIUI page underneath with BACK before sending the phone Home,
            // so opening another Settings page later cannot resurface it and over-count attempts.
            finishAndRemoveTask()
            finish()
            return
        }
        if (returnsToRing()) {
            // The ring screen that opened this gate is right underneath, in the same task. Closing the gate shows it
            // at once; going Home first would leave its return to a window event of the launcher.
            finish()
            return
        }
        startActivity(
            android.content.Intent(android.content.Intent.ACTION_MAIN)
                .addCategory(android.content.Intent.CATEGORY_HOME)
                .addFlags(android.content.Intent.FLAG_ACTIVITY_NEW_TASK),
        )
        finish()
    }

    /** Only the gate the ring screen opened, and only while the ring still runs; every other gate goes Home. */
    private fun returnsToRing(): Boolean =
        !guardGate && callingActivity?.className == com.familyshield.agent.commands.RingActivity::class.java.name &&
            com.familyshield.agent.commands.Ringer.isRinging

    /**
     * osra-security#7: true only for the gate the accessibility guard opens. An in-app gate protects an action
     * that runs only after the PIN, so sharing the screen exposes nothing there, and refusing would lose the
     * result its caller waits for.
     */
    protected open val guardGate: Boolean = false

    /**
     * osra-security#7: the guard's gate sharing the screen covers nothing (the protection screen stays usable in
     * the other half). It is already alone in a non-resizeable task, so relaunching cannot help: it goes Home.
     * Any gate sets the flag, which tells the guard to judge every protection screen again meanwhile.
     */
    private fun onSharingChanged(inMultiWindow: Boolean) {
        GuardGateState.multiWindow = inMultiWindow
        if (GuardMultiWindowPolicy.goHome(guardGate, inMultiWindow)) goHome()
    }

    companion object {
        const val EXTRA_REASON = "reason"
        const val EXTRA_MANAGE_SPACE = "manage_space"
        const val REASON_SETTINGS = "settings"
        const val REASON_PARENT_SETTINGS = "parent_settings"
        const val REASON_ALREADY_SET = "already_set"
        const val REASON_REPAIR = "repair"
        const val REASON_REMOVE = "remove"
        const val REASON_RING = "ring"
        const val REASON_BATTERY = "battery"

        /** ADR-0098: the PIN for the battery steps opens those steps and nothing else. */
        internal fun opensSettings(reason: String): Boolean = reason != REASON_BATTERY

        internal fun openManagementScreen(context: android.content.Context) {
            runCatching {
                val deviceId = runCatching {
                    dagger.hilt.android.EntryPointAccessors.fromApplication(
                        context.applicationContext,
                        com.familyshield.agent.di.WorkerEntryPoint::class.java,
                    ).agentSettings().deviceIdSync()
                }.getOrNull()
                val token = com.familyshield.agent.setup.DeviceSetupHandoffGate.authorize(
                    deviceId = deviceId,
                    nowElapsedMs = SystemClock.elapsedRealtime(),
                )
                context.startActivity(
                    android.content.Intent(context, com.familyshield.agent.setup.PairingActivity::class.java)
                        .addFlags(android.content.Intent.FLAG_ACTIVITY_NEW_TASK or android.content.Intent.FLAG_ACTIVITY_CLEAR_TOP)
                        .putExtra(com.familyshield.agent.setup.PairingActivity.EXTRA_OPEN_DEVICE_SETUP, true)
                        .putExtra(com.familyshield.agent.setup.PairingActivity.EXTRA_OPEN_DEVICE_SETUP_TOKEN, token),
                )
            }
        }
    }
}

/**
 * Pure policy for `<application android:manageSpaceActivity=".security.TamperGuardTaskActivity">`
 * (osra-security#78, Ahmed review item 3).
 *
 * When Android / MIUI App Info routes "Clear data" / "Manage space" into OSRA:
 * - An unauthenticated child on a paired, setup-completed device hits the Parent PIN gate first,
 *   and only after entering a valid Parent PIN is routed to OSRA's management screen
 *   (`PairingActivity` with `EXTRA_OPEN_DEVICE_SETUP`, exposing `Re-pair` and `Remove protection`).
 * - A parent already inside the 2-minute PIN grace window (or on an unpaired / incomplete device)
 *   opens that management screen immediately instead of hitting a dead-end `finish()`.
 */
object ManageSpaceGatePolicy {
    enum class Action {
        FINISH_UNLINKING,
        OPEN_MANAGEMENT_DIRECTLY,
        REQUIRE_PIN_THEN_OPEN_MANAGEMENT,
    }

    fun decide(
        paired: Boolean,
        unlinkPending: Boolean,
        setupCompletedOnce: Boolean,
        pinConfigured: Boolean,
        consentPaused: Boolean,
        nowMs: Long,
        graceUntilMs: Long,
        sanctionedUntilMs: Long,
    ): Action {
        if (unlinkPending) return Action.FINISH_UNLINKING
        val inGraceOrSanctioned = nowMs < graceUntilMs || nowMs < sanctionedUntilMs
        if (!paired || !setupCompletedOnce || !pinConfigured || consentPaused || inGraceOrSanctioned) {
            return Action.OPEN_MANAGEMENT_DIRECTLY
        }
        return Action.REQUIRE_PIN_THEN_OPEN_MANAGEMENT
    }
}

/**
 * osra-security#7: the gate the accessibility guard opens. Same screen as [TamperGuardActivity], declared with
 * its own task affinity, so it is the root of a task that is not resizeable. In OSRA's own task (the old
 * launch), the task's root was the status screen, which is resizeable, so Recents offered split screen for it;
 * and a correct PIN finished the gate into that status screen instead of the screen the parent had opened.
 * In-app callers keep [TamperGuardActivity]: they wait for its result, which a separate task cannot return.
 */
class TamperGuardTaskActivity : TamperGuardActivity() {
    override val guardGate: Boolean = true

    override fun onCreate(savedInstanceState: Bundle?) {
        if (savedInstanceState == null && !intent.hasExtra(EXTRA_REASON)) {
            val action = runCatching {
                val entry = dagger.hilt.android.EntryPointAccessors.fromApplication(
                    applicationContext,
                    com.familyshield.agent.di.WorkerEntryPoint::class.java,
                )
                val settings = entry.agentSettings()
                val nowMs = System.currentTimeMillis()
                val setupCompleted = com.familyshield.agent.setup.SetupCompletionStore.isCompletedForDevice(
                    applicationContext,
                    settings.deviceIdSync(),
                )
                val pinStatus = entry.parentPinStore().resolveStatus(
                    deviceId = settings.deviceIdSync(),
                    setupCompletedOnce = setupCompleted,
                )
                val decision = ManageSpaceGatePolicy.decide(
                    paired = settings.isManagedWhenAlreadyActiveSync(),
                    unlinkPending = settings.unlinkPendingSync(),
                    setupCompletedOnce = setupCompleted,
                    pinConfigured = pinStatus.guardsArmed,
                    consentPaused = entry.consentState().removalReleased(),
                    nowMs = nowMs,
                    graceUntilMs = TamperState.graceUntil(applicationContext),
                    sanctionedUntilMs = TamperState.sanctionedRemovalUntil(applicationContext),
                )
                if (decision == ManageSpaceGatePolicy.Action.REQUIRE_PIN_THEN_OPEN_MANAGEMENT) {
                    val attempt = GuardAttemptWindow.record(
                        TamperState.guardAttemptWindow(applicationContext),
                        nowMs,
                        TamperScreen.APP_INFO.name.lowercase(),
                    )
                    TamperState.setGuardAttemptWindow(applicationContext, attempt.state)
                    TamperAlertWorker.enqueueAndPostGuardTriggeredImmediately(
                        applicationContext,
                        detail = "Screen: app_info manage_space",
                        window = attempt.state,
                    )
                }
                decision
            }.getOrDefault(ManageSpaceGatePolicy.Action.REQUIRE_PIN_THEN_OPEN_MANAGEMENT)

            when (action) {
                ManageSpaceGatePolicy.Action.FINISH_UNLINKING -> {
                    super.onCreate(savedInstanceState)
                    finish()
                    return
                }
                ManageSpaceGatePolicy.Action.OPEN_MANAGEMENT_DIRECTLY -> {
                    openManagementScreen(this)
                    super.onCreate(savedInstanceState)
                    finish()
                    return
                }
                ManageSpaceGatePolicy.Action.REQUIRE_PIN_THEN_OPEN_MANAGEMENT -> {
                    intent.putExtra(EXTRA_REASON, REASON_REMOVE)
                    intent.putExtra(EXTRA_MANAGE_SPACE, true)
                }
            }
        }
        super.onCreate(savedInstanceState)
    }
}

/**
 * #1304: which line, if any, follows a correct parent PIN. Only the Settings guard gets the "where to remove OSRA"
 * hint: Re-pair, Remove and Ring are already the action the parent asked for, and the App-info route opens the
 * management screen itself.
 */
object SettingsGuardPostUnlockHint {
    fun messageRes(reason: String, manageSpace: Boolean): Int? =
        if (reason == TamperGuardActivity.REASON_SETTINGS && !manageSpace) {
            com.familyshield.agent.R.string.pin_gate_settings_unlocked_hint
        } else {
            null
        }
}

/**
 * Pure gate decision for [TamperGuardActivity]:
 * when [ParentPinStatus.UNVERIFIABLE], the gate accepts NO PIN, counts NO attempt, never unlocks,
 * and exposes non-destructive Retry, Call a parent, and Emergency calling without a PIN.
 */
object TamperGuardPinGatePolicy {
    enum class Mode(
        val acceptsPin: Boolean,
        val countsAttempt: Boolean,
        val offersRetry: Boolean,
        val offersCallParent: Boolean,
        val offersEmergencyCall: Boolean,
    ) {
        ALLOW_PIN_ENTRY(
            acceptsPin = true,
            countsAttempt = true,
            offersRetry = false,
            offersCallParent = false,
            offersEmergencyCall = false,
        ),
        LOCKED_OUT(
            acceptsPin = false,
            countsAttempt = false,
            offersRetry = false,
            offersCallParent = false,
            offersEmergencyCall = false,
        ),
        UNVERIFIABLE_HOLD(
            acceptsPin = false,
            countsAttempt = false,
            offersRetry = true,
            offersCallParent = true,
            offersEmergencyCall = true,
        ),
    }

    fun decide(pinStatus: ParentPinStatus, locked: Boolean): Mode = when {
        pinStatus == ParentPinStatus.UNVERIFIABLE -> Mode.UNVERIFIABLE_HOLD
        locked -> Mode.LOCKED_OUT
        else -> Mode.ALLOW_PIN_ENTRY
    }

    /** Optional behavioral seam for the Continue handler (A1). */
    enum class ContinueOutcome {
        LOCKED_OUT,
        UNVERIFIABLE_HOLD,
        UNLOCKED,
        WRONG_PIN,
    }

    fun handleContinueSubmit(
        isLocked: Boolean,
        resolvePinStatus: () -> ParentPinStatus,
        verifyPin: () -> Boolean,
    ): ContinueOutcome {
        if (isLocked) return ContinueOutcome.LOCKED_OUT
        if (resolvePinStatus() == ParentPinStatus.UNVERIFIABLE) return ContinueOutcome.UNVERIFIABLE_HOLD
        if (verifyPin()) return ContinueOutcome.UNLOCKED
        if (resolvePinStatus() == ParentPinStatus.UNVERIFIABLE) return ContinueOutcome.UNVERIFIABLE_HOLD
        return ContinueOutcome.WRONG_PIN
    }
}
