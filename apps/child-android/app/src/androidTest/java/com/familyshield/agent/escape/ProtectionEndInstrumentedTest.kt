package com.familyshield.agent.escape

import android.app.Application
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import androidx.test.uiautomator.By
import androidx.test.uiautomator.UiDevice
import androidx.test.uiautomator.Until
import com.familyshield.agent.R
import com.familyshield.agent.commands.LockActivity
import com.familyshield.agent.data.ConsentState
import com.familyshield.agent.data.ProtectionEnd
import com.familyshield.agent.data.RuleRepository
import com.familyshield.agent.di.WorkerEntryPoint
import com.familyshield.agent.enforcement.BedtimeLockOverrideStore
import com.familyshield.agent.enforcement.BlockActivity
import com.familyshield.agent.enforcement.BlockExplainPolicy
import com.familyshield.agent.enforcement.LockState
import com.familyshield.agent.setup.SetupCompletionStore
import dagger.hilt.android.EntryPointAccessors
import java.time.LocalTime
import java.time.format.DateTimeFormatter
import kotlinx.coroutines.runBlocking
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith

/**
 * ADR-0008, amendment 2026-12-24: when the server says that protection has ended, the phone lets go, and nothing else
 * makes it let go. The real app runs against [LocalRulesServer]: read -> `ConsentState` -> release -> screen.
 *
 * Mutant for the release rows: remove `addEndListener` in `FamilyShieldApp`. For the wrong answers: release on any 428.
 */
@RunWith(AndroidJUnit4::class)
class ProtectionEndInstrumentedTest {

    private val instrumentation = InstrumentationRegistry.getInstrumentation()
    private val targetContext = instrumentation.targetContext
    private val app: Application get() = targetContext.applicationContext as Application
    private val lockTitle get() = targetContext.getString(R.string.lock_locked_title)

    private lateinit var device: UiDevice
    private lateinit var server: LocalRulesServer
    private lateinit var entry: WorkerEntryPoint
    private lateinit var target: EscapeTestSupport.TargetAppIntent
    private var version = 1

    /** On failure only: in which order Home, the raise and the block screen ran. */
    @get:Rule
    val blockOrder = BlockEventOrder(instrumentation) { setOfNotNull(if (::target.isInitialized) target.packageName else null) }

    @Before
    fun setUp() {
        device = EscapeTestSupport.configureUiDevice(instrumentation)
        EscapeTestSupport.ensureAccessibilityMonitorBound(instrumentation, targetContext)
        EscapeTestSupport.clearLockAndDismiss(targetContext)
        BedtimeLockOverrideStore.clear(app)
        server = LocalRulesServer()
        entry = EntryPointAccessors.fromApplication(app, WorkerEntryPoint::class.java)
        runBlocking {
            assertTrue(
                entry.agentSettings().savePairing(
                    baseUrl = server.baseUrl,
                    deviceJwt = "test-jwt-protection-end",
                    deviceId = DEVICE_ID,
                    childId = CHILD_ID,
                    hmacSecret = "test-hmac",
                ),
            )
        }
        SetupCompletionStore.markCompleted(app, DEVICE_ID)
        target = EscapeTestSupport.findNonEssentialLaunchableApp(targetContext)
        EscapeTestSupport.runShell(instrumentation, "am force-stop ${target.packageName}")
        syncRules()
        device.pressHome()
        device.waitForIdle()
    }

    @After
    fun tearDown() {
        blockOrder.endOfTest()
        runCatching { server.silent = false }
        runCatching { server.refusal = null }
        runCatching { syncRules() }
        runCatching { entry.ruleRepository().setPausedInternet(false) }
        runCatching { BedtimeLockOverrideStore.clear(app) }
        runCatching { EscapeTestSupport.clearLockAndDismiss(targetContext) }
        runCatching { runBlocking { entry.ruleRepository().forgetRules() } }
        runCatching { runBlocking { entry.agentSettings().clearPairing() } }
        runCatching { server.close() }
        runCatching { EscapeTestSupport.runShell(instrumentation, "am force-stop ${target.packageName}") }
        device.pressHome()
        device.wait(Until.gone(By.pkg(targetContext.packageName)), 3_000L)
    }

    private fun syncRules(bedtime: Pair<String, String> = "00:00" to "00:00", appRules: String = "") {
        version += 1
        server.refusal = null
        server.rulesJsonBody =
            """{"id":"rules-end","rulesVersion":$version,"childId":"$CHILD_ID","appRules":[$appRules],""" +
                """"screenTime":{"dailyLimitMinutes":0,"weekendLimitMinutes":0,""" +
                """"bedtimeStart":"${bedtime.first}","bedtimeEnd":"${bedtime.second}"}}"""
        assertEquals(version, runBlocking { entry.ruleRepository().refresh() }?.rulesVersion)
        assertFalse("a good read of the rules means that protection runs", entry.consentState().isPaused())
    }

    /** The next signed-in read gets this answer. */
    private fun answer(status: Int, mark: String = "") {
        server.refusal = status to """{"error":"parental_consent_required","childId":"$CHILD_ID"$mark}"""
        runBlocking { entry.ruleRepository().refresh() }
    }

    private fun end() = answer(428, FINAL)

    private fun lockByCommand() {
        EscapeTestSupport.awaitActivityResumed(app, LockActivity::class.java) {
            entry.commandDispatcher().dispatch("lock", emptyMap())
        }
        assertTrue(LockState.isActive(app))
        assertTrue(device.wait(Until.hasObject(By.pkg(targetContext.packageName).text(lockTitle)), 10_000L))
    }

    private fun assertStillLocked(why: String) {
        assertTrue(why, LockState.isActive(app))
        assertTrue(why, device.hasObject(By.pkg(targetContext.packageName).text(lockTitle)))
    }

    /**
     * The block screen has drawn, and stays. A second raise right after the first asks the consent state again, so an
     * end during it would prove nothing.
     */
    private fun assertBlockScreenStays(reason: Int) {
        // The headline names the app, isolated the way the screen does it; the pill names the reason.
        val headline = By.pkg(targetContext.packageName)
            .text(targetContext.getString(R.string.c02_paused_title, BlockExplainPolicy.ltrIsolate(target.label)))
        val pill = By.pkg(targetContext.packageName).text(targetContext.getString(reason))
        // Wait first, then say what is there: a message is built before the assertion it belongs to.
        val shown = (device.wait(Until.hasObject(headline), 10_000L) ?: false) &&
            (device.wait(Until.hasObject(pill), 5_000L) ?: false)
        if (!shown) fail("the block screen must show; ${onScreen()}")
        val gone = device.wait(Until.gone(headline), 5_000L) ?: false
        if (gone) fail("the block screen must stay until protection ends; ${onScreen()}")
    }

    /** What the test sees instead. An emulator with synthetic data, so its texts hold nothing private. */
    private fun onScreen(): String {
        val ours = device.findObjects(By.pkg(targetContext.packageName))
        val texts = ours.mapNotNull { node -> runCatching { node.text }.getOrNull() }.distinct().take(12)
        return "front=${device.currentPackageName} ours=${ours.size} texts=$texts"
    }

    /** The proof that matters to the child: an ordinary app opens and stays open. */
    private fun assertPhoneIsFree() {
        assertFalse("no manual lock is left", LockState.isActive(app))
        assertTrue(
            "no OSRA screen is left",
            device.wait(Until.gone(By.pkg(targetContext.packageName)), 10_000L),
        )
        app.startActivity(target.intent)
        assertTrue("an app must open", device.wait(Until.hasObject(By.pkg(target.packageName)), 15_000L))
        device.waitForIdle()
        assertFalse(
            "no lock or block screen may come back",
            device.wait(Until.hasObject(By.pkg(targetContext.packageName)), 3_000L) ?: false,
        )
    }

    @Test
    fun manualLockOnScreenGoes() {
        lockByCommand()
        end()
        assertPhoneIsFree()
    }

    @Test
    fun bedtimeScreenGoes() {
        val fmt = DateTimeFormatter.ofPattern("HH:mm")
        val now = LocalTime.now()
        EscapeTestSupport.awaitActivityResumed(app, LockActivity::class.java, timeoutMs = 15_000L) {
            app.startActivity(target.intent)
            device.wait(Until.hasObject(By.pkg(target.packageName)), 15_000L)
            syncRules(bedtime = now.minusHours(2).format(fmt) to now.plusHours(2).format(fmt))
        }
        end()
        assertPhoneIsFree()
    }

    @Test
    fun blockScreenOfABlockedAppGoes() {
        syncRules(appRules = """{"packageId":"${target.packageName}","appName":"t","action":"block","dailyLimitMinutes":0}""")
        EscapeTestSupport.awaitActivityResumed(app, BlockActivity::class.java, timeoutMs = 15_000L) {
            app.startActivity(target.intent)
        }
        assertBlockScreenStays(R.string.c02_reason_blocked)
        end()
        assertPhoneIsFree()
    }

    @Test
    fun usedUpLimitGoes() {
        val now = System.currentTimeMillis()
        entry.ruleRepository().onForegroundEvent(target.packageName, now - 4 * 60_000L)
        entry.ruleRepository().onForegroundEnded(now)
        syncRules(appRules = """{"packageId":"${target.packageName}","appName":"t","action":"time_limit","dailyLimitMinutes":1}""")
        assertEquals(RuleRepository.Decision.TIME_LIMIT_REACHED, entry.ruleRepository().evaluate(target.packageName))
        EscapeTestSupport.awaitActivityResumed(app, BlockActivity::class.java, timeoutMs = 15_000L) {
            app.startActivity(target.intent)
        }
        assertBlockScreenStays(R.string.c02_reason_app_limit)
        end()
        assertPhoneIsFree()
    }

    @Test
    fun pausedInternetGoes() {
        entry.commandDispatcher().dispatch("pause_internet", emptyMap())
        assertTrue(entry.ruleRepository().isInternetPaused())
        end()
        assertFalse(entry.ruleRepository().isInternetPaused())
    }

    @Test
    fun theEndHoldsOfflineAndIsReadBackByANewStart() {
        lockByCommand()
        end()
        server.silent = true
        runBlocking { entry.ruleRepository().refresh() }
        assertPhoneIsFree()
        val afterRestart = ConsentState(entry.agentSettings(), app)
        assertEquals(ProtectionEnd.Kind.FINAL, afterRestart.protectionEnd())
        assertTrue(afterRestart.isPaused())
    }

    @Test
    fun anOldLockThatArrivesLateDoesNothing() {
        end()
        entry.commandDispatcher().dispatch("lock", emptyMap())
        assertPhoneIsFree()
    }

    @Test
    fun noAnswerChangesNothing() {
        lockByCommand()
        server.silent = true
        runBlocking { entry.ruleRepository().refresh() }
        assertStillLocked("no answer")
        assertFalse(entry.consentState().isPaused())
    }

    @Test
    fun aServerErrorChangesNothingEvenWithTheMarkInIt() {
        lockByCommand()
        answer(503, FINAL)
        assertStillLocked("503")
        assertFalse(entry.consentState().isPaused())
    }

    @Test
    fun aRefusalWithoutTheMarkReleasesNothing() {
        lockByCommand()
        answer(428)
        assertStillLocked("428 without the mark")
        assertNull(entry.consentState().protectionEnd())
    }

    @Test
    fun theParentsUnlockInAPlainRefusalOpensThePhoneAndCollectionStaysOff() {
        lockByCommand()
        server.refusal = 428 to """{"error":"parental_consent_required","childId":"$CHILD_ID",""" +
            """"releaseCommands":[{"id":"cmd-unlock","type":"unlock","payload":{},"ts":"2026-12-24T00:00:00.000Z"}]}"""
        runBlocking { runCatching { entry.commandPoller().pollOnce() } }
        assertTrue("collection stays off", entry.consentState().isPaused())
        assertPhoneIsFree()
    }

    @Test
    fun protectionThatStartsAgainDoesNotBringTheLockBack() {
        lockByCommand()
        end()
        assertPhoneIsFree()
        syncRules()
        assertNull(entry.consentState().protectionEnd())
        assertFalse(LockState.isActive(app))
        lockByCommand()
    }

    /**
     * The same process pairs again: no restart, and no answer from the server in between.
     * Mutant: remove `addPairingListener` in `ConsentState`, and the new pairing starts without removal protection.
     */
    @Test
    fun aNewPairingStartsProtectedAtOnceAndAFailedOneChangesNothing() {
        end()
        val consent = entry.consentState()
        assertTrue(consent.removalReleased())
        server.silent = true

        // Half a character can't be stored as UTF-8, so the secure store doesn't read back what was written.
        assertFalse("this pairing must fail to save", pair(jwt = "test-jwt-\uD800", deviceId = "test-device-not-saved"))
        assertEquals("a failed pairing changes nothing", ProtectionEnd.Kind.FINAL, consent.protectionEnd())
        assertTrue(consent.removalReleased())
        assertEquals(DEVICE_ID, entry.agentSettings().deviceIdSync())

        // "Pair again" clears the old pairing first, as the app does; a phone that is still paired refuses a new one.
        runBlocking { entry.agentSettings().clearPairing() }
        assertTrue(pair(jwt = "test-jwt-paired-again", deviceId = "test-device-paired-again"))
        assertNull("the old end is gone at once", consent.protectionEnd())
        assertFalse(consent.removalReleased())
        assertTrue("collection still waits for the server's yes", consent.isPaused())
        assertNull("and a restart agrees", ConsentState(entry.agentSettings(), app).protectionEnd())

        server.silent = false
        syncRules()
    }

    private fun pair(jwt: String, deviceId: String): Boolean = runBlocking {
        entry.agentSettings().savePairing(server.baseUrl, jwt, deviceId, CHILD_ID, "test-hmac")
    }

    private companion object {
        const val DEVICE_ID = "test-device-protection-end"
        const val CHILD_ID = "test-child-protection-end"
        const val FINAL = ""","protectionEnded":true,"endKind":"final""""
    }
}
