package com.familyshield.agent.setup

import com.familyshield.agent.security.ParentPinStatus

/** Which screen the pairing activity shows for a paired device. */
enum class PairedScreen { SET_PIN, STATUS, UNVERIFIABLE_RETRY }

/**
 * Guided post-pairing onboarding stage (`#966` review follow-up).
 *
 * Pairing is saved before the PIN and guided permissions run, so an activity recreation or a
 * return from an OS permission prompt / Settings screen must preserve the active stage until the
 * parent reaches explicit completion.
 */
enum class GuidedStage {
    SET_PIN,
    PROTECTION_SETUP,
    STALE_KNOX_ADMIN,
    PERMISSION_STEP,
    CHECKLIST,
    COMPLETE,
    STATUS,

    /** Protection was just removed with the parent PIN: the page says so and offers what comes next. */
    PROTECTION_OFF,
}

/** What a paired phone's `onResume` does; see [SetupResumePolicy.pairedResumeAction]. */
enum class PairedResumeAction {
    /** Parent settings is on screen behind a prompt this screen opened itself: keep it there. */
    KEEP_PARENT_SETTINGS,

    /** Render the resolved paired stage (Child Home once setup is finished). */
    RENDER_STAGE,

    /** A guided setup stage is active: re-read the grants and continue it. */
    CONTINUE_SETUP,
}

/** Explicit Back navigation action for the active guided stage. */
enum class BackAction {
    TO_PERMISSION_STEP,
    TO_PROTECTION_SETUP,
    TO_STATUS,
    TO_PARENT_SETTINGS,
    SYSTEM_DEFAULT,
}

/**
 * ADR-0010 §2: "Before a PIN exists nothing is gated — pairing sets one, so that window is the setup
 * screen only." The PIN step was shown once, right after the claim was approved; a relaunch at that
 * moment (the #440 Flip4 run: the tester switched apps to tap Allow) went to the status screen, where
 * Set parent PIN was an optional button and every guarded action ran without a PIN.
 *
 * A paired device with no PIN therefore always resumes on the PIN step, so the ungated window stays
 * the setup screen, as the ADR says. Who sets the PIN is unchanged: whoever holds the phone at pairing.
 */
object SetupResumePolicy {
    fun pairedScreen(pinConfigured: Boolean): PairedScreen =
        if (pinConfigured) PairedScreen.STATUS else PairedScreen.SET_PIN

    /**
     * Three-way PIN status variant: routes [ParentPinStatus.UNVERIFIABLE]
     * to [PairedScreen.UNVERIFIABLE_RETRY] — never [PairedScreen.SET_PIN] and never [PairedScreen.STATUS].
     */
    fun pairedScreen(pinStatus: ParentPinStatus): PairedScreen = when (pinStatus) {
        ParentPinStatus.SET -> PairedScreen.STATUS
        ParentPinStatus.CONFIRMED_ABSENT -> PairedScreen.SET_PIN
        ParentPinStatus.UNVERIFIABLE -> PairedScreen.UNVERIFIABLE_RETRY
    }

    /**
     * Resolves the paired stage on launch or recreation: missing PIN forces [GuidedStage.SET_PIN],
     * an in-progress [activeStage] stays active, and an already-completed paired launch opens [GuidedStage.STATUS].
     */
    fun resolvePairedStage(pinConfigured: Boolean, activeStage: GuidedStage?): GuidedStage {
        if (!pinConfigured) return GuidedStage.SET_PIN
        return activeStage ?: GuidedStage.STATUS
    }

    /**
     * Three-way PIN status variant: returns `null` when
     * [pinStatus] is [ParentPinStatus.UNVERIFIABLE] so the caller routes to non-destructive Retry
     * instead of [GuidedStage.SET_PIN].
     */
    fun resolvePairedStage(pinStatus: ParentPinStatus, activeStage: GuidedStage?): GuidedStage? = when (pinStatus) {
        ParentPinStatus.UNVERIFIABLE -> null
        ParentPinStatus.CONFIRMED_ABSENT -> GuidedStage.SET_PIN
        ParentPinStatus.SET -> activeStage ?: GuidedStage.STATUS
    }

    /**
     * #1647 Item A: resolves what a paired phone renders on a launcher open or resume.
     *
     * - Missing parent PIN (ADR-0010 §2): stays on [GuidedStage.SET_PIN].
     * - Explicit PIN-verified management handoff (`openDeviceSetup = true`): opens [GuidedStage.STATUS].
     * - Returning from an OS Settings / permission prompt started by active setup (`returningFromSetupPrompt = true`):
     *   preserves [activeStage].
     * - Otherwise (launcher open or returning after leaving OSRA to Home on a paired phone with PIN):
     *   always opens [GuidedStage.STATUS] (Child Home) — never stuck on [GuidedStage.COMPLETE] (Step 3 of 3)
     *   or an abandoned setup screen.
     */
    fun resolvePairedLaunchStage(
        pinConfigured: Boolean,
        activeStage: GuidedStage?,
        openDeviceSetup: Boolean,
        returningFromSetupPrompt: Boolean,
    ): GuidedStage {
        if (!pinConfigured) return GuidedStage.SET_PIN
        if (openDeviceSetup) return GuidedStage.STATUS
        if (returningFromSetupPrompt && activeStage != null) return activeStage
        return GuidedStage.STATUS
    }

    /** Three-way PIN status variant: `null` on [ParentPinStatus.UNVERIFIABLE]. */
    fun resolvePairedLaunchStage(
        pinStatus: ParentPinStatus,
        activeStage: GuidedStage?,
        openDeviceSetup: Boolean,
        returningFromSetupPrompt: Boolean,
    ): GuidedStage? = when (pinStatus) {
        ParentPinStatus.UNVERIFIABLE -> null
        ParentPinStatus.CONFIRMED_ABSENT -> GuidedStage.SET_PIN
        ParentPinStatus.SET -> resolvePairedLaunchStage(
            pinConfigured = true,
            activeStage = activeStage,
            openDeviceSetup = openDeviceSetup,
            returningFromSetupPrompt = returningFromSetupPrompt,
        )
    }

    /**
     * #1705: what `onResume` does on a paired phone.
     *
     * Android delivers an activity result *before* `onResume`. After a correct parent PIN the guarded action
     * runs first (it opens parent settings), and `onResume` used to follow with "stage is STATUS, render it",
     * which is Child Home, so the parent was dropped back out of settings they had just unlocked. The same
     * resume also replaced parent settings with Child Home behind the Re-pair confirmation, whose PIN is
     * asked from inside parent settings.
     *
     * Parent settings is kept only when all of these hold: a PIN exists, no guided stage is active, parent
     * settings is the screen on display, and this resume is the return from a prompt this screen opened
     * itself. A plain return from Home or another app is not such a return: `onStop` has already closed parent
     * settings by then ([shouldResetToChildHomeOnBackground]), and a PIN prompt that was cancelled closes it
     * too, so it never comes back without a PIN.
     */
    fun pairedResumeAction(
        pinConfigured: Boolean,
        activeStage: GuidedStage?,
        parentSettingsVisible: Boolean,
        returningFromOwnPrompt: Boolean,
        restoredFromConfigChange: Boolean = false,
    ): PairedResumeAction = when {
        activeStage != null && activeStage != GuidedStage.STATUS -> PairedResumeAction.CONTINUE_SETUP
        pinConfigured && parentSettingsVisible && (returningFromOwnPrompt || restoredFromConfigChange) ->
            PairedResumeAction.KEEP_PARENT_SETTINGS
        else -> PairedResumeAction.RENDER_STAGE
    }

    /**
     * #1754: whether `onCreate` keeps Parent Settings (legacy status view) on display instead of
     * routing through `renderStage(GuidedStage.STATUS)` -> `finishGuidedSetupAndShowStatus()`,
     * which clears `forceLegacyStatusView` and draws Child Home.
     *
     * True only when a PIN is configured, the resolved paired stage is [GuidedStage.STATUS], and
     * Parent Settings was explicitly authorized on this create pass (an in-process configuration
     * change carry or a fresh single-use [DeviceSetupHandoffGate] approval).
     */
    fun shouldKeepParentSettingsOnCreate(
        pinConfigured: Boolean,
        stage: GuidedStage,
        parentSettingsAuthorized: Boolean,
    ): Boolean = pinConfigured && stage == GuidedStage.STATUS && parentSettingsAuthorized

    /**
     * osra-security#143: how long after this screen opened a prompt of its own a return may still find parent
     * settings open. The app's existing rule for how long an entered PIN stays good
     * ([com.familyshield.agent.security.TamperScreenPolicy.GRACE_MS], 2 minutes), counted from the moment the
     * prompt was opened.
     */
    const val OWN_PROMPT_RETURN_WINDOW_MS: Long = com.familyshield.agent.security.TamperScreenPolicy.GRACE_MS

    /**
     * osra-security#143: parent settings is kept open behind a prompt the screen opened itself, and nothing else
     * ages that. For an OS page that returns no result (Accessibility settings), Android gives the app no way to
     * tell Back from "Home, then OSRA from Recents an hour later", so time is the control: a return counts only
     * within [OWN_PROMPT_RETURN_WINDOW_MS] of the prompt being opened. Both readings are on the monotonic clock
     * (`SystemClock.elapsedRealtime()`), so changing the phone's time does not extend it; a missing or future
     * stamp (a reboot resets that clock) is never fresh.
     */
    fun ownPromptReturnIsFresh(openedAtElapsedMs: Long, nowElapsedMs: Long): Boolean =
        openedAtElapsedMs > 0L &&
            nowElapsedMs >= openedAtElapsedMs &&
            nowElapsedMs - openedAtElapsedMs <= OWN_PROMPT_RETURN_WINDOW_MS

    /**
     * #1725: whether a redraw of the paired status screen keeps parent settings on display.
     *
     * A prompt opened from parent settings (VPN consent for the web filter, the admin sheet, a location
     * prompt) reports its result to the activity, and two rows redraw the screen a moment after their tap.
     * Each used to draw the STATUS stage, which is Child Home, so the parent had to enter the PIN again.
     *
     * Parent settings is only ever on display after the PIN was passed, and `onStop` or a refused PIN closes
     * it, so "it is on display now" is the whole condition: a redraw never opens it, it only stops closing it.
     * An active guided stage is not a status redraw and is left to the setup flow.
     */
    fun statusRefreshKeepsParentSettings(
        pinConfigured: Boolean,
        activeStage: GuidedStage?,
        parentSettingsVisible: Boolean,
    ): Boolean =
        pinConfigured && parentSettingsVisible && (activeStage == null || activeStage == GuidedStage.STATUS)

    /**
     * #1647 Item A: when the user leaves OSRA to Home or another app (not opening an OS Settings/grant/PIN
     * prompt from setup), reset paired UI back to Child Home so the next launcher tap never exposes an
     * unlocked legacy setup/status screen or leaves the user stuck on Step 3 of 3 ([GuidedStage.COMPLETE]).
     */
    fun shouldResetToChildHomeOnBackground(
        paired: Boolean,
        pinConfigured: Boolean,
        activeStage: GuidedStage?,
        legacyStatusVisible: Boolean,
        awaitingExternalSetupReturn: Boolean,
    ): Boolean {
        if (!paired || !pinConfigured || awaitingExternalSetupReturn) return false
        if (legacyStatusVisible) return true
        return activeStage != null && activeStage != GuidedStage.STATUS && activeStage != GuidedStage.SET_PIN
    }

    /**
     * #1647 Item A: whether Child Home displays the compact "Finish setup" row (behind the parent PIN).
     * Shown when Step 3 of 3 ("Your family rules") was left unfinished or required grants are still missing.
     */
    fun shouldShowFinishSetupRow(
        finalPagePending: Boolean,
        requiredGrantsComplete: Boolean,
    ): Boolean = finalPagePending || !requiredGrantsComplete

    /**
     * Computes the stage after returning from an OS permission prompt, admin sheet, or Settings
     * screen (`onResume` or `ActivityResultLauncher`) so an in-progress guided flow advances cleanly
     * without prematurely dropping back to [GuidedStage.STATUS].
     */
    fun stageAfterPermissionReturn(
        pinConfigured: Boolean,
        currentStage: GuidedStage?,
        isAdminActive: Boolean,
        staleKnox: Boolean,
        canComplete: Boolean,
        forceChecklist: Boolean,
    ): GuidedStage {
        if (!pinConfigured) return GuidedStage.SET_PIN
        if (staleKnox) return GuidedStage.STALE_KNOX_ADMIN
        return when (currentStage) {
            GuidedStage.SET_PIN -> GuidedStage.SET_PIN
            GuidedStage.PROTECTION_SETUP, GuidedStage.STALE_KNOX_ADMIN -> {
                if (isAdminActive) {
                    guidedPostProtectionStage(canComplete = canComplete, forceChecklist = forceChecklist)
                } else {
                    currentStage
                }
            }
            GuidedStage.PERMISSION_STEP -> if (canComplete) GuidedStage.COMPLETE else GuidedStage.PERMISSION_STEP
            GuidedStage.CHECKLIST -> GuidedStage.CHECKLIST
            GuidedStage.COMPLETE -> GuidedStage.COMPLETE
            GuidedStage.PROTECTION_OFF -> if (isAdminActive) GuidedStage.STATUS else GuidedStage.PROTECTION_OFF
            GuidedStage.STATUS, null -> GuidedStage.STATUS
        }
    }

    /** Three-way PIN status variant: `null` on [ParentPinStatus.UNVERIFIABLE]. */
    fun stageAfterPermissionReturn(
        pinStatus: ParentPinStatus,
        currentStage: GuidedStage?,
        isAdminActive: Boolean,
        staleKnox: Boolean,
        canComplete: Boolean,
        forceChecklist: Boolean,
    ): GuidedStage? = when (pinStatus) {
        ParentPinStatus.UNVERIFIABLE -> null
        ParentPinStatus.CONFIRMED_ABSENT -> GuidedStage.SET_PIN
        ParentPinStatus.SET -> stageAfterPermissionReturn(
            pinConfigured = true,
            currentStage = currentStage,
            isAdminActive = isAdminActive,
            staleKnox = staleKnox,
            canComplete = canComplete,
            forceChecklist = forceChecklist,
        )
    }

    fun guidedPostProtectionStage(canComplete: Boolean, forceChecklist: Boolean): GuidedStage = when {
        canComplete -> GuidedStage.COMPLETE
        forceChecklist -> GuidedStage.CHECKLIST
        else -> GuidedStage.PERMISSION_STEP
    }

    /**
     * Explicit Back behavior for guided onboarding stages. A list or step opened from parent settings goes back there
     * while that visit lasts ([parentSettingsVisible]); from Child Home's "Finish setup" it goes back to Child Home.
     */
    fun backAction(
        stage: GuidedStage?,
        firstRun: Boolean,
        hasRemainingStep: Boolean = true,
        parentSettingsVisible: Boolean = false,
    ): BackAction = when (stage) {
        GuidedStage.CHECKLIST -> when {
            !firstRun -> if (parentSettingsVisible) BackAction.TO_PARENT_SETTINGS else BackAction.TO_STATUS
            hasRemainingStep -> BackAction.TO_PERMISSION_STEP
            else -> BackAction.SYSTEM_DEFAULT
        }
        GuidedStage.PERMISSION_STEP -> when {
            firstRun -> BackAction.SYSTEM_DEFAULT
            parentSettingsVisible -> BackAction.TO_PARENT_SETTINGS
            else -> BackAction.TO_STATUS
        }
        GuidedStage.COMPLETE -> if (!firstRun) BackAction.TO_STATUS else BackAction.SYSTEM_DEFAULT
        GuidedStage.PROTECTION_OFF -> BackAction.TO_STATUS
        GuidedStage.STALE_KNOX_ADMIN -> BackAction.TO_PROTECTION_SETUP
        else -> BackAction.SYSTEM_DEFAULT
    }
}

/**
 * Process-local, device-bound, single-use approval for opening the parent setup/status view
 * after an internal parent-PIN check (osra-security#138).
 *
 * Because `PairingActivity` is exported as the launcher, intent extras alone are untrusted.
 * `TamperGuardActivity.openManagementScreen` calls [authorize] with a single-use token bound to
 * the current paired `deviceId`; `PairingActivity.consumeOpenDeviceSetupIntent` calls
 * [consumeIfAuthorized], which atomically clears any pending approval on read and rejects
 * missing, mismatched, expired, or replayed handoffs so unauthorized callers land on Child Home.
 */
object DeviceSetupHandoffGate {
    const val HANDOFF_TTL_MS: Long = 30_000L

    private data class Approval(
        val token: String,
        val deviceId: String?,
        val issuedAtElapsedMs: Long,
    )

    private val pending = java.util.concurrent.atomic.AtomicReference<Approval?>(null)

    fun authorize(
        deviceId: String?,
        nowElapsedMs: Long,
        token: String = java.util.UUID.randomUUID().toString(),
    ): String {
        val normalizedDeviceId = deviceId?.trim()?.takeIf { it.isNotEmpty() }
        pending.set(Approval(token = token, deviceId = normalizedDeviceId, issuedAtElapsedMs = nowElapsedMs))
        return token
    }

    fun consumeIfAuthorized(
        token: String?,
        currentDeviceId: String?,
        nowElapsedMs: Long,
    ): Boolean {
        val approval = pending.getAndSet(null) ?: return false
        val presented = token?.trim()?.takeIf { it.isNotEmpty() } ?: return false
        if (presented != approval.token) return false
        val normalizedCurrent = currentDeviceId?.trim()?.takeIf { it.isNotEmpty() }
        if (approval.deviceId != null && approval.deviceId != normalizedCurrent) return false
        val ageMs = nowElapsedMs - approval.issuedAtElapsedMs
        return ageMs in 0L..HANDOFF_TTL_MS
    }

    fun clear() {
        pending.set(null)
    }
}

/**
 * #1754: process-local, device-bound, single-use carry for keeping Parent Settings visible
 * across an in-process configuration change (fold/rotation) only.
 *
 * Armed in `onSaveInstanceState` only when `isChangingConfigurations && legacyStatusVisible`,
 * cleared on any non-config-change `onStop`, refused PIN, stale return, or launcher tap, and
 * atomically consumed in `onCreate` when `savedInstanceState` also carries
 * `KEY_LEGACY_STATUS_VISIBLE`. Process death starts a fresh process with no carry token,
 * preserving `osra-security#143`.
 */
object ParentSettingsConfigChangeCarry {
    private val pendingDeviceId = java.util.concurrent.atomic.AtomicReference<String?>(null)
    private val armed = java.util.concurrent.atomic.AtomicBoolean(false)

    fun arm(deviceId: String?) {
        pendingDeviceId.set(deviceId?.trim()?.takeIf { it.isNotEmpty() })
        armed.set(true)
    }

    fun consume(currentDeviceId: String?): Boolean {
        if (!armed.getAndSet(false)) return false
        val expected = pendingDeviceId.getAndSet(null)
        val normalizedCurrent = currentDeviceId?.trim()?.takeIf { it.isNotEmpty() }
        return expected == null || expected == normalizedCurrent
    }

    fun clear() {
        armed.set(false)
        pendingDeviceId.set(null)
    }
}
