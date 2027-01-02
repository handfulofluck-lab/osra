package com.familyshield.agent.setup

import com.familyshield.agent.recovery.ServiceRecovery
import com.familyshield.agent.recovery.ServiceRecoveryPolicy
import com.familyshield.agent.security.TamperAlertWorker
import com.familyshield.agent.ui.pairing.PermissionStepActionPlacement
import com.familyshield.agent.ui.pairing.PermissionStepActionSlot
import com.familyshield.agent.ui.pairing.permissionStepActionPlacement
import java.io.File
import javax.xml.parsers.DocumentBuilderFactory
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import org.w3c.dom.Element

/**
 * #1423 (MIUI battery step confirm hint, primary-button promotion after first return, and
 * diagnostic logging) + #1359 (MIUI enabled-but-not-bound accessibility state routing recovery to
 * Autostart first, then Accessibility, with zero new copy).
 */
class MiuiBatteryAndAccessibility1423_1359Test {

    private val pkg = "com.osratech.child.full"
    private val serviceClass = "com.familyshield.agent.services.AccessibilityMonitorService"
    private val fullComponent = "$pkg/$serviceClass"
    private val shortComponent = "$pkg/.services.AccessibilityMonitorService"

    // --- #1423: MIUI battery step UX & diagnostic logging ---

    @Test
    fun `shouldPromoteConfirmButton activates only after returning from MIUI battery screen (#1423)`() {
        // Mutant: returning false always keeps "Allow background use" as the primary button after
        // the parent chose "No restrictions", recreating the 5-round loop Ahmed hit on Redmi.
        // Mutant: returning true before batterySaverOpened promotes Confirm before opening Settings.
        val beforeOpen = MiuiAutostartPolicy.evaluateBatteryStep(
            manufacturer = "Redmi",
            ignoringBatteryOptimizations = false,
            op10008Mode = MiuiAutostartPolicy.MODE_ALLOWED,
            batterySaverOpened = false,
            batterySaverConfirmed = false,
        )
        assertFalse(beforeOpen.shouldOfferConfirmation)
        assertFalse(MiuiAutostartPolicy.shouldPromoteConfirmButton(beforeOpen))

        val afterFirstReturn = MiuiAutostartPolicy.evaluateBatteryStep(
            manufacturer = "Redmi",
            ignoringBatteryOptimizations = false,
            op10008Mode = MiuiAutostartPolicy.MODE_ALLOWED,
            batterySaverOpened = true,
            batterySaverConfirmed = false,
        )
        assertTrue(afterFirstReturn.shouldOfferConfirmation)
        assertEquals(NextBatteryStep.OPEN_BATTERY_SAVER, afterFirstReturn.nextStep)
        assertTrue(MiuiAutostartPolicy.shouldPromoteConfirmButton(afterFirstReturn))

        // Unreadable Autostart still offers confirmation, but keeps Open Autostart as primary first.
        val unreadableAutostart = MiuiAutostartPolicy.evaluateBatteryStep(
            manufacturer = "Xiaomi",
            ignoringBatteryOptimizations = false,
            op10008Mode = null,
            autostartConfirmed = false,
        )
        assertTrue(unreadableAutostart.shouldOfferConfirmation)
        assertEquals(NextBatteryStep.OPEN_MIUI_AUTOSTART, unreadableAutostart.nextStep)
        assertFalse(MiuiAutostartPolicy.shouldPromoteConfirmButton(unreadableAutostart))

        // Once confirmed or on non-Xiaomi, never promotes.
        val confirmed = MiuiAutostartPolicy.evaluateBatteryStep(
            manufacturer = "Redmi",
            ignoringBatteryOptimizations = false,
            op10008Mode = MiuiAutostartPolicy.MODE_ALLOWED,
            batterySaverOpened = true,
            batterySaverConfirmed = true,
        )
        assertTrue(confirmed.isGranted)
        assertFalse(MiuiAutostartPolicy.shouldPromoteConfirmButton(confirmed))

        val samsung = MiuiAutostartPolicy.evaluateBatteryStep(
            manufacturer = "Samsung",
            ignoringBatteryOptimizations = false,
            op10008Mode = null,
        )
        assertFalse(MiuiAutostartPolicy.shouldPromoteConfirmButton(samsung))
    }

    @Test
    fun `permissionStepActionPlacement promotes Confirm and hint ahead of reopen button at normal and large text (#1423)`() {
        // Mutant: ignoring confirmAsPrimary keeps PRIMARY_GRANT pinned ahead of CONFIRM_BUTTON.
        val normal = permissionStepActionPlacement(
            fontScale = 1.0f,
            hasConfirmHint = true,
            hasConfirmButton = true,
            hasSkipButton = false,
            hasChecklistButton = true,
            confirmAsPrimary = true,
        )
        assertEquals(
            PermissionStepActionPlacement(
                // #1568: the promoted hint scrolls with the body; only the Confirm button is pinned.
                scrollable = listOf(PermissionStepActionSlot.CONFIRM_HINT),
                pinned = listOf(
                    PermissionStepActionSlot.CONFIRM_BUTTON,
                    PermissionStepActionSlot.PRIMARY_GRANT,
                    PermissionStepActionSlot.CHECKLIST_BUTTON,
                ),
            ),
            normal,
        )

        val large = permissionStepActionPlacement(
            fontScale = 2.0f,
            hasConfirmHint = true,
            hasConfirmButton = true,
            hasSkipButton = false,
            hasChecklistButton = true,
            confirmAsPrimary = true,
        )
        assertEquals(
            PermissionStepActionPlacement(
                scrollable = listOf(
                    PermissionStepActionSlot.CONFIRM_HINT,
                    PermissionStepActionSlot.PRIMARY_GRANT,
                    PermissionStepActionSlot.CHECKLIST_BUTTON,
                ),
                pinned = listOf(
                    PermissionStepActionSlot.CONFIRM_BUTTON,
                ),
            ),
            large,
        )
    }

    @Test
    fun `formatEvaluationLog names unsatisfied battery conditions cleanly and EN+AR confirm hint parity holds (#1423)`() {
        val afterReturn = MiuiAutostartPolicy.evaluateBatteryStep(
            manufacturer = "Redmi",
            ignoringBatteryOptimizations = false,
            op10008Mode = MiuiAutostartPolicy.MODE_ALLOWED,
            batterySaverOpened = true,
            batterySaverConfirmed = false,
        )
        val logLine = MiuiAutostartPolicy.formatEvaluationLog(
            manufacturer = "Redmi",
            ignoringBatteryOptimizations = false,
            op10008Mode = MiuiAutostartPolicy.MODE_ALLOWED,
            autostartConfirmed = false,
            batterySaverOpened = true,
            batterySaverConfirmed = false,
            evaluation = afterReturn,
        )
        assertTrue(logLine.contains("granted=false"))
        assertTrue(logLine.contains("next=OPEN_BATTERY_SAVER"))
        assertTrue(logLine.contains("promoteConfirm=true"))
        assertTrue(logLine.contains("ignoring_battery_false"))
        assertTrue(logLine.contains("miui_battery_saver_unconfirmed"))

        val en = loadStrings("app/src/main/res/values/strings.xml")
        val ar = loadStrings("app/src/main/res/values-ar/strings.xml")
        val enHint = en["miui_autostart_confirm_hint"].orEmpty()
        val arHint = ar["miui_autostart_confirm_hint"].orEmpty()
        assertTrue("EN miui_autostart_confirm_hint must mention No restrictions", enHint.contains("No restrictions"))
        assertTrue("AR miui_autostart_confirm_hint must use Bureau terms", arHint.contains("التشغيل التلقائي") && arHint.contains("بدون قيود"))
        assertFalse("AR miui_autostart_confirm_hint must not leak English", Regex("[A-Za-z]").containsMatchIn(arHint))

        val pairingSrc = sourceFile("app/src/main/java/com/familyshield/agent/setup/PairingActivity.kt")
        assertTrue(pairingSrc.contains("R.string.miui_autostart_confirm_hint"))
        assertTrue(pairingSrc.contains("MiuiAutostartPolicy.shouldPromoteConfirmButton("))
        assertTrue(pairingSrc.contains("confirmAsPrimary = promoteMiuiBatteryConfirm"))
    }

    // --- #1636: Android's battery list follows OSRA's web filter on Xiaomi, not the parent's choice ---

    @Test
    fun `once Xiaomi's page was opened only the parent's own confirmation completes the step (#1636)`() {
        fun step(exempt: Boolean, opened: Boolean, confirmed: Boolean, autostart: Int? = MiuiAutostartPolicy.MODE_ALLOWED) =
            MiuiAutostartPolicy.evaluateBatteryStep("Redmi", exempt, autostart, batterySaverOpened = opened, batterySaverConfirmed = confirmed)

        // The parent only looked at the page, and PowerKeeper put OSRA on Android's list by itself.
        val onlyLooked = step(exempt = true, opened = true, confirmed = false)
        assertFalse("Android's yes is no sign of the parent's choice", onlyLooked.isGranted)
        assertTrue("the parent is asked", onlyLooked.shouldOfferConfirmation)
        assertEquals(NextBatteryStep.OPEN_BATTERY_SAVER, onlyLooked.nextStep)
        assertEquals(BatteryStepUiPhase.MIUI_CONFIRM_DONE, MiuiAutostartPolicy.uiPhase("Redmi", onlyLooked))
        assertEquals(BatteryGrantSource.UNGRANTED, onlyLooked.grantSource)

        // Confirmed: finished, whatever the list says when the filter comes and goes.
        for (exempt in listOf(true, false)) {
            val done = step(exempt, opened = true, confirmed = true)
            assertTrue("list says $exempt", done.isGranted)
            assertFalse(done.shouldOfferConfirmation)
        }
        assertFalse("a refused Autostart stays first", step(true, opened = true, confirmed = true, autostart = 1).isGranted)

        // Never opened: as before.
        assertTrue(step(exempt = true, opened = false, confirmed = false).isGranted)
        assertFalse(step(exempt = false, opened = false, confirmed = false).isGranted)
        // Other makes never ask.
        val samsung = MiuiAutostartPolicy.evaluateBatteryStep("samsung", true, null, batterySaverOpened = true, batterySaverConfirmed = false)
        assertTrue(samsung.isGranted)

        val policy = sourceFile("app/src/main/java/com/familyshield/agent/setup/MiuiAutostartPolicy.kt")
        assertEquals("only confirmByParent stores it", 1, policy.split("putBoolean(KEY_BATTERY_SAVER_CONFIRMED, true)").size - 1)
        val log = MiuiAutostartPolicy.formatEvaluationLog("Redmi", true, MiuiAutostartPolicy.MODE_ALLOWED, false, true, false, onlyLooked)
        assertTrue(log, log.endsWith("missing=miui_battery_saver_unconfirmed"))
    }

    @Test
    fun `the PIN page confirms for the child it was opened for (#1636)`() {
        val confirm = sourceFile("app/src/main/java/com/familyshield/agent/setup/PairingActivity.kt")
            .substringAfter("showMiuiAutostartConfirm -> {").substringBefore("onPermissionOrActionReturned()")
        assertTrue(confirm.indexOf("val asked = xiaomiConfirmedFor()") in 0 until confirm.indexOf("requirePin("))
        assertTrue(confirm.contains("confirmedFor = asked.takeIf { it == xiaomiConfirmedFor() }"))
    }

    @Test
    fun `the battery watch reads Xiaomi's own Autostart answer, not the parent's word (#1636)`() {
        assertTrue("allowed", MiuiAutostartPolicy.isAutostartReadAsAllowed("Redmi", MiuiAutostartPolicy.MODE_ALLOWED))
        assertFalse("denied", MiuiAutostartPolicy.isAutostartReadAsAllowed("Redmi", android.app.AppOpsManager.MODE_IGNORED))
        assertFalse("unreadable", MiuiAutostartPolicy.isAutostartReadAsAllowed("Redmi", null))
        assertFalse("another make", MiuiAutostartPolicy.isAutostartReadAsAllowed("samsung", MiuiAutostartPolicy.MODE_ALLOWED))
        for (confirmed in listOf(true, false)) for (allowed in listOf(true, false)) {
            assertEquals(confirmed && allowed, BatteryExemptionWatch.listIsNoSignOfChoice(confirmed, allowed))
        }
        val watchdog = sourceFile("app/src/main/java/com/familyshield/agent/setup/BatteryExemptionWatchdog.kt")
        assertTrue(watchdog.contains("autostartAllowed(): Boolean = MiuiAutostartPolicy.isAutostartReadAsAllowed(context)"))
    }

    @Test
    fun `a warning still waiting to be sent is dropped once the battery page is confirmed (#1636)`() {
        val send = sourceFile("app/src/main/java/com/familyshield/agent/security/TamperAlertWorker.kt")
            .substringAfter("private suspend fun doWorkInternal(): Result")
            .substringBefore("private fun reenqueueWithSlowTlsBackoff")
        val check = send.indexOf("if (type == TYPE_BATTERY_EXEMPTION_LOST &&")
        val block = send.substring(check, send.indexOf("if (type == TYPE_ACCESSIBILITY_OFF)", check))
        // The same decision as the watch, so a refused Autostart is still told.
        assertTrue(block.contains("BatteryExemptionWatch.listIsNoSignOfChoice("))
        assertTrue(block.contains("MiuiAutostartPolicy.isBatterySaverConfirmed(applicationContext)"))
        assertTrue(block.contains("MiuiAutostartPolicy.isAutostartReadAsAllowed(applicationContext)"))
        assertTrue("unreadable means the warning goes out", block.contains(".getOrDefault(false)"))
        assertTrue(block.contains("return Result.success()"))
        assertTrue("before anything is sent", check in 0 until send.indexOf("dispatcher.dispatch(postKey)"))
    }

    // --- #1359: MIUI enabled-but-not-bound accessibility state & Autostart-first route ---

    @Test
    fun `classifyBindingState distinguishes ENABLED_BUT_NOT_BOUND when listed in Settings but absent from getEnabledAccessibilityServiceList (#1359)`() {
        // Mutant: reading only Settings.Secure returns ENABLED_AND_BOUND when MIUI rejected RestartService.
        assertEquals(
            AccessibilityBindingState.ENABLED_AND_BOUND,
            MiuiAccessibilityRecoveryPolicy.classifyBindingState(
                accessibilityEnabled = "1",
                enabledServicesSetting = fullComponent,
                boundServiceIds = listOf(fullComponent),
                packageName = pkg,
                serviceClassName = serviceClass,
                isServiceRunning = true,
            ),
        )
        // Short pkg/.Class form in boundServiceIds also matches when package matches class prefix.
        val basePkg = "com.familyshield.agent"
        val shortForm = "$basePkg/.services.AccessibilityMonitorService"
        assertEquals(
            AccessibilityBindingState.ENABLED_AND_BOUND,
            MiuiAccessibilityRecoveryPolicy.classifyBindingState(
                accessibilityEnabled = "1",
                enabledServicesSetting = shortForm,
                boundServiceIds = listOf(shortForm),
                packageName = basePkg,
                serviceClassName = serviceClass,
                isServiceRunning = true,
            ),
        )
        // Listed in Settings.Secure, missing from getEnabledAccessibilityServiceList() -> ENABLED_BUT_NOT_BOUND.
        assertEquals(
            AccessibilityBindingState.ENABLED_BUT_NOT_BOUND,
            MiuiAccessibilityRecoveryPolicy.classifyBindingState(
                accessibilityEnabled = "1",
                enabledServicesSetting = fullComponent,
                boundServiceIds = emptyList(),
                packageName = pkg,
                serviceClassName = serviceClass,
                isServiceRunning = false,
            ),
        )
        // Listed in Settings.Secure, missing from getEnabledAccessibilityServiceList() even if stale flag true -> ENABLED_BUT_NOT_BOUND.
        assertEquals(
            AccessibilityBindingState.ENABLED_BUT_NOT_BOUND,
            MiuiAccessibilityRecoveryPolicy.classifyBindingState(
                accessibilityEnabled = "1",
                enabledServicesSetting = fullComponent,
                boundServiceIds = emptyList(),
                packageName = pkg,
                serviceClassName = serviceClass,
                isServiceRunning = true,
            ),
        )
        // Still listed, main switch "0": the service is only starting again -> ENABLED_BUT_NOT_BOUND.
        assertEquals(
            AccessibilityBindingState.ENABLED_BUT_NOT_BOUND,
            MiuiAccessibilityRecoveryPolicy.classifyBindingState(
                accessibilityEnabled = "0",
                enabledServicesSetting = fullComponent,
                boundServiceIds = emptyList(),
                packageName = pkg,
                serviceClassName = serviceClass,
                isServiceRunning = false,
            ),
        )
        // Turned off: no longer in the list, whatever the main switch says -> DISABLED.
        assertEquals(
            AccessibilityBindingState.DISABLED,
            MiuiAccessibilityRecoveryPolicy.classifyBindingState(
                accessibilityEnabled = "1",
                enabledServicesSetting = "com.other/com.other.Svc",
                boundServiceIds = emptyList(),
                packageName = pkg,
                serviceClassName = serviceClass,
                isServiceRunning = false,
            ),
        )
    }

    @Test
    fun `nextRecoveryAction routes MIUI ENABLED_BUT_NOT_BOUND to Autostart first, then Accessibility once Autostart is allowed (#1359)`() {
        // Mutant: always returning OPEN_ACCESSIBILITY_SETTINGS traps the parent in the broken 6/9 MIUI loop.
        assertEquals(
            AccessibilityRecoveryAction.OPEN_MIUI_AUTOSTART,
            MiuiAccessibilityRecoveryPolicy.nextRecoveryAction(
                manufacturer = "Redmi",
                bindingState = AccessibilityBindingState.ENABLED_BUT_NOT_BOUND,
                autostartAllowed = false,
            ),
        )
        assertEquals(
            MiuiAccessibilityRecoveryPolicy.RECOVERY_ROUTE_AUTOSTART_THEN_ACCESSIBILITY,
            MiuiAccessibilityRecoveryPolicy.recoveryRouteForAlert(
                manufacturer = "Xiaomi",
                bindingState = AccessibilityBindingState.ENABLED_BUT_NOT_BOUND,
                autostartAllowed = false,
            ),
        )
        // Step 2: once Autostart is allowed, route opens Accessibility Settings to re-bind the service.
        assertEquals(
            AccessibilityRecoveryAction.OPEN_ACCESSIBILITY_SETTINGS,
            MiuiAccessibilityRecoveryPolicy.nextRecoveryAction(
                manufacturer = "Redmi",
                bindingState = AccessibilityBindingState.ENABLED_BUT_NOT_BOUND,
                autostartAllowed = true,
            ),
        )
        // Non-Xiaomi or plain DISABLED goes straight to Accessibility Settings.
        assertEquals(
            AccessibilityRecoveryAction.OPEN_ACCESSIBILITY_SETTINGS,
            MiuiAccessibilityRecoveryPolicy.nextRecoveryAction(
                manufacturer = "Samsung",
                bindingState = AccessibilityBindingState.ENABLED_BUT_NOT_BOUND,
                autostartAllowed = false,
            ),
        )
        assertEquals(
            AccessibilityRecoveryAction.OPEN_ACCESSIBILITY_SETTINGS,
            MiuiAccessibilityRecoveryPolicy.nextRecoveryAction(
                manufacturer = "Redmi",
                bindingState = AccessibilityBindingState.DISABLED,
                autostartAllowed = false,
            ),
        )
    }

    @Test
    fun `tamper alert metadata, ServiceRecovery unbound hook, and child routing are wired end-to-end (#1359)`() {
        assertTrue(
            MiuiAccessibilityRecoveryPolicy.shouldAlertOnBindingState(
                wasEffectivelyEnabled = true,
                bindingState = AccessibilityBindingState.ENABLED_BUT_NOT_BOUND,
            ),
        )
        assertFalse(
            MiuiAccessibilityRecoveryPolicy.shouldAlertOnBindingState(
                wasEffectivelyEnabled = null,
                bindingState = AccessibilityBindingState.ENABLED_BUT_NOT_BOUND,
            ),
        )

        val meta = TamperAlertWorker.metadataFor(
            type = TamperAlertWorker.TYPE_ACCESSIBILITY_OFF,
            app = "",
            layout = "",
            accessibilityState = MiuiAccessibilityRecoveryPolicy.ACCESSIBILITY_STATE_ENABLED_BUT_NOT_BOUND,
            recoveryRoute = MiuiAccessibilityRecoveryPolicy.RECOVERY_ROUTE_AUTOSTART_THEN_ACCESSIBILITY,
        )
        assertEquals(
            mapOf(
                "type" to TamperAlertWorker.TYPE_ACCESSIBILITY_OFF,
                "accessibilityState" to "enabled_but_not_bound",
                "recoveryRoute" to "autostart_then_accessibility",
            ),
            meta,
        )

        // ServiceRecovery.runWith invokes onAccessibilityUnbound ONLY when Gap.ACCESSIBILITY_UNBOUND is present.
        var unboundCalls = 0
        ServiceRecovery.runWith(
            readState = {
                ServiceRecoveryPolicy.State(
                    isPaired = true,
                    consentPaused = false,
                    filterWanted = false,
                    tunnelRunning = false,
                    locationMayStart = false,
                    locationRunning = false,
                    lockActive = false,
                    accessibilityEnabled = true,
                    accessibilityBound = false,
                )
            },
            restartFilter = {},
            restartLocation = {},
            showLock = {},
            onAccessibilityUnbound = { unboundCalls++ },
            logInfo = {},
        )
        assertEquals(1, unboundCalls)

        val grantChecks = sourceFile("app/src/main/java/com/familyshield/agent/setup/GrantChecks.kt")
        val pairing = sourceFile("app/src/main/java/com/familyshield/agent/setup/PairingActivity.kt")
        val receiver = sourceFile("app/src/main/java/com/familyshield/agent/receivers/AccessibilityOffReceiver.kt")
        val accSvc = sourceFile("app/src/main/java/com/familyshield/agent/services/AccessibilityMonitorService.kt")
        val pollWorker = sourceFile("app/src/main/java/com/familyshield/agent/commands/CommandPollWorker.kt")
        val telemetryWorker = sourceFile("app/src/main/java/com/familyshield/agent/telemetry/TelemetryWorker.kt")
        val appSrc = sourceFile("app/src/main/java/com/familyshield/agent/FamilyShieldApp.kt")

        assertTrue(grantChecks.contains("MiuiAccessibilityRecoveryPolicy.nextRecoveryActionForDevice(context)"))
        assertTrue(grantChecks.contains("MiuiAutostartPolicy.autostartIntent(context)"))
        assertTrue(grantChecks.contains("MiuiAccessibilityRecoveryPolicy.isListedInEnabledServiceList(context)"))
        assertTrue(pairing.contains("grants.fixIntent(OnboardingPolicy.Grant.ACCESSIBILITY)"))
        assertTrue(receiver.contains("MiuiAccessibilityRecoveryPolicy.readBindingState(context)"))
        assertTrue(accSvc.contains("MiuiAccessibilityRecoveryPolicy.readBindingState(this)"))
        assertTrue(pollWorker.contains("ServiceRecovery.run(applicationContext)"))
        assertTrue(telemetryWorker.contains("reportUnboundAccessibility = true"))
        assertTrue(appSrc.contains("reportUnboundAccessibility = false"))
    }

    private fun loadStrings(relative: String): Map<String, String> {
        val doc = DocumentBuilderFactory.newInstance().newDocumentBuilder().parse(locateFile(relative))
        val nodes = doc.getElementsByTagName("string")
        return (0 until nodes.length)
            .map { nodes.item(it) as Element }
            .associate { it.getAttribute("name") to it.textContent }
    }

    private fun sourceFile(relative: String): String = locateFile(relative).readText()

    private fun locateFile(relative: String): File {
        var dir: File? = File(System.getProperty("user.dir")).absoluteFile
        while (dir != null) {
            val candidate = File(dir, relative)
            if (candidate.isFile) return candidate
            dir = dir.parentFile
        }
        throw AssertionError("could not find $relative from ${System.getProperty("user.dir")}")
    }
}
