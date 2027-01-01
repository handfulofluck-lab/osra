package com.familyshield.agent.network

import android.app.Application
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.SharedPreferences
import android.os.Looper
import androidx.core.content.ContextCompat
import com.familyshield.agent.data.AgentSettings
import com.familyshield.agent.data.RuleRepository
import com.familyshield.agent.security.DeviceAdminManager
import com.familyshield.agent.security.ParentPinStatus
import com.familyshield.agent.security.ParentPinStore
import com.familyshield.agent.security.SecureStore
import com.familyshield.agent.security.SecureStoreOpener
import com.familyshield.agent.security.NoopSharedPreferences
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitAll
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.mockito.Mockito
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config

/** Remove, pair again, remove: the second removal works too, with no restart of the app in between. */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34], application = Application::class)
class SecondRemovalTest {

    private val context: Context get() = RuntimeEnvironment.getApplication()
    private var deviceId: String? = null
    private var cleared = 0
    private var pending = false
    private var adminActive = false
    private var failPendingWrites = 0

    private val pin by lazy {
        val prefs = context.getSharedPreferences("test_secure", Context.MODE_PRIVATE)
        ParentPinStore(
            context,
            SecureStore {
                SecureStoreOpener<SharedPreferences>(
                    openEncrypted = { prefs },
                    openPlain = { context.getSharedPreferences("test_plain", Context.MODE_PRIVATE) },
                    empty = { NoopSharedPreferences() },
                    deleteFile = {},
                    entries = { emptyMap() },
                    contains = { store, key -> store.contains(key) },
                    putAll = { _, _ -> },
                )
            },
        )
    }

    private fun unlinker(): DeviceUnlinker {
        val settings = Mockito.mock(AgentSettings::class.java) { call ->
            when (call.method.name) {
                "deviceId" -> deviceId
                "clearPairing" -> { cleared++; deviceId = null; Unit }
                "setUnlinkPending" -> {
                    if (failPendingWrites > 0) {
                        failPendingWrites -= 1
                        throw IllegalStateException("DataStore write failed")
                    }
                    pending = call.getArgument(0)
                    Unit
                }
                "finishUnlink" -> { pending = false; Unit }
                "removalNoticeDue" -> true
                "recordRemovalNotice" -> Unit
                "saveFirstRevokedAtMs" -> Unit
                else -> Mockito.RETURNS_DEFAULTS.answer(call)
            }
        }
        val admin = Mockito.mock(DeviceAdminManager::class.java)
        Mockito.`when`(admin.isAdminActive()).thenAnswer { adminActive }
        return DeviceUnlinker(context, settings, Mockito.mock(RuleRepository::class.java), admin, pin).apply { showNotice = {} }
    }

    @Test
    fun `remove, pair, remove in one run of the app`() = runBlocking {
        val unlinker = unlinker()
        deviceId = "dev-1"
        unlinker.unlink()
        assertNull(deviceId)

        deviceId = "dev-2"
        unlinker.unlink()
        assertNull("the second removal clears the new pairing", deviceId)
        assertEquals(2, cleared)
    }

    @Test
    fun `two polls that see the same removal run it once`() = runBlocking {
        val unlinker = unlinker()
        deviceId = "dev-1"
        listOf(async { unlinker.unlink() }, async { unlinker.unlink() }).awaitAll()
        unlinker.unlink()
        assertEquals(1, cleared)
    }

    @Test
    fun `an unlink left over from the last run is finished without a device id`() = runBlocking {
        unlinker().unlink()
        assertEquals(1, cleared)
    }

    @Test
    fun `removed and paired again asks for a new PIN`() = runBlocking {
        deviceId = "dev-1"
        assertTrue(pin.set("4829", "dev-1"))
        unlinker().unlink()
        assertFalse(pending)
        assertFalse(pin.verify("4829"))
        assertEquals(ParentPinStatus.CONFIRMED_ABSENT, pin.resolveStatus("dev-2", setupCompletedOnce = false))
    }

    @Test
    fun `the PIN goes last, and an interrupted removal is finished at the next start`() = runBlocking {
        deviceId = "dev-1"
        assertTrue(pin.set("4829", "dev-1"))
        adminActive = true
        unlinker().unlink()
        assertTrue("the mark stays", pending)
        assertTrue("and so does the PIN while the admin is on", pin.verify("4829"))

        adminActive = false
        unlinker().unlink()
        assertFalse(pending)
        assertFalse(pin.verify("4829"))
    }

    @Test
    fun `a zero-step abort neither marks nor announces unlink, and a retry completes`() = runBlocking {
        val announcements = mutableListOf<String>()
        val receiver = object : BroadcastReceiver() {
            override fun onReceive(context: Context?, intent: Intent?) {
                if (intent?.action == DeviceUnlinker.ACTION_UNLINKED) announcements += intent.action!!
            }
        }
        ContextCompat.registerReceiver(
            context,
            receiver,
            IntentFilter(DeviceUnlinker.ACTION_UNLINKED),
            ContextCompat.RECEIVER_NOT_EXPORTED,
        )
        try {
            val unlinker = unlinker()
            deviceId = "dev-1"
            failPendingWrites = 1
            unlinker.unlink()
            assertFalse("an aborted attempt is not complete", unlinker.unlinked)
            assertEquals("no removal step ran", 0, cleared)
            assertEquals("the pairing stays", "dev-1", deviceId)
            assertTrue("no announcement follows zero steps", announcements.isEmpty())

            unlinker.unlink()
            assertTrue(unlinker.unlinked)
            assertNull(deviceId)
            assertEquals(1, cleared)
            shadowOf(Looper.getMainLooper()).idle()
            assertEquals(1, announcements.size)

            val noId = unlinker()
            deviceId = null
            cleared = 0
            failPendingWrites = 1
            noId.unlink()
            assertFalse("a no-ID abort is not complete either", noId.unlinked)
            assertEquals("no no-ID removal step ran", 0, cleared)
            shadowOf(Looper.getMainLooper()).idle()
            assertEquals("a no-ID abort adds no announcement", 1, announcements.size)

            noId.unlink()
            assertTrue(noId.unlinked)
            assertEquals(1, cleared)
            shadowOf(Looper.getMainLooper()).idle()
            assertEquals(2, announcements.size)
        } finally {
            context.unregisterReceiver(receiver)
        }
    }

    @Test
    fun `only the confirmed removal deletes the PIN`() {
        val poller = source("commands/CommandPoller.kt")
        assertTrue(poller.indexOf("unlinkPolicy.onDeviceRevoked(") in 0 until poller.indexOf("unlinker.unlink()"))
        val clearPairing = source("data/AgentSettings.kt").substringAfter("suspend fun clearPairing()").substringBefore("fun baseUrlSync")
        assertFalse("Pair again keeps the PIN", Regex("KEY_PARENT_PIN|ParentPinStore\\(|parent_pin_hash").containsMatchIn(clearPairing))
    }

    @Test
    fun `one late answer never removes the new pairing`() {
        val stored = mutableListOf<Long?>()
        val policy = UnlinkPolicy(confirmAfterMs = 60_000L, nowMs = 0L, persist = { stored.add(it) })
        assertFalse(policy.onDeviceRevoked(1_000L))
        assertTrue(policy.onDeviceRevoked(61_000L))
        policy.onUnlinkFinished()
        assertFalse(policy.isUnlinked())
        assertNull(stored.last())

        assertFalse("an answer to the old pairing arrives late", policy.onDeviceRevoked(62_000L))
        policy.onLinked()
        assertNull("the new pairing answers well", policy.pendingSinceMs())
        assertFalse(policy.onDeviceRevoked(200_000L))
        assertFalse(policy.onDeviceRevoked(230_000L))
        assertTrue("two answers a minute apart remove it", policy.onDeviceRevoked(260_000L))
    }

    @Test
    fun `an unfinished removal stays confirmed`() {
        val poller = source("commands/CommandPoller.kt")
        assertTrue(
            Regex("""unlinker\.unlink\(\)\s+if \(settings\.deviceId\(\)\.isNullOrBlank\(\)\) unlinkPolicy\.onUnlinkFinished\(\)""")
                .containsMatchIn(poller),
        )
    }

    private fun source(relative: String): String {
        var dir: java.io.File? = java.io.File(System.getProperty("user.dir")).absoluteFile
        while (dir != null) {
            for (root in listOf("src/main/java", "app/src/main/java")) {
                val file = java.io.File(dir, "$root/com/familyshield/agent/$relative")
                if (file.isFile) return file.readText()
            }
            dir = dir.parentFile
        }
        error("could not find $relative")
    }
}
