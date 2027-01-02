package com.familyshield.agent.setup

import android.app.AppOpsManager
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.os.PowerManager
import android.provider.Settings
import android.util.Log
import java.security.MessageDigest

/** Classification of Xiaomi/MIUI Autostart AppOp (`10008`). */
enum class MiuiAutostartState {
    /** Non-Xiaomi device, or `OP_AUTO_START` (`10008`) explicitly reports `MODE_ALLOWED`. */
    ALLOWED,

    /** `OP_AUTO_START` (`10008`) explicitly reports a non-allowed mode (never overridable by confirmation). */
    DENIED,

    /** Xiaomi-family device where `OP_AUTO_START` could not be read via AppOps reflection. */
    UNREADABLE,
}

/**
 * Which Settings screen Xiaomi's `Grant.BATTERY` onboarding step should open next (osra-security#78).
 *
 * Live Redmi capture (`osra-security#78#7242473626`) showed two MIUI-specific facts:
 * 1. `MIUIOP(10008)` (`OP_AUTO_START`) **is** readable (`ignore` -> `allow`), so Autostart must be
 *    requested and verified **first** via [NextBatteryStep.OPEN_MIUI_AUTOSTART] rather than gated
 *    behind `PowerManager.isIgnoringBatteryOptimizations`.
 * 2. MIUI redirects `Settings.ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS` to PowerKeeper's
 *    `HiddenAppsConfigActivity` ("Battery saver -> No restrictions"), which updates PowerKeeper's
 *    private DB without adding the app to Android's `deviceidle whitelist`
 *    (`isIgnoringBatteryOptimizations` stays `false`). Once Autostart is granted and the parent has
 *    opened an explicit MIUI OEM battery-saver screen, [shouldOfferConfirmation] exposes the explicit
 *    parent confirmation button (gated behind `requirePin` whenever a parent PIN is configured) so
 *    setup neither fails open nor loops endlessly.
 */
enum class NextBatteryStep {
    OPEN_MIUI_AUTOSTART,
    OPEN_BATTERY_SAVER,
    COMPLETE,
}

/**
 * Provenance of a satisfied `Grant.BATTERY` step so setup records distinguish OS-observed grants
 * from parent-attested MIUI workarounds (Codex review, osra-security#97#7244145474).
 */
enum class BatteryGrantSource {
    OS_OBSERVED,
    PARENT_ATTESTED_MIUI_AUTOSTART,
    PARENT_ATTESTED_MIUI_POWERKEEPER,
    PARENT_ATTESTED_MIUI_BOTH,
    UNGRANTED,
}

/** Unified OEM-aware evaluation driving completion, step routing, confirmation UI, and grant provenance together. */
data class BatteryStepEvaluation(
    val isGranted: Boolean,
    val nextStep: NextBatteryStep,
    val shouldOfferConfirmation: Boolean,
    val grantSource: BatteryGrantSource,
)

/**
 * #1541: Distinct presentation stages for `Grant.BATTERY` on Xiaomi/MIUI so the screen progresses
 * from Autostart -> Battery saver ("No restrictions") -> one-tap "Done, both are on" instead of
 * reading like a repeat ask.
 */
enum class BatteryStepUiPhase {
    /** Standard Android or MIUI stage 1 (Autostart not yet granted). */
    PRIMARY,
    /** MIUI stage 2: Autostart is on; next tap opens MIUI Battery saver ("No restrictions"). */
    MIUI_BATTERY_SAVER_NEXT,
    /** MIUI stage 3: Autostart is on and Battery saver was opened; one-tap confirm finishes the step. */
    MIUI_CONFIRM_DONE,
}

/**
 * Single-read launch plan for `Grant.BATTERY` tying the launched route to one evaluation of OS state.
 * [miuiOemBatteryComponent] is non-null only when an explicit MIUI OEM battery-saver activity resolved
 * as [primaryIntent] (never when only the generic Android `ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS`
 * fallback is available).
 */
data class BatteryLaunchPlan(
    val evaluation: BatteryStepEvaluation,
    val primaryIntent: Intent,
    val fallbackIntent: Intent?,
    val miuiOemBatteryComponent: String?,
) {
    val isMiuiOemBatteryScreen: Boolean
        get() = miuiOemBatteryComponent != null
}

object MiuiAutostartPolicy {

    /** MIUI AppOp for Autostart (`OP_AUTO_START`). */
    const val OP_AUTO_START: Int = 10008

    const val MODE_ALLOWED: Int = AppOpsManager.MODE_ALLOWED

    private const val TAG = "MiuiAutostartPolicy"
    private const val PREFS = "osra_miui_autostart_confirm_v1"
    @Volatile
    private var lastLoggedEvaluation: String? = null
    private const val KEY_PARENT_CONFIRMED = "parent_confirmed"
    private const val KEY_AUTOSTART_ATTESTED_AT_MS = "autostart_attested_at_ms"
    private const val KEY_AUTOSTART_OPENED = "autostart_opened"
    private const val KEY_BATTERY_SAVER_OPENED = "battery_saver_opened"
    private const val KEY_BATTERY_SAVER_OPENED_COMPONENT = "battery_saver_opened_component"
    private const val KEY_BATTERY_SAVER_CONFIRMED = "battery_saver_confirmed"
    private const val KEY_BATTERY_SAVER_ATTESTED_AT_MS = "battery_saver_attested_at_ms"
    private const val KEY_AUTOSTART_CONFIRMED_FOR = "autostart_confirmed_for"
    private const val KEY_BATTERY_SAVER_CONFIRMED_FOR = "battery_saver_confirmed_for"
    private const val KEY_ASK_BATTERY_SAVER_AGAIN = "ask_battery_saver_again"
    private const val BEFORE_PAIRING = "before_pairing"

    fun isXiaomiFamily(manufacturer: String?): Boolean =
        MiuiBackgroundPopupPolicy.isXiaomiFamily(manufacturer)

    /** Pure classifier (JVM-tested): readable denial always takes precedence over unreadable. */
    fun classifyState(manufacturer: String?, op10008Mode: Int?): MiuiAutostartState {
        if (!isXiaomiFamily(manufacturer)) return MiuiAutostartState.ALLOWED
        if (op10008Mode == null) return MiuiAutostartState.UNREADABLE
        return if (op10008Mode == MODE_ALLOWED) MiuiAutostartState.ALLOWED else MiuiAutostartState.DENIED
    }

    /**
     * Pure decision for the Autostart half (JVM-tested):
     * - [MiuiAutostartState.ALLOWED] -> `true`.
     * - [MiuiAutostartState.DENIED] -> always `false` (parent confirmation cannot override a readable denial).
     * - [MiuiAutostartState.UNREADABLE] -> `parentConfirmed` (`false` by default).
     */
    fun isAutostartAllowed(
        manufacturer: String?,
        op10008Mode: Int?,
        parentConfirmed: Boolean = false,
    ): Boolean = when (classifyState(manufacturer, op10008Mode)) {
        MiuiAutostartState.ALLOWED -> true
        MiuiAutostartState.DENIED -> false
        MiuiAutostartState.UNREADABLE -> parentConfirmed
    }

    /**
     * Single source of truth for `Grant.BATTERY` completion, next Settings screen, confirmation UI,
     * and grant provenance:
     * - Non-Xiaomi: `ignoringBatteryOptimizations` alone (`OPEN_BATTERY_SAVER` -> `COMPLETE`, never offers confirmation).
     * - Xiaomi/Redmi/POCO:
     *   1. Resolves Autostart (`OP_AUTO_START` = `10008`) **first** (`OPEN_MIUI_AUTOSTART`); readable `DENIED`
     *      is never overridable by confirmation.
     *   2. Once Autostart is satisfied and an explicit MIUI OEM battery-saver screen was opened, only the parent's
     *      confirmation completes the step (`batterySaverOpened && batterySaverConfirmed`). #1636: Android's list is
     *      no sign of the choice there, because PowerKeeper adds and removes OSRA by itself.
     *   3. Before that screen was opened, AOSP `ignoringBatteryOptimizations` completes the step as it always did,
     *      unless the parent has to be asked again for this child ([askBatterySaverAgain], see [takeOverForPairing]).
     */
    fun evaluateBatteryStep(
        manufacturer: String?,
        ignoringBatteryOptimizations: Boolean,
        op10008Mode: Int?,
        autostartConfirmed: Boolean = false,
        batterySaverOpened: Boolean = false,
        batterySaverConfirmed: Boolean = false,
        askBatterySaverAgain: Boolean = false,
    ): BatteryStepEvaluation {
        if (!isXiaomiFamily(manufacturer)) {
            return BatteryStepEvaluation(
                isGranted = ignoringBatteryOptimizations,
                nextStep = if (ignoringBatteryOptimizations) NextBatteryStep.COMPLETE else NextBatteryStep.OPEN_BATTERY_SAVER,
                shouldOfferConfirmation = false,
                grantSource = if (ignoringBatteryOptimizations) BatteryGrantSource.OS_OBSERVED else BatteryGrantSource.UNGRANTED,
            )
        }
        val autostartState = classifyState(manufacturer, op10008Mode)
        val autostartOk = when (autostartState) {
            MiuiAutostartState.ALLOWED -> true
            MiuiAutostartState.DENIED -> false
            MiuiAutostartState.UNREADABLE -> autostartConfirmed
        }
        if (!autostartOk) {
            return BatteryStepEvaluation(
                isGranted = false,
                nextStep = NextBatteryStep.OPEN_MIUI_AUTOSTART,
                shouldOfferConfirmation = autostartState == MiuiAutostartState.UNREADABLE && !autostartConfirmed,
                grantSource = BatteryGrantSource.UNGRANTED,
            )
        }
        val batteryByPowerKeeperAttestation = !ignoringBatteryOptimizations && batterySaverOpened && batterySaverConfirmed
        val batteryOk = when {
            batterySaverOpened -> batterySaverConfirmed
            askBatterySaverAgain -> false
            else -> ignoringBatteryOptimizations
        }
        val source = when {
            !batteryOk -> BatteryGrantSource.UNGRANTED
            autostartState == MiuiAutostartState.UNREADABLE && batteryByPowerKeeperAttestation ->
                BatteryGrantSource.PARENT_ATTESTED_MIUI_BOTH
            autostartState == MiuiAutostartState.UNREADABLE ->
                BatteryGrantSource.PARENT_ATTESTED_MIUI_AUTOSTART
            batteryByPowerKeeperAttestation ->
                BatteryGrantSource.PARENT_ATTESTED_MIUI_POWERKEEPER
            else -> BatteryGrantSource.OS_OBSERVED
        }
        return BatteryStepEvaluation(
            isGranted = batteryOk,
            nextStep = if (batteryOk) NextBatteryStep.COMPLETE else NextBatteryStep.OPEN_BATTERY_SAVER,
            shouldOfferConfirmation = !batteryOk && batterySaverOpened && !batterySaverConfirmed,
            grantSource = source,
        )
    }

    /**
     * Pure gate deciding whether a Settings launch may mark MIUI PowerKeeper as opened (JVM-tested).
     * True **only** on Xiaomi when the step was [NextBatteryStep.OPEN_BATTERY_SAVER] and an explicit
     * MIUI OEM battery-saver screen actually resolved and launched — never for generic Android
     * `ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS` fallback, unresolved OEM settings, or launch failures.
     */
    fun shouldRecordBatterySaverOpened(
        manufacturer: String?,
        step: NextBatteryStep,
        launchedMiuiOemScreen: Boolean,
        launchSucceeded: Boolean,
    ): Boolean = isXiaomiFamily(manufacturer) &&
        step == NextBatteryStep.OPEN_BATTERY_SAVER &&
        launchedMiuiOemScreen &&
        launchSucceeded

    fun isBatteryStepGranted(
        manufacturer: String?,
        ignoringBatteryOptimizations: Boolean,
        op10008Mode: Int?,
        autostartConfirmed: Boolean = false,
        batterySaverOpened: Boolean = false,
        batterySaverConfirmed: Boolean = false,
    ): Boolean = evaluateBatteryStep(
        manufacturer = manufacturer,
        ignoringBatteryOptimizations = ignoringBatteryOptimizations,
        op10008Mode = op10008Mode,
        autostartConfirmed = autostartConfirmed,
        batterySaverOpened = batterySaverOpened,
        batterySaverConfirmed = batterySaverConfirmed,
    ).isGranted

    fun nextStep(
        manufacturer: String?,
        ignoringBatteryOptimizations: Boolean,
        op10008Mode: Int?,
        autostartConfirmed: Boolean = false,
        batterySaverOpened: Boolean = false,
        batterySaverConfirmed: Boolean = false,
    ): NextBatteryStep = evaluateBatteryStep(
        manufacturer = manufacturer,
        ignoringBatteryOptimizations = ignoringBatteryOptimizations,
        op10008Mode = op10008Mode,
        autostartConfirmed = autostartConfirmed,
        batterySaverOpened = batterySaverOpened,
        batterySaverConfirmed = batterySaverConfirmed,
    ).nextStep

    fun shouldOfferConfirmation(
        manufacturer: String?,
        ignoringBatteryOptimizations: Boolean,
        op10008Mode: Int?,
        autostartConfirmed: Boolean,
        batterySaverOpened: Boolean,
        batterySaverConfirmed: Boolean,
    ): Boolean = evaluateBatteryStep(
        manufacturer = manufacturer,
        ignoringBatteryOptimizations = ignoringBatteryOptimizations,
        op10008Mode = op10008Mode,
        autostartConfirmed = autostartConfirmed,
        batterySaverOpened = batterySaverOpened,
        batterySaverConfirmed = batterySaverConfirmed,
    ).shouldOfferConfirmation

    /**
     * #1423 (Ahmed suggestion 2): once the parent has already opened and returned from the MIUI
     * battery-saver screen (`OPEN_BATTERY_SAVER`) and `shouldOfferConfirmation` is true, promote
     * the confirm button to the primary action and demote reopening Settings to the secondary one
     * so the battery step never looks like an endless loop.
     */
    fun shouldPromoteConfirmButton(evaluation: BatteryStepEvaluation): Boolean =
        evaluation.shouldOfferConfirmation && evaluation.nextStep == NextBatteryStep.OPEN_BATTERY_SAVER

    /**
     * #1636: does a row of the setup list open its step instead of the phone's own page? Only where the step has the
     * button that is left: "Keep approximate location" ([asksForPreciseLocation]), or the parent's confirmation once
     * Xiaomi's page for it was opened. That page is the battery page, or Autostart where the phone doesn't tell its
     * state ([autostartOpened]). [battery] is read for an unfinished battery row only.
     */
    internal fun listRowOpensStep(
        row: OnboardingPolicy.Row,
        asksForPreciseLocation: Boolean,
        autostartOpened: () -> Boolean,
        battery: () -> BatteryStepEvaluation,
    ): Boolean {
        if (asksForPreciseLocation) return true
        if (row.grant != OnboardingPolicy.Grant.BATTERY || row.granted) return false
        val evaluation = battery()
        return shouldPromoteConfirmButton(evaluation) ||
            (evaluation.shouldOfferConfirmation && evaluation.nextStep == NextBatteryStep.OPEN_MIUI_AUTOSTART && autostartOpened())
    }

    /**
     * #1541: Maps an evaluation to its MIUI UI stage while keeping the #1423 Autostart-first order
     * intact (`OPEN_MIUI_AUTOSTART` -> `OPEN_BATTERY_SAVER` -> promoted one-tap confirm).
     */
    fun uiPhase(manufacturer: String?, evaluation: BatteryStepEvaluation): BatteryStepUiPhase = when {
        !isXiaomiFamily(manufacturer) -> BatteryStepUiPhase.PRIMARY
        shouldPromoteConfirmButton(evaluation) -> BatteryStepUiPhase.MIUI_CONFIRM_DONE
        !evaluation.isGranted && evaluation.nextStep == NextBatteryStep.OPEN_BATTERY_SAVER ->
            BatteryStepUiPhase.MIUI_BATTERY_SAVER_NEXT
        else -> BatteryStepUiPhase.PRIMARY
    }

    /**
     * #1423 (Ahmed suggestion 3): one concise diagnostic line per evaluation state naming every
     * unsatisfied condition so a phone log shows immediately why `Grant.BATTERY` stayed open.
     */
    fun formatEvaluationLog(
        manufacturer: String?,
        ignoringBatteryOptimizations: Boolean,
        op10008Mode: Int?,
        autostartConfirmed: Boolean,
        batterySaverOpened: Boolean,
        batterySaverConfirmed: Boolean,
        evaluation: BatteryStepEvaluation,
        askBatterySaverAgain: Boolean = false,
    ): String {
        val autostartState = classifyState(manufacturer, op10008Mode)
        val missing = buildList {
            if (isXiaomiFamily(manufacturer)) {
                when (autostartState) {
                    MiuiAutostartState.DENIED -> add("autostart_denied")
                    MiuiAutostartState.UNREADABLE -> if (!autostartConfirmed) add("autostart_unconfirmed")
                    MiuiAutostartState.ALLOWED -> Unit
                }
                if (!ignoringBatteryOptimizations) add("ignoring_battery_false")
                val listCounts = ignoringBatteryOptimizations && !askBatterySaverAgain
                if (!batterySaverOpened && !listCounts) add("miui_battery_saver_not_opened")
                if (!batterySaverConfirmed && (batterySaverOpened || !listCounts)) {
                    add("miui_battery_saver_unconfirmed")
                }
            } else if (!ignoringBatteryOptimizations) {
                add("ignoring_battery_false")
            }
        }
        return "battery_step granted=${evaluation.isGranted} next=${evaluation.nextStep} " +
            "autostart=$autostartState ignoringBattery=$ignoringBatteryOptimizations " +
            "autostartConfirmed=$autostartConfirmed saverOpened=$batterySaverOpened " +
            "saverConfirmed=$batterySaverConfirmed askAgain=$askBatterySaverAgain offerConfirm=${evaluation.shouldOfferConfirmation} " +
            "promoteConfirm=${shouldPromoteConfirmButton(evaluation)} source=${evaluation.grantSource} " +
            "missing=${if (missing.isEmpty()) "none" else missing.joinToString(",")}"
    }

    private fun logEvaluationIfChanged(line: String) {
        if (lastLoggedEvaluation == line) return
        lastLoggedEvaluation = line
        runCatching { Log.i(TAG, line) }
    }

    /** Allow-list of explicit MIUI OEM battery-saver activities that qualify as launch provenance. */
    val ALLOWED_MIUI_OEM_BATTERY_COMPONENTS: Set<String> = setOf(
        "com.miui.powerkeeper/com.miui.powerkeeper.ui.HiddenAppsConfigActivity",
        "com.miui.securitycenter/com.miui.powercenter.legacypowerrank.PowerDetailActivity",
    )

    /** Pure provenance validator (Codex osra-security#97): rejects bare legacy Booleans without an allowed OEM component. */
    fun isValidatedBatterySaverLaunch(openedFlag: Boolean, oemComponent: String?): Boolean =
        openedFlag && oemComponent != null && oemComponent in ALLOWED_MIUI_OEM_BATTERY_COMPONENTS

    /** Pure provenance validator: rejects bare legacy Autostart Booleans without an attestation timestamp. */
    fun isValidatedAutostartConfirmation(confirmedFlag: Boolean, attestedAtMs: Long): Boolean =
        confirmedFlag && attestedAtMs > 0L

    /** Pure provenance validator: PowerKeeper confirmation requires both a positive timestamp and validated OEM launch provenance. */
    fun isValidatedBatterySaverConfirmation(
        confirmedFlag: Boolean,
        attestedAtMs: Long,
        openedFlag: Boolean,
        oemComponent: String?,
    ): Boolean = confirmedFlag && attestedAtMs > 0L && isValidatedBatterySaverLaunch(openedFlag, oemComponent)

    fun isParentConfirmed(context: Context): Boolean {
        val p = prefs(context)
        return isValidatedAutostartConfirmation(
            confirmedFlag = p.getBoolean(KEY_PARENT_CONFIRMED, false),
            attestedAtMs = p.getLong(KEY_AUTOSTART_ATTESTED_AT_MS, 0L),
        )
    }

    fun hasBatterySaverBeenOpened(context: Context): Boolean {
        val p = prefs(context)
        return isValidatedBatterySaverLaunch(
            openedFlag = p.getBoolean(KEY_BATTERY_SAVER_OPENED, false),
            oemComponent = p.getString(KEY_BATTERY_SAVER_OPENED_COMPONENT, null),
        )
    }

    fun batterySaverOpenedComponent(context: Context): String? =
        prefs(context).getString(KEY_BATTERY_SAVER_OPENED_COMPONENT, null)

    fun isBatterySaverConfirmed(context: Context): Boolean {
        val p = prefs(context)
        return isValidatedBatterySaverConfirmation(
            confirmedFlag = p.getBoolean(KEY_BATTERY_SAVER_CONFIRMED, false),
            attestedAtMs = p.getLong(KEY_BATTERY_SAVER_ATTESTED_AT_MS, 0L),
            openedFlag = p.getBoolean(KEY_BATTERY_SAVER_OPENED, false),
            oemComponent = p.getString(KEY_BATTERY_SAVER_OPENED_COMPONENT, null),
        )
    }

    fun autostartAttestedAtMs(context: Context): Long =
        prefs(context).getLong(KEY_AUTOSTART_ATTESTED_AT_MS, 0L)

    fun batterySaverAttestedAtMs(context: Context): Long =
        prefs(context).getLong(KEY_BATTERY_SAVER_ATTESTED_AT_MS, 0L)

    /** #1636: the parent has seen the Autostart page. It says nothing about the setting, only where the list leads next. */
    fun recordAutostartOpened(context: Context) {
        prefs(context).edit().putBoolean(KEY_AUTOSTART_OPENED, true).apply()
    }

    fun hasAutostartBeenOpened(context: Context): Boolean = prefs(context).getBoolean(KEY_AUTOSTART_OPENED, false)

    fun recordBatterySaverOpened(context: Context, oemComponent: String? = null) {
        if (oemComponent == null || oemComponent !in ALLOWED_MIUI_OEM_BATTERY_COMPONENTS) return
        prefs(context).edit()
            .putBoolean(KEY_BATTERY_SAVER_OPENED, true)
            .putString(KEY_BATTERY_SAVER_OPENED_COMPONENT, oemComponent)
            .apply()
        runCatching { Log.i(TAG, "battery_step miui_battery_saver_opened component=$oemComponent") }
    }

    /**
     * Records parent attestation (with timestamp, separate from OS-observed grants) for whichever
     * unreadable Xiaomi sub-step is currently pending:
     * - If `OP_AUTO_START` is `UNREADABLE` and unconfirmed, attests Autostart first.
     * - Otherwise (Autostart already granted and an explicit MIUI OEM battery screen was opened),
     *   attests MIUI PowerKeeper "Battery saver -> No restrictions".
     *
     * @param confirmedFor from the function of that name. `null` = not known for whom: it counts now and is asked again
     * at the next pairing.
     */
    fun confirmByParent(context: Context, confirmedFor: String?, nowMs: Long = System.currentTimeMillis()) {
        val op10008 = MiuiBackgroundPopupPolicy.checkOpMode(context, OP_AUTO_START)
        val state = classifyState(Build.MANUFACTURER, op10008)
        val editor = prefs(context).edit()
        var recorded: String = "none"
        if (state == MiuiAutostartState.UNREADABLE && !isParentConfirmed(context)) {
            editor.putBoolean(KEY_PARENT_CONFIRMED, true)
            editor.putLong(KEY_AUTOSTART_ATTESTED_AT_MS, nowMs)
            editor.putString(KEY_AUTOSTART_CONFIRMED_FOR, confirmedFor)
            recorded = "autostart"
        } else if (isGranted(context) && hasBatterySaverBeenOpened(context)) {
            editor.putBoolean(KEY_BATTERY_SAVER_CONFIRMED, true)
            editor.putLong(KEY_BATTERY_SAVER_ATTESTED_AT_MS, nowMs)
            editor.putString(KEY_BATTERY_SAVER_CONFIRMED_FOR, confirmedFor)
            editor.remove(KEY_ASK_BATTERY_SAVER_AGAIN)
            recorded = "battery_saver"
        }
        editor.apply()
        runCatching { Log.i(TAG, "battery_step parent_confirmed kind=$recorded") }
    }

    /**
     * #1636: for whom a parent confirms now. The battery step comes before pairing, so without a pairing the answer
     * waits for the child of this setup. The child's id is kept as a hash only, because it stays after a removal.
     */
    fun confirmedFor(noPairing: Boolean, childId: String?): String? =
        if (noPairing) BEFORE_PAIRING else childId?.takeIf { it.isNotBlank() }?.let(::childTag)

    /**
     * #1636: called before a new pairing is stored. A confirmation belongs to one child: it stays for the same child
     * and when it was given in this setup before pairing. One for another child, also a sibling, or from an older build
     * that didn't note the child is dropped, and the setup asks again. False when that could not be written: then the
     * phone must not pair.
     */
    fun takeOverForPairing(context: Context, childId: String): Boolean {
        if (!isXiaomiFamily(Build.MANUFACTURER)) return true
        val p = prefs(context)
        val tag = childTag(childId)
        val edit = p.edit()
        fun keep(key: String): Boolean = p.getString(key, null).let { it == tag || it == BEFORE_PAIRING }
        if (p.getBoolean(KEY_PARENT_CONFIRMED, false)) {
            if (keep(KEY_AUTOSTART_CONFIRMED_FOR)) {
                edit.putString(KEY_AUTOSTART_CONFIRMED_FOR, tag)
            } else {
                edit.remove(KEY_PARENT_CONFIRMED).remove(KEY_AUTOSTART_ATTESTED_AT_MS).remove(KEY_AUTOSTART_CONFIRMED_FOR)
                    .remove(KEY_AUTOSTART_OPENED)
            }
        }
        if (p.getBoolean(KEY_BATTERY_SAVER_CONFIRMED, false)) {
            if (keep(KEY_BATTERY_SAVER_CONFIRMED_FOR)) {
                edit.putString(KEY_BATTERY_SAVER_CONFIRMED_FOR, tag)
            } else {
                // Android's list may say "exempt" by itself here, and the parent would never be asked.
                edit.putBoolean(KEY_ASK_BATTERY_SAVER_AGAIN, true)
                    .remove(KEY_BATTERY_SAVER_CONFIRMED)
                    .remove(KEY_BATTERY_SAVER_ATTESTED_AT_MS)
                    .remove(KEY_BATTERY_SAVER_CONFIRMED_FOR)
                    .remove(KEY_BATTERY_SAVER_OPENED)
                    .remove(KEY_BATTERY_SAVER_OPENED_COMPONENT)
            }
        }
        return edit.commit()
    }

    private fun childTag(childId: String): String =
        MessageDigest.getInstance("SHA-256").digest(childId.trim().toByteArray(Charsets.UTF_8))
            .joinToString("") { "%02x".format(it) }

    /** Only where Xiaomi's own page can still be opened; without it Android's list decides, as on other phones. */
    private fun askBatterySaverAgain(context: Context): Boolean =
        prefs(context).getBoolean(KEY_ASK_BATTERY_SAVER_AGAIN, false) && hasBatterySaverScreen(context)

    /** Xiaomi's page is there but did not start, so Android's list opened instead and has to be enough. */
    fun batterySaverScreenDidNotOpen(context: Context) {
        prefs(context).edit().remove(KEY_ASK_BATTERY_SAVER_AGAIN).apply()
    }

    /** #1636: Xiaomi's own Autostart answer is readable and says allowed; the parent's word is not asked. */
    fun isAutostartReadAsAllowed(manufacturer: String?, op10008Mode: Int?): Boolean =
        isXiaomiFamily(manufacturer) && classifyState(manufacturer, op10008Mode) == MiuiAutostartState.ALLOWED

    fun isAutostartReadAsAllowed(context: Context): Boolean =
        isAutostartReadAsAllowed(Build.MANUFACTURER, MiuiBackgroundPopupPolicy.checkOpMode(context, OP_AUTO_START))

    fun isGranted(context: Context): Boolean {
        if (!isXiaomiFamily(Build.MANUFACTURER)) return true
        val op10008 = MiuiBackgroundPopupPolicy.checkOpMode(context, OP_AUTO_START)
        return isAutostartAllowed(
            manufacturer = Build.MANUFACTURER,
            op10008Mode = op10008,
            parentConfirmed = isParentConfirmed(context),
        )
    }

    fun evaluateForDevice(context: Context): BatteryStepEvaluation {
        val ignoringBattery = context.getSystemService(PowerManager::class.java)
            ?.isIgnoringBatteryOptimizations(context.packageName) ?: true
        return evaluateForDevice(context, ignoringBattery)
    }

    fun evaluateForDevice(context: Context, ignoringBatteryOptimizations: Boolean): BatteryStepEvaluation {
        val op10008 = if (isXiaomiFamily(Build.MANUFACTURER)) {
            MiuiBackgroundPopupPolicy.checkOpMode(context, OP_AUTO_START)
        } else {
            null
        }
        val autostartConfirmed = isParentConfirmed(context)
        val batterySaverOpened = hasBatterySaverBeenOpened(context)
        val batterySaverConfirmed = isBatterySaverConfirmed(context)
        val askAgain = askBatterySaverAgain(context)
        val evaluation = evaluateBatteryStep(
            manufacturer = Build.MANUFACTURER,
            ignoringBatteryOptimizations = ignoringBatteryOptimizations,
            op10008Mode = op10008,
            autostartConfirmed = autostartConfirmed,
            batterySaverOpened = batterySaverOpened,
            batterySaverConfirmed = batterySaverConfirmed,
            askBatterySaverAgain = askAgain,
        )
        logEvaluationIfChanged(
            formatEvaluationLog(
                manufacturer = Build.MANUFACTURER,
                ignoringBatteryOptimizations = ignoringBatteryOptimizations,
                op10008Mode = op10008,
                autostartConfirmed = autostartConfirmed,
                batterySaverOpened = batterySaverOpened,
                batterySaverConfirmed = batterySaverConfirmed,
                evaluation = evaluation,
                askBatterySaverAgain = askAgain,
            ),
        )
        return evaluation
    }

    fun isFullBatteryStepGranted(context: Context, ignoringBatteryOptimizations: Boolean): Boolean =
        evaluateForDevice(context, ignoringBatteryOptimizations).isGranted

    fun batteryGrantSource(context: Context, ignoringBatteryOptimizations: Boolean): BatteryGrantSource =
        evaluateForDevice(context, ignoringBatteryOptimizations).grantSource

    fun nextStepForDevice(context: Context, ignoringBatteryOptimizations: Boolean): NextBatteryStep =
        evaluateForDevice(context, ignoringBatteryOptimizations).nextStep

    fun needsParentConfirmation(context: Context): Boolean {
        if (!isXiaomiFamily(Build.MANUFACTURER)) return false
        val ignoringBattery = context.getSystemService(PowerManager::class.java)
            ?.isIgnoringBatteryOptimizations(context.packageName) ?: true
        return evaluateForDevice(context, ignoringBattery).shouldOfferConfirmation
    }

    /**
     * Evaluates device state **once** and builds the launch plan for `Grant.BATTERY`.
     * Only sets [BatteryLaunchPlan.miuiOemBatteryComponent] when an explicit MIUI OEM battery-saver
     * screen resolves; generic Android fallback never marks MIUI PowerKeeper as opened.
     */
    fun planBatteryLaunch(context: Context, ignoringBatteryOptimizations: Boolean): BatteryLaunchPlan {
        val evaluation = evaluateForDevice(context, ignoringBatteryOptimizations)
        if (evaluation.nextStep == NextBatteryStep.OPEN_MIUI_AUTOSTART) {
            return BatteryLaunchPlan(
                evaluation = evaluation,
                primaryIntent = autostartIntent(context),
                fallbackIntent = null,
                miuiOemBatteryComponent = null,
            )
        }
        // ADR-0098: without the permission Android closes the one-tap question at once, so that build opens the list.
        val oneTap = BatterySwitchPolicy.mayAskOneTap(context)
        val generic = if (oneTap) BatterySwitchPolicy.oneTapIntent(context) else BatterySwitchPolicy.listIntent()
        if (isXiaomiFamily(Build.MANUFACTURER)) {
            val oem = resolveMiuiOemBatteryIntent(context)
            if (oem != null) {
                return BatteryLaunchPlan(
                    evaluation = evaluation,
                    primaryIntent = oem.first,
                    fallbackIntent = generic,
                    miuiOemBatteryComponent = oem.second,
                )
            }
        }
        return BatteryLaunchPlan(
            evaluation = evaluation,
            primaryIntent = generic,
            fallbackIntent = if (oneTap) {
                BatterySwitchPolicy.listIntent()
            } else {
                RestrictedSettingsPolicy.appInfoIntent(context.packageName)
            },
            miuiOemBatteryComponent = null,
        )
    }

    /** Deep-link to MIUI's Autostart management screen, falling back to Security Center or App info. */
    fun autostartIntent(context: Context): Intent {
        val explicit = Intent().apply {
            setClassName(
                "com.miui.securitycenter",
                "com.miui.permcenter.autostart.AutoStartManagementActivity",
            )
            putExtra("extra_pkgname", context.packageName)
        }
        val canResolveExplicit = runCatching {
            context.packageManager.resolveActivity(explicit, 0) != null
        }.getOrDefault(false)
        if (canResolveExplicit) return explicit

        val actionIntent = Intent("miui.intent.action.OP_AUTO_START").apply {
            addCategory(Intent.CATEGORY_DEFAULT)
            putExtra("extra_pkgname", context.packageName)
        }
        val canResolveAction = runCatching {
            context.packageManager.resolveActivity(actionIntent, 0) != null
        }.getOrDefault(false)
        if (canResolveAction) return actionIntent

        val securityCenterLaunch = runCatching {
            context.packageManager.getLaunchIntentForPackage("com.miui.securitycenter")
        }.getOrNull()
        return securityCenterLaunch ?: RestrictedSettingsPolicy.appInfoIntent(context.packageName)
    }

    /** True on a Xiaomi-family phone that has the maker's own battery-saver screen. */
    fun hasBatterySaverScreen(context: Context): Boolean =
        isXiaomiFamily(Build.MANUFACTURER) && resolveMiuiOemBatteryIntent(context) != null

    private fun resolveMiuiOemBatteryIntent(context: Context): Pair<Intent, String>? {
        val pkgUri = Uri.parse("package:" + context.packageName)
        val appLabel = runCatching {
            context.applicationInfo.loadLabel(context.packageManager).toString()
        }.getOrDefault(context.packageName)
        val candidates = listOf(
            "com.miui.powerkeeper" to "com.miui.powerkeeper.ui.HiddenAppsConfigActivity",
            "com.miui.securitycenter" to "com.miui.powercenter.legacypowerrank.PowerDetailActivity",
        )
        for ((pkg, cls) in candidates) {
            val intent = Intent(Settings.ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS, pkgUri).apply {
                setClassName(pkg, cls)
                putExtra("package_name", context.packageName)
                putExtra("package_label", appLabel)
            }
            val canResolve = runCatching {
                context.packageManager.resolveActivity(intent, 0) != null
            }.getOrDefault(false)
            if (canResolve) return intent to "$pkg/$cls"
        }
        return null
    }

    private fun prefs(context: Context) =
        context.applicationContext.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
}
