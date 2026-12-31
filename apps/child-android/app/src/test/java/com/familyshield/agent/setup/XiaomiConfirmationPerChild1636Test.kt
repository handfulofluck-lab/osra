package com.familyshield.agent.setup

import android.app.AppOpsManager
import android.app.Application
import android.content.ComponentName
import android.content.Context
import android.content.ContextWrapper
import android.content.Intent
import android.content.IntentFilter
import android.content.SharedPreferences
import android.os.PowerManager
import android.os.Process
import android.provider.Settings
import androidx.datastore.core.DataStore
import androidx.datastore.preferences.core.Preferences
import androidx.datastore.preferences.core.emptyPreferences
import com.familyshield.agent.data.AgentSettings
import com.familyshield.agent.security.DeviceAdminManager
import com.familyshield.agent.security.PinAttemptStorage
import com.familyshield.agent.security.PinAttemptStore
import com.familyshield.agent.security.SecureStore
import com.familyshield.agent.security.SecureStoreOpener
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.mockito.Mockito
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config
import org.robolectric.shadows.ShadowBuild

/** #1636: what a parent confirms on Xiaomi's pages belongs to one child. Real pairing, real stores. */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34], application = Application::class)
class XiaomiConfirmationPerChild1636Test {

    private val context: Context get() = RuntimeEnvironment.getApplication()
    private val confirmations get() = context.getSharedPreferences("osra_miui_autostart_confirm_v1", Context.MODE_PRIVATE)

    private val disk = object : DataStore<Preferences> {
        private val saved = MutableStateFlow(emptyPreferences())
        override val data = saved
        override suspend fun updateData(transform: suspend (Preferences) -> Preferences): Preferences =
            transform(saved.value).also { saved.value = it }
    }

    private suspend fun phone(appContext: Context = context): AgentSettings {
        val file = context.getSharedPreferences("test_secure", Context.MODE_PRIVATE)
        val secure = SecureStore {
            SecureStoreOpener<SharedPreferences>(
                openEncrypted = { file },
                openPlain = { file },
                empty = { file },
                deleteFile = {},
                entries = { emptyMap() },
                contains = { store, key -> store.contains(key) },
                putAll = { _, _ -> },
                preservePrimaryOnFailure = { true },
            )
        }
        val noTries = object : PinAttemptStorage {
            override fun get(key: String): String? = null
            override fun put(key: String, value: String?) = Unit
        }
        return AgentSettings(context = appContext, secure = secure, pinAttempts = PinAttemptStore(noTries), store = disk)
            .also { it.classifyPairingState() }
    }

    private suspend fun AgentSettings.pair(child: String, device: String = "dev-$child") =
        savePairing("https://example.test", "jwt-$device", device, child, "hmac-$device")

    /** The pairing is gone, but no removal ran. */
    private suspend fun losePairing() {
        context.getSharedPreferences("test_secure", Context.MODE_PRIVATE).edit().clear().commit()
        disk.updateData { emptyPreferences() }
    }

    /** What the setup does: Xiaomi's page opens, the parent comes back and confirms with the PIN. */
    private suspend fun confirmBatteryPage(settings: AgentSettings) {
        MiuiAutostartPolicy.recordBatterySaverOpened(context, PAGE.flattenToString())
        MiuiAutostartPolicy.confirmByParent(context, confirmedFor(settings))
        assertTrue(MiuiAutostartPolicy.isBatterySaverConfirmed(context))
    }

    private suspend fun confirmedFor(settings: AgentSettings): String? = MiuiAutostartPolicy.confirmedFor(
        noPairing = PairingClassifier.canStartSave(settings.currentDecisionSnapshot()),
        childId = settings.childId(),
    )

    private fun stepGranted() = GrantChecks(context, DeviceAdminManager(context)).isGranted(OnboardingPolicy.Grant.BATTERY)

    private fun setExempt(exempt: Boolean) =
        shadowOf(context.getSystemService(PowerManager::class.java)).setIgnoringBatteryOptimizations(context.packageName, exempt)

    private fun setAutostart(mode: Int) {
        AppOpsManager::class.java
            .getMethod("setMode", Int::class.java, Int::class.java, String::class.java, Int::class.java)
            .invoke(context.getSystemService(AppOpsManager::class.java), MiuiAutostartPolicy.OP_AUTO_START, Process.myUid(), context.packageName, mode)
    }

    /** A phone whose Autostart answer can't be read, so the parent's word counts there too. */
    private val unreadable = object : ContextWrapper(RuntimeEnvironment.getApplication()) {
        override fun getApplicationContext(): Context = this
        override fun getSystemService(name: String): Any? =
            if (name == Context.APP_OPS_SERVICE) null else super.getSystemService(name)
    }

    @Before
    fun aXiaomiPhoneWithItsOwnBatteryPage() {
        ShadowBuild.setManufacturer("Xiaomi")
        setAutostart(AppOpsManager.MODE_ALLOWED)
        val packages = shadowOf(context.packageManager)
        packages.addActivityIfNotPresent(PAGE)
        packages.addIntentFilterForActivity(
            PAGE,
            IntentFilter(Settings.ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS).apply {
                addCategory(Intent.CATEGORY_DEFAULT)
                addDataScheme("package")
            },
        )
    }

    /** Mutants: drop every confirmation; bind the one from before pairing to nobody. */
    @Test
    fun `confirmed in this setup before pairing - it counts, and it stays for the same child`() = runBlocking {
        val settings = phone()
        confirmBatteryPage(settings)
        assertTrue(settings.pair("amal"))
        assertTrue("not asked twice in one setup", stepGranted())

        settings.clearPairing()
        assertTrue("the removal alone changes nothing", MiuiAutostartPolicy.isBatterySaverConfirmed(context))
        assertTrue(phone().pair("amal", device = "dev-2"))
        assertTrue("the same child after a removal", stepGranted())

        losePairing()
        assertTrue(phone().pair("amal", device = "dev-3"))
        assertTrue("the same child after a lost pairing", stepGranted())
    }

    /** Mutants: keep every confirmation; leave the "before pairing" mark on it, so it counts for the next child too. */
    @Test
    fun `another child is asked again, also a sibling, and also when Android's list says yes by itself`() = runBlocking {
        for (beforePairing in listOf(true, false)) for (removed in listOf(true, false)) for (exempt in listOf(true, false)) {
            val case = "beforePairing=$beforePairing removed=$removed exempt=$exempt"
            setExempt(exempt)
            val settings = phone()
            if (beforePairing) confirmBatteryPage(settings)
            assertTrue(case, settings.pair("amal"))
            if (!beforePairing) confirmBatteryPage(settings)
            if (removed) settings.clearPairing() else losePairing()

            val next = phone()
            assertTrue(case, next.pair("sami"))
            assertFalse(case, MiuiAutostartPolicy.isBatterySaverConfirmed(context))
            assertFalse("$case: the step is open again", stepGranted())
            val step = MiuiAutostartPolicy.evaluateForDevice(context)
            assertEquals(case, NextBatteryStep.OPEN_BATTERY_SAVER, step.nextStep)
            assertFalse("$case: the page is opened first", step.shouldOfferConfirmation)

            confirmBatteryPage(next)
            assertTrue("$case: confirmed for the new child", stepGranted())
            losePairing()
            assertTrue(case, phone().pair("sami", device = "dev-again"))
            assertTrue(case, stepGranted())
            losePairing()
            confirmations.edit().clear().commit()
        }
    }

    /** Mutant: treat a missing child as the same one. */
    @Test
    fun `a confirmation from an older build counts until the next pairing, then it is asked again`() = runBlocking {
        assertTrue(phone().pair("amal"))
        confirmations.edit()
            .putBoolean("battery_saver_opened", true)
            .putString("battery_saver_opened_component", PAGE.flattenToString())
            .putBoolean("battery_saver_confirmed", true)
            .putLong("battery_saver_attested_at_ms", 1_764_400_000_000L)
            .putBoolean("parent_confirmed", true)
            .putLong("autostart_attested_at_ms", 1_764_400_000_000L)
            .commit()
        assertTrue("the update alone asks nothing", stepGranted())
        assertTrue(MiuiAutostartPolicy.isParentConfirmed(context))

        losePairing()
        assertTrue(phone().pair("amal", device = "dev-2"))
        assertFalse("also for the same child: the old build didn't note it", stepGranted())
        assertFalse(MiuiAutostartPolicy.isParentConfirmed(context))
    }

    /** Mutant: bind only the battery page. */
    @Test
    fun `an unreadable Autostart follows the same rule`() = runBlocking {
        val settings = phone()
        MiuiAutostartPolicy.confirmByParent(unreadable, confirmedFor(settings))
        assertTrue(settings.pair("amal"))
        assertTrue(MiuiAutostartPolicy.isGranted(unreadable))
        losePairing()
        assertTrue(phone().pair("amal", device = "dev-2"))
        assertTrue("same child", MiuiAutostartPolicy.isGranted(unreadable))
        losePairing()
        assertTrue(phone().pair("sami"))
        assertFalse("another child", MiuiAutostartPolicy.isGranted(unreadable))
        assertTrue(MiuiAutostartPolicy.evaluateForDevice(unreadable).shouldOfferConfirmation)
    }

    /** Mutants: tell the parent as soon as the confirmation is dropped; or never again once it was dropped. */
    @Test
    fun `asking again is no lost setting, and a lost setting is still told`() = runBlocking {
        SetupCompletionStore.markUpgradeMigrated(context)
        setExempt(true)
        val first = phone()
        confirmBatteryPage(first)
        assertTrue(first.pair("amal"))
        BatteryExemptionWatchdog.check(context, first, BatteryExemptionWatchdog.REASON_HEALTH_SAMPLE)
        losePairing()

        val settings = phone()
        assertTrue(settings.pair("sami"))
        setExempt(false)
        suspend fun told(): Boolean {
            BatteryExemptionWatchdog.check(context, settings, BatteryExemptionWatchdog.REASON_HEALTH_SAMPLE)
            return settings.batteryEpisode().noticeShown
        }
        assertFalse("the step is open in the setup: no notice, no alert", told())

        confirmBatteryPage(settings)
        SetupCompletionStore.markCompleted(context, settings.deviceId())
        assertFalse("confirmed", told())
        setAutostart(AppOpsManager.MODE_IGNORED)
        settings.setBatteryExemptObserved()
        settings.clearBatteryDropLogged()
        assertTrue("a refused Autostart is a real loss", told())
    }

    /** Mutant: pair although the old confirmation could not be dropped. */
    @Test
    fun `the old confirmation could not be dropped - no pairing, and the next try still drops it`() = runBlocking {
        val first = phone()
        confirmBatteryPage(first)
        assertTrue(first.pair("amal"))
        losePairing()

        val stuck = object : ContextWrapper(context) {
            override fun getApplicationContext(): Context = this
            override fun getSharedPreferences(name: String, mode: Int): SharedPreferences {
                val file = super.getSharedPreferences(name, mode)
                if (name != "osra_miui_autostart_confirm_v1") return file
                return object : SharedPreferences by file {
                    override fun edit(): SharedPreferences.Editor =
                        Mockito.mock(SharedPreferences.Editor::class.java, Mockito.RETURNS_SELF)
                }
            }
        }
        val settings = phone(stuck)
        assertFalse(settings.pair("sami"))
        assertFalse(settings.isSignAndUploadAllowed())
        assertTrue(phone().pair("sami"))
        assertFalse(stepGranted())
    }

    @Test
    fun `the opened Autostart page is forgotten with its confirmation, so the next child starts at the page`() = runBlocking {
        val settings = phone()
        assertFalse(MiuiAutostartPolicy.hasAutostartBeenOpened(context))
        MiuiAutostartPolicy.recordAutostartOpened(context)
        MiuiAutostartPolicy.confirmByParent(unreadable, confirmedFor(settings))
        assertTrue(settings.pair("amal"))
        assertTrue("the same child", MiuiAutostartPolicy.hasAutostartBeenOpened(context))

        settings.clearPairing()
        assertTrue(phone().pair("badr"))
        assertFalse("another child", MiuiAutostartPolicy.hasAutostartBeenOpened(context))
    }

    @Test
    fun `the child is kept as a hash, and an unknown child is nobody`() = runBlocking {
        val settings = phone()
        assertTrue(settings.pair("amal"))
        confirmBatteryPage(settings)
        assertFalse(confirmations.all.values.any { it.toString().contains("amal") })
        assertNull(MiuiAutostartPolicy.confirmedFor(noPairing = false, childId = null))
        assertNotEquals(
            MiuiAutostartPolicy.confirmedFor(noPairing = false, childId = "amal"),
            MiuiAutostartPolicy.confirmedFor(noPairing = false, childId = "sami"),
        )
    }

    /** Xiaomi's page is found but doesn't start: Android's list opened instead, so the step can still be finished. */
    @Test
    fun `no dead end when Xiaomi's page does not start or is gone`() = runBlocking {
        suspend fun askedAgain() {
            confirmations.edit().clear().putBoolean("battery_saver_confirmed", true).commit()
            losePairing()
            assertTrue(phone().pair("sami"))
            setExempt(true)
            assertFalse(stepGranted())
        }
        askedAgain()
        MiuiAutostartPolicy.batterySaverScreenDidNotOpen(context)
        assertTrue("Android's list decides", stepGranted())

        askedAgain()
        shadowOf(context.packageManager).removeActivity(PAGE)
        assertTrue("without the page, as on any other phone", stepGranted())
    }

    private companion object {
        val PAGE = ComponentName("com.miui.powerkeeper", "com.miui.powerkeeper.ui.HiddenAppsConfigActivity")
    }
}
