package com.familyshield.agent.escape

import android.app.Application
import android.content.Intent
import android.widget.Button
import android.widget.EditText
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import androidx.test.runner.lifecycle.ActivityLifecycleMonitorRegistry
import androidx.test.runner.lifecycle.Stage
import androidx.test.uiautomator.By
import androidx.test.uiautomator.UiDevice
import androidx.test.uiautomator.UiScrollable
import androidx.test.uiautomator.UiSelector
import androidx.test.uiautomator.Until
import com.familyshield.agent.R
import com.familyshield.agent.capabilities.DuplicateAgentDetector
import com.familyshield.agent.capabilities.DuplicateAgentPolicy
import com.familyshield.agent.capabilities.DuplicateAgentRemovalGrace
import com.familyshield.agent.commands.LockActivity
import com.familyshield.agent.enforcement.LockState
import com.familyshield.agent.di.WorkerEntryPoint
import com.familyshield.agent.security.DeviceAdminManager
import com.familyshield.agent.security.GuardianAdminReceiver
import com.familyshield.agent.security.TamperGuardActivity
import com.familyshield.agent.security.TamperState
import com.familyshield.agent.setup.PairingActivity
import com.familyshield.agent.setup.SetupCompletionStore
import dagger.hilt.android.EntryPointAccessors
import java.util.regex.Pattern
import kotlinx.coroutines.runBlocking
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith

/**
 * ADR-0039 D1 (Ahmed 8273310665): on-emulator end-to-end row with BOTH OSRA Kids editions
 * installed on one phone (`play` staying, `com.osratech.child.full` sibling removed):
 *
 * 1. Staying app is paired and an active Device Admin, and detects the sibling (`duplicateAgent = true`).
 * 2. Inside PIN-gated Parent settings, tapping "Open other app" brings the sibling app to the foreground.
 * 3. Uninstalling the sibling via Android's App Info screen (handling a second PIN prompt if raised)
 *    removes the sibling cleanly (`duplicateAgent = false`) while leaving the staying app paired and
 *    still an active Device Admin.
 *
 * Mutant that breaks this row: removing `getLaunchIntentForPackage(target)` in `PairingActivity`,
 * dropping `<package android:name="com.osratech.child.full" />` from `<queries>`, or targeting
 * `ownPackage` instead of `siblingPackage`.
 */
@RunWith(AndroidJUnit4::class)
class DuplicateAgentEscapeInstrumentedTest {

    private val instrumentation = InstrumentationRegistry.getInstrumentation()
    private val targetContext = instrumentation.targetContext
    private val app: Application
        get() = targetContext.applicationContext as Application

    private lateinit var device: UiDevice
    private lateinit var server: LocalRulesServer
    private lateinit var entry: WorkerEntryPoint
    private lateinit var deviceAdmin: DeviceAdminManager
    private var lastPairingActivity: PairingActivity? = null

    @Before
    fun setUp() {
        DuplicateAgentRemovalGrace.clear()
        device = EscapeTestSupport.configureUiDevice(instrumentation)
        EscapeTestSupport.ensureAccessibilityMonitorBound(instrumentation, targetContext)
        EscapeTestSupport.clearLockAndDismiss(targetContext)
        EscapeTestSupport.seedParentCode(targetContext)

        val stagedCheck = EscapeTestSupport.runShell(instrumentation, "ls $STAGED_FULL_APK").trim()
        assertTrue(
            "Sibling APK must be staged at $STAGED_FULL_APK by scripts/run-e06-2004-rows.py (got: $stagedCheck)",
            stagedCheck.contains(STAGED_FULL_APK),
        )
        val installOut = EscapeTestSupport.runShell(instrumentation, "pm install -r -t $STAGED_FULL_APK")
        val siblingPath = EscapeTestSupport.runShell(instrumentation, "pm path $SIBLING_PKG").trim()
        assertTrue(
            "Sibling APK $SIBLING_PKG must be installed before test (install='$installOut', path='$siblingPath')",
            siblingPath.contains("package:"),
        )

        deviceAdmin = DeviceAdminManager(targetContext)
        val adminComponent = "${targetContext.packageName}/${GuardianAdminReceiver::class.java.name}"
        val adminOut = EscapeTestSupport.runShell(instrumentation, "dpm set-active-admin $adminComponent")
        assertTrue(
            "Staying app must be an active Device Admin before test (dpm out='$adminOut')",
            deviceAdmin.isAdminActive(),
        )

        server = LocalRulesServer()
        entry = EntryPointAccessors.fromApplication(app, WorkerEntryPoint::class.java)
        runBlocking {
            val saved = entry.agentSettings().savePairing(
                baseUrl = server.baseUrl,
                deviceJwt = "test-jwt-duplicate-agent",
                deviceId = TEST_DEVICE_ID,
                childId = TEST_CHILD_ID,
                hmacSecret = "test-hmac",
            )
            assertTrue("Synthetic test pairing must persist in AgentSettings", saved)
        }
        SetupCompletionStore.markCompleted(app, TEST_DEVICE_ID)
        // #2453: prior tests call forgetRules(), leaving cachedRules == null so paired fail-closed
        // (AND-03) would immediately send the launched sibling app Home. Load allow-all rules first.
        assertNotNull(
            "rules must load from LocalRulesServer before launching sibling app",
            runBlocking { entry.ruleRepository().refresh() },
        )
        EscapeTestSupport.clearBlockAndDismiss(instrumentation, targetContext, entry)
        device.pressHome()
        device.waitForIdle()
    }

    @After
    fun tearDown() {
        DuplicateAgentRemovalGrace.clear()
        runCatching { EscapeTestSupport.clearLockAndDismiss(targetContext) }
        runCatching {
            val activity = lastPairingActivity
            if (activity != null) {
                instrumentation.runOnMainSync {
                    if (!activity.isFinishing && !activity.isDestroyed) activity.finish()
                }
            }
        }
        lastPairingActivity = null
        runCatching { EscapeTestSupport.runShell(instrumentation, "pm uninstall $SIBLING_PKG") }
        runCatching {
            if (::deviceAdmin.isInitialized && deviceAdmin.isAdminActive()) {
                deviceAdmin.removeAdmin(pinVerified = true)
            }
        }
        runCatching { EscapeTestSupport.clearParentCodeAndGrace(targetContext) }
        runCatching { runBlocking { entry.agentSettings().clearPairing() } }
        runCatching { server.close() }
        runCatching { EscapeTestSupport.runShell(instrumentation, "am force-stop com.android.settings") }
        device.pressHome()
        device.wait(Until.gone(By.pkg(targetContext.packageName)), 5_000L)
        device.waitForIdle()
    }

    private fun scrollAndFindText(text: String) {
        val direct = device.wait(Until.findObject(By.text(text)), 3_000L)
        if (direct != null) return
        runCatching {
            UiScrollable(UiSelector().scrollable(true))
                .scrollIntoView(UiSelector().text(text))
        }
    }

    private fun unlockPinGateIfShown(ownPkg: String, pinTitle: String, continueText: String) {
        if (device.wait(Until.hasObject(By.pkg(ownPkg).text(pinTitle)), 2_500L) != true) return
        var resumedGuard: TamperGuardActivity? = null
        instrumentation.runOnMainSync {
            resumedGuard = ActivityLifecycleMonitorRegistry.getInstance()
                .getActivitiesInStage(Stage.RESUMED)
                .filterIsInstance<TamperGuardActivity>()
                .firstOrNull()
        }
        val guard = resumedGuard
        if (guard != null) {
            EscapeTestSupport.awaitActivityDestroyed(app, TamperGuardActivity::class.java) {
                instrumentation.runOnMainSync {
                    val input = EscapeTestSupport.findViews(guard.window.decorView, EditText::class.java).single()
                    val continueBtn = EscapeTestSupport.findViews(guard.window.decorView, Button::class.java)
                        .first { it.text.toString() == continueText }
                    input.setText(EscapeTestSupport.validTestCode())
                    continueBtn.performClick()
                }
            }
            device.wait(Until.gone(By.pkg(ownPkg).text(pinTitle)), 5_000L)
            return
        }
        val input = device.wait(Until.findObject(By.pkg(ownPkg).clazz(EditText::class.java)), 3_000L)
        val btn = device.wait(Until.findObject(By.pkg(ownPkg).text(continueText)), 3_000L)
        if (input != null && btn != null) {
            input.text = EscapeTestSupport.validTestCode()
            btn.click()
            device.wait(Until.gone(By.pkg(ownPkg).text(pinTitle)), 5_000L)
        }
    }

    @Test
    fun duplicateAgent_openOtherAppAndRemoveLeavesStayingAppPairedAndAdmin() {
        val ownPkg = targetContext.packageName
        val parentSettingsText = targetContext.getString(R.string.c01_parent_settings)
        val pinTitle = targetContext.getString(R.string.pin_gate_title)
        val continueText = targetContext.getString(R.string.pin_gate_continue)
        val openOtherLabel = targetContext.getString(R.string.duplicate_agent_open_other_app)
        val warningText = targetContext.getString(R.string.duplicate_agent_parent_settings_warning)

        val detector = DuplicateAgentDetector(targetContext)
        assertEquals(
            "Both debug apps signed with the same test key must detect trusted sibling $SIBLING_PKG",
            DuplicateAgentPolicy.DetectionResult.Installed(
                SIBLING_PKG,
                DuplicateAgentPolicy.SiblingTrust.OUR_APP,
            ),
            detector.detect(),
        )
        assertEquals(true, DuplicateAgentPolicy.wireValue(detector.detect()))

        // 1. Open staying app -> Parent settings -> unlock with parent PIN.
        val pairingActivity = EscapeTestSupport.awaitActivityResumed(app, PairingActivity::class.java, timeoutMs = 12_000L) {
            app.startActivity(
                Intent(app, PairingActivity::class.java)
                    .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TASK),
            )
        }
        lastPairingActivity = pairingActivity
        scrollAndFindText(parentSettingsText)
        val parentSettingsBtn = device.wait(
            Until.findObject(By.pkg(ownPkg).text(parentSettingsText)),
            EscapeTestSupport.DEFAULT_TIMEOUT_MS,
        )
        assertNotNull("Paired Child Home must show Parent settings", parentSettingsBtn)

        val guard = EscapeTestSupport.awaitActivityResumed(
            app,
            TamperGuardActivity::class.java,
            timeoutMs = EscapeTestSupport.DEFAULT_TIMEOUT_MS,
        ) {
            parentSettingsBtn!!.click()
        }
        assertTrue(
            "TamperGuardActivity must show before Parent settings",
            device.wait(Until.hasObject(By.pkg(ownPkg).text(pinTitle)), EscapeTestSupport.DEFAULT_TIMEOUT_MS),
        )
        EscapeTestSupport.awaitActivityDestroyed(app, TamperGuardActivity::class.java) {
            instrumentation.runOnMainSync {
                val input = EscapeTestSupport.findViews(guard.window.decorView, EditText::class.java).single()
                val continueBtn = EscapeTestSupport.findViews(guard.window.decorView, Button::class.java)
                    .first { it.text.toString() == continueText }
                input.setText(EscapeTestSupport.validTestCode())
                continueBtn.performClick()
            }
        }

        // 2. Verify duplicate-agent notice and "Open other app" button appear, then tap it.
        scrollAndFindText(openOtherLabel)
        assertTrue(
            "Parent settings must show the duplicate-agent warning",
            device.wait(Until.hasObject(By.pkg(ownPkg).text(warningText)), EscapeTestSupport.DEFAULT_TIMEOUT_MS),
        )
        val openOtherBtn = device.wait(
            Until.findObject(By.pkg(ownPkg).text(openOtherLabel)),
            EscapeTestSupport.DEFAULT_TIMEOUT_MS,
        )
        assertNotNull("Parent settings must show '$openOtherLabel'", openOtherBtn)
        openOtherBtn!!.click()

        val siblingOpened = device.wait(Until.hasObject(By.pkg(SIBLING_PKG)), 12_000L) == true
        assertTrue(
            "Tapping '$openOtherLabel' must launch $SIBLING_PKG into the foreground " +
                "(front=${device.currentPackageName}, focus=${EscapeTestSupport.focusSummary(instrumentation)})",
            siblingOpened,
        )

        // 2b. Ahmed 8302127414 condition 2: the PIN above opened its usual two minutes.
        //     End only those two minutes so the removal window alone is active — opening Android
        //     App Info for the staying app must still raise TamperGuardActivity (PIN).
        TamperState.grantGrace(app, 0L)
        assertTrue(
            "The removal window must still be on for $SIBLING_PKG",
            DuplicateAgentRemovalGrace.isGrantedFor(SIBLING_PKG),
        )
        EscapeTestSupport.runShell(
            instrumentation,
            "am start -a android.settings.APPLICATION_DETAILS_SETTINGS -d package:$ownPkg",
        )
        val asked = device.wait(Until.hasObject(By.pkg(ownPkg).text(pinTitle)), 8_000L) == true
        assertTrue(
            "Condition 2: App Info of the staying app ($ownPkg) must still raise the PIN gate while sibling removal grace is active " +
                "(front=${device.currentPackageName}, focus=${EscapeTestSupport.focusSummary(instrumentation)})",
            asked,
        )
        device.pressBack()
        device.wait(Until.gone(By.pkg(ownPkg).text(pinTitle)), 5_000L)
        EscapeTestSupport.runShell(instrumentation, "am force-stop com.android.settings")
        device.waitForIdle()

        // 3. Open Android App Info for the sibling via shell `am start` (bypasses Android 14 BAL
        //    while the sibling is in the foreground) and uninstall it through Android's UI
        //    (entering the staying app's PIN if its guard steps in on the shared "OSRA Kids" label).
        EscapeTestSupport.runShell(
            instrumentation,
            "am start -a android.settings.APPLICATION_DETAILS_SETTINGS -d package:$SIBLING_PKG",
        )
        unlockPinGateIfShown(ownPkg, pinTitle, continueText)
        var uninstallBtn = device.wait(
            Until.findObject(By.text(Pattern.compile("(?i)uninstall"))),
            10_000L,
        )
        if (uninstallBtn == null) {
            unlockPinGateIfShown(ownPkg, pinTitle, continueText)
            uninstallBtn = device.wait(
                Until.findObject(By.text(Pattern.compile("(?i)uninstall"))),
                8_000L,
            )
        }
        assertNotNull(
            "Android App Info for $SIBLING_PKG must expose Uninstall (front=${device.currentPackageName})",
            uninstallBtn,
        )
        uninstallBtn!!.click()
        unlockPinGateIfShown(ownPkg, pinTitle, continueText)
        val okBtn = device.wait(
            Until.findObject(By.text(Pattern.compile("(?i)^(ok|uninstall)$"))),
            8_000L,
        )
        assertNotNull("System uninstall confirmation dialog must appear", okBtn)
        okBtn!!.click()

        val deadline = System.currentTimeMillis() + 15_000L
        while (System.currentTimeMillis() < deadline) {
            if (EscapeTestSupport.runShell(instrumentation, "pm path $SIBLING_PKG").isBlank()) break
            device.waitForIdle(250L)
        }
        assertTrue(
            "Sibling $SIBLING_PKG must be uninstalled after removal",
            EscapeTestSupport.runShell(instrumentation, "pm path $SIBLING_PKG").isBlank(),
        )

        // 4. Verify detector is now clean AND the staying app is still paired and a Device Admin.
        assertEquals(
            "Detector must report NotInstalled after sibling removal",
            DuplicateAgentPolicy.DetectionResult.NotInstalled,
            detector.detect(),
        )
        assertEquals(false, DuplicateAgentPolicy.wireValue(detector.detect()))
        assertTrue(
            "Staying app must remain paired after removing sibling",
            entry.agentSettings().isManagedWhenAlreadyActiveSync(),
        )
        assertEquals(
            "Staying app deviceId must remain unchanged",
            TEST_DEVICE_ID,
            entry.agentSettings().deviceIdSync(),
        )
        assertTrue(
            "Staying app must remain an active Device Admin after removing sibling",
            deviceAdmin.isAdminActive(),
        )
        val clearDeadline = System.currentTimeMillis() + 3_000L
        while (System.currentTimeMillis() < clearDeadline && DuplicateAgentRemovalGrace.isGrantedFor(SIBLING_PKG)) {
            device.waitForIdle(100L)
        }
        assertFalse(
            "Condition 3: removal grace must clear automatically once $SIBLING_PKG is uninstalled",
            DuplicateAgentRemovalGrace.isGrantedFor(SIBLING_PKG),
        )
    }

    /**
     * Ahmed 8302127414 condition 1: Lock always wins over an active sibling removal exception.
     *
     * Mutant that breaks this row: exempting [SIBLING_PKG] inside Lock enforcement or letting
     * [DuplicateAgentRemovalGrace] run while Lock is active.
     */
    @Test
    fun duplicateAgent_lockWinsEvenWhenRemovalGraceIsActive() {
        val ownPkg = targetContext.packageName
        val lockTitle = targetContext.getString(R.string.lock_locked_title)
        assertTrue(
            DuplicateAgentRemovalGrace.grant(
                ownPackage = ownPkg,
                siblingPackage = SIBLING_PKG,
                trust = DuplicateAgentPolicy.SiblingTrust.OUR_APP,
                pairingDeviceId = TEST_DEVICE_ID,
                nowElapsedMs = android.os.SystemClock.elapsedRealtime(),
            ),
        )
        LockState.set(app, LockActivity.MODE_LOCKED)
        EscapeTestSupport.runShell(
            instrumentation,
            "monkey -p $SIBLING_PKG -c android.intent.category.LAUNCHER 1",
        )
        val lockCovered = device.wait(Until.hasObject(By.pkg(ownPkg).text(lockTitle)), 10_000L) == true
        assertTrue(
            "Condition 1: LockActivity must cover $SIBLING_PKG even when removal grace is active " +
                "(front=${device.currentPackageName}, focus=${EscapeTestSupport.focusSummary(instrumentation)})",
            lockCovered,
        )
    }

    companion object {
        private const val SIBLING_PKG = "com.osratech.child.full"
        private const val STAGED_FULL_APK = "/data/local/tmp/osra-full-debug.apk"
        private const val TEST_DEVICE_ID = "test-device-dup-agent"
        private const val TEST_CHILD_ID = "test-child-dup-agent"
    }
}
