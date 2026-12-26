package com.familyshield.agent.setup

import android.app.Application
import android.content.Context
import android.content.SharedPreferences
import com.familyshield.agent.data.AgentSettings
import com.familyshield.agent.security.NoopSharedPreferences
import com.familyshield.agent.security.ParentPinStatus
import com.familyshield.agent.security.ParentPinStore
import com.familyshield.agent.security.SecureStore
import com.familyshield.agent.security.SecureStoreOpener
import com.familyshield.agent.services.AccessibilityMonitorService
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.mockito.Mockito
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.annotation.Config

/**
 * A phone waiting for its first parent PIN asks for one, in whatever order setup ran.
 *
 * Uses the real accessibility service check, the real completion record and the real PIN store.
 */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34], application = Application::class)
class PinStepAfterPairingTest {

    private val context: Context get() = RuntimeEnvironment.getApplication()
    private val securePrefs: SharedPreferences get() = context.getSharedPreferences("test_secure", Context.MODE_PRIVATE)

    @Before
    fun firstRun() {
        // PairingActivity records this while the phone is still unpaired.
        SetupCompletionStore.markUpgradeMigrated(context)
    }

    /** A new [SecureStore] and [ParentPinStore] each time, as after a restart of the app. */
    private fun pinStore(): ParentPinStore = ParentPinStore(
        context,
        SecureStore {
            SecureStoreOpener<SharedPreferences>(
                openEncrypted = { securePrefs },
                openPlain = { context.getSharedPreferences("test_plain", Context.MODE_PRIVATE) },
                empty = { NoopSharedPreferences() },
                deleteFile = {},
                entries = { emptyMap() },
                contains = { store, key -> store.contains(key) },
                putAll = { _, _ -> },
            )
        },
    )

    private fun status(deviceId: String = DEVICE): ParentPinStatus = pinStore().resolveStatus(
        deviceId = deviceId,
        setupCompletedOnce = SetupCompletionStore.isCompletedForDevice(context, deviceId),
    )

    /** What `AgentSettings.savePairing` leaves in the encrypted store. */
    private fun savePairing() {
        securePrefs.edit().putString("device_token", "token").putString("hmac_secret", "secret").commit()
    }

    private fun accessibilityEvent(deviceId: String = DEVICE) {
        val service = Robolectric.buildService(AccessibilityMonitorService::class.java).get()
        val settings = Mockito.mock(AgentSettings::class.java)
        Mockito.`when`(settings.isManagedWhenAlreadyActiveSync()).thenReturn(true)
        Mockito.`when`(settings.deviceIdSync()).thenReturn(deviceId)
        service.settings = settings
        val grants = Mockito.mock(GrantChecks::class.java) { true }
        AccessibilityMonitorService::class.java.getDeclaredField("grantChecks\$delegate")
            .apply { isAccessible = true }
            .set(service, lazyOf(grants))
        val suppressed = AccessibilityMonitorService::class.java
            .getDeclaredMethod("requiredGrantsIncompleteForPairedDevice")
            .apply { isAccessible = true }
            .invoke(service) as Boolean
        assertFalse("protection runs once every permission is there", suppressed)
    }

    @Test
    fun `permissions first, then pairing, then an accessibility event before the PIN page`() {
        savePairing()
        accessibilityEvent()
        assertTrue(SetupCompletionStore.isCompletedForDevice(context, DEVICE))

        assertEquals(ParentPinStatus.CONFIRMED_ABSENT, status())
        assertEquals(PairedScreen.SET_PIN, SetupResumePolicy.pairedScreen(status()))
    }

    @Test
    fun `an event while the PIN page is open, then the app closed and opened again`() {
        savePairing()
        assertEquals("the PIN page opens", ParentPinStatus.CONFIRMED_ABSENT, status())
        accessibilityEvent()
        assertEquals("return to the app", GuidedStage.SET_PIN, SetupResumePolicy.resolvePairedStage(status(), GuidedStage.SET_PIN))
        assertEquals("a new start", GuidedStage.SET_PIN, SetupResumePolicy.resolvePairedStage(status(), null))
        accessibilityEvent()
        assertEquals("and again", GuidedStage.SET_PIN, SetupResumePolicy.resolvePairedStage(status(), null))

        assertTrue(pinStore().set("4829", DEVICE))
        assertEquals("only a saved PIN ends it", ParentPinStatus.SET, status())
    }

    @Test
    fun `a phone updated from an older version without a PIN asks for one`() {
        savePairing()
        SetupCompletionStore.markCompleted(context, DEVICE)
        assertEquals(ParentPinStatus.CONFIRMED_ABSENT, status())
    }

    @Test
    fun `a phone that had a PIN and lost it never opens the PIN page`() {
        savePairing()
        accessibilityEvent()
        assertTrue(pinStore().set("4829", DEVICE))
        securePrefs.edit().remove(SecureStore.KEY_PARENT_PIN).commit()

        assertEquals(ParentPinStatus.UNVERIFIABLE, status())
        assertEquals(PairedScreen.UNVERIFIABLE_RETRY, SetupResumePolicy.pairedScreen(status()))
        accessibilityEvent()
        assertEquals("after another event", ParentPinStatus.UNVERIFIABLE, status())
    }

    @Test
    fun `an updated phone whose PIN was read once and then lost never opens the PIN page`() {
        savePairing()
        assertTrue(pinStore().set("4829", DEVICE))
        val hash = securePrefs.getString(SecureStore.KEY_PARENT_PIN, null)
        pinStore().clear() // an older version kept the PIN and no separate record of it
        securePrefs.edit().putString(SecureStore.KEY_PARENT_PIN, hash).commit()
        SetupCompletionStore.markCompleted(context, DEVICE)

        assertEquals(ParentPinStatus.SET, status())
        securePrefs.edit().remove(SecureStore.KEY_PARENT_PIN).commit()
        assertEquals(ParentPinStatus.UNVERIFIABLE, status())
    }

    @Test
    fun `an emptied encrypted store with a completed setup never opens the PIN page`() {
        SetupCompletionStore.markCompleted(context, DEVICE)
        assertEquals("the PIN may have been lost with the rest", ParentPinStatus.UNVERIFIABLE, status())
    }

    @Test
    fun `a token moved in from an older plain copy proves nothing`() {
        savePairing()
        securePrefs.edit().putString(SecureStore.KEY_TOKEN_MOVED_IN, "1").commit()
        SetupCompletionStore.markCompleted(context, DEVICE)
        assertEquals(ParentPinStatus.UNVERIFIABLE, status())
    }

    @Test
    fun `the PIN is saved while events and new starts run, and neither the retry screen nor a second PIN page follows`() {
        savePairing()
        accessibilityEvent()
        val store = pinStore()
        val stop = java.util.concurrent.atomic.AtomicBoolean(false)
        val saved = java.util.concurrent.atomic.AtomicBoolean(false)
        val wrong = java.util.concurrent.ConcurrentLinkedQueue<String>()
        val readers = List(4) {
            kotlin.concurrent.thread {
                while (!stop.get()) {
                    val savedBefore = saved.get()
                    val seen = store.resolveStatus(DEVICE, setupCompletedOnce = true)
                    if (seen == ParentPinStatus.UNVERIFIABLE) wrong.add("retry screen")
                    if (savedBefore && seen != ParentPinStatus.SET) wrong.add("second PIN page")
                }
            }
        }
        assertTrue(store.set("4829", DEVICE))
        saved.set(true)
        accessibilityEvent()
        Thread.sleep(50)
        stop.set(true)
        readers.forEach { it.join() }
        assertEquals(emptyList<String>(), wrong.distinct())
    }

    @Test
    fun `the hash is written between the two reads`() {
        savePairing()
        SetupCompletionStore.markCompleted(context, DEVICE)
        val secure = SecureStore {
            SecureStoreOpener<SharedPreferences>(
                openEncrypted = { securePrefs },
                openPlain = { context.getSharedPreferences("test_plain", Context.MODE_PRIVATE) },
                empty = { NoopSharedPreferences() },
                deleteFile = {},
                entries = { emptyMap() },
                contains = { store, key -> store.contains(key) },
                putAll = { _, _ -> },
            )
        }
        val marker = object : com.familyshield.agent.security.ParentPinMarkerStore by
            com.familyshield.agent.security.InMemoryParentPinMarkerStore() {
            override fun readMarker(): com.familyshield.agent.security.PinMarkerRead {
                securePrefs.edit().putString(SecureStore.KEY_PARENT_PIN, "hash").commit()
                return com.familyshield.agent.security.PinMarkerRead(readable = true, present = true, deviceId = DEVICE)
            }
        }
        assertEquals(ParentPinStatus.SET, ParentPinStore(secure, marker) { true }.resolveStatus(DEVICE, true))
    }

    @Test
    fun `a value that cannot be decrypted counts as unreadable, not as empty`() {
        savePairing()
        SetupCompletionStore.markCompleted(context, DEVICE)
        val broken = Mockito.mock(SharedPreferences::class.java) { throw SecurityException("Could not decrypt value.") }
        val secure = SecureStore {
            SecureStoreOpener<SharedPreferences>(
                openEncrypted = { broken },
                openPlain = { context.getSharedPreferences("test_plain", Context.MODE_PRIVATE) },
                empty = { NoopSharedPreferences() },
                deleteFile = {},
                entries = { emptyMap() },
                contains = { _, _ -> false },
                putAll = { _, _ -> },
            )
        }
        assertEquals(ParentPinStatus.UNVERIFIABLE, ParentPinStore(context, secure).resolveStatus(DEVICE, true))
    }

    private companion object {
        const val DEVICE = "dev-1"
    }
}
