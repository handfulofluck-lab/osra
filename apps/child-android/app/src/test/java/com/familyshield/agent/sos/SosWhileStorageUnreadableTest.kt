package com.familyshield.agent.sos

import android.app.Application
import android.content.Context
import android.content.SharedPreferences
import androidx.datastore.core.DataStore
import androidx.datastore.preferences.core.Preferences
import androidx.datastore.preferences.core.emptyPreferences
import com.familyshield.agent.data.AgentSettings
import com.familyshield.agent.network.dto.AlertDto
import com.familyshield.agent.security.NoopSharedPreferences
import com.familyshield.agent.security.PinAttemptStorage
import com.familyshield.agent.security.PinAttemptStore
import com.familyshield.agent.security.SecureStore
import com.familyshield.agent.security.SecureStoreOpener
import com.familyshield.agent.sos.SosDeliveryProgress.Status
import java.io.IOException
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.flow
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.annotation.Config

/** An SOS while the phone cannot read its own storage for a moment, with the real settings and the real page delivery. */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34], application = Application::class)
class SosWhileStorageUnreadableTest {

    private val context: Context get() = RuntimeEnvironment.getApplication()
    private var secureBroken = false
    private var settingsBroken = false

    private val saved = MutableStateFlow(emptyPreferences())
    private val disk = object : DataStore<Preferences> {
        override val data = flow {
            if (settingsBroken) throw IOException("settings")
            emit(saved.value)
        }
        override suspend fun updateData(transform: suspend (Preferences) -> Preferences): Preferences =
            transform(saved.value).also { saved.value = it }
    }

    /** One start of the app on the same phone. */
    private fun appStart() = AgentSettings(
        context = context,
        secure = SecureStore {
            SecureStoreOpener<SharedPreferences>(
                openEncrypted = { check(!secureBroken); context.getSharedPreferences("sos_secure", Context.MODE_PRIVATE) },
                openPlain = { context.getSharedPreferences("sos_plain", Context.MODE_PRIVATE) },
                empty = { NoopSharedPreferences() },
                deleteFile = {},
                entries = { emptyMap() },
                contains = { store, key -> store.contains(key) },
                putAll = { _, _ -> },
                preservePrimaryOnFailure = { true },
            )
        },
        pinAttempts = PinAttemptStore(object : PinAttemptStorage {
            override fun get(key: String): String? = null
            override fun put(key: String, value: String?) = Unit
        }),
        store = disk,
        markUpgradeMigrated = {},
        testAfterClearHook = {},
        testAfterSaveHook = {},
    )

    private var settings = appStart()

    private suspend fun pair(id: String) =
        assertTrue(settings.savePairing("https://example.test", "jwt-$id", id, "child-$id", "hmac-$id"))

    private val queue = mutableMapOf<String, AlertDto>()
    private val sent = mutableListOf<String>()
    private var enqueues = 0
    private var server: () -> Unit = {}
    private val progress = SosDeliveryProgress()

    private val page = SosDelivery(
        pairing = { SosPairingPolicy.step(settings, it.deviceId, it.childId) },
        post = { server(); sent += it.dedupeKey!! },
        enqueue = { alert, tappedAtMs, delivery ->
            enqueues++
            queue[alert.dedupeKey!!] = alert
            SosReconnect.track(context, SosAlertCodec.Queued(alert, tappedAtMs, retryIndex = 0), delivery)
            true
        },
        finish = { alert, delivered -> queue.remove(alert.dedupeKey); SosReconnect.finish(alert.dedupeKey, delivered) },
        wait = {},
    )

    /** One run of the queue, with the question [SosRetryWorker] asks. */
    private suspend fun queueRuns() {
        for (alert in queue.values.toList()) {
            when (SosPairingPolicy.step(settings, alert.deviceId, alert.childId)) {
                SosPairingStep.SEND -> { sent += alert.dedupeKey!!; queue.remove(alert.dedupeKey) }
                SosPairingStep.HOLD, SosPairingStep.RECONNECT -> Unit
                SosPairingStep.STOP -> queue.remove(alert.dedupeKey)
            }
        }
    }

    private fun sos(id: String) = AlertDto(
        childId = "child-$id", deviceId = id, severity = "critical", category = "sos",
        title = "SOS", body = "SOS", metadata = emptyMap(), dedupeKey = "sos-$id",
    )

    @Test
    fun `storage unreadable at the tap - one SOS is queued and sent once after the storage is back`() = runBlocking {
        pair("dev-A")
        secureBroken = true
        settings = appStart()

        page.deliver(sos("dev-A"), 0L, progress)
        assertEquals(1, enqueues)
        assertEquals("nothing is sent without the keys", emptyList<String>(), sent)
        assertEquals("the page says it is waiting, not that it failed", Status.QUEUED, progress.status.value)

        queueRuns()
        assertEquals(setOf("sos-dev-A"), queue.keys)

        secureBroken = false
        queueRuns()
        queueRuns()
        assertEquals(listOf("sos-dev-A"), sent)
        assertTrue(queue.isEmpty())
    }

    @Test
    fun `storage unreadable between two tries - the queue stays`() = runBlocking {
        for (which in listOf("keys", "settings")) {
            queue.clear(); sent.clear(); secureBroken = false; settingsBroken = false; saved.value = emptyPreferences()
            context.getSharedPreferences("sos_secure", Context.MODE_PRIVATE).edit().clear().commit()
            settings = appStart()
            pair("dev-A")
            server = {
                if (which == "keys") { secureBroken = true; settings = appStart() } else settingsBroken = true
                throw IOException("no network")
            }
            page.deliver(sos("dev-A"), 0L, SosDeliveryProgress())
            assertEquals(which, setOf("sos-dev-A"), queue.keys)
            queueRuns()
            assertEquals(which, setOf("sos-dev-A"), queue.keys)

            secureBroken = false
            settingsBroken = false
            queueRuns()
            assertEquals(which, listOf("sos-dev-A"), sent)
        }
    }

    @Test
    fun `removed or paired to another child between two tries - the SOS ends`() = runBlocking {
        for (next in listOf(null, "dev-B")) {
            pair("dev-A")
            val delivery = SosDeliveryProgress()
            server = {
                runBlocking { settings.clearPairing(); next?.let { pair(it) } }
                throw IOException("no network")
            }
            page.deliver(sos("dev-A"), 0L, delivery)
            assertTrue("next: $next", queue.isEmpty())
            assertTrue("next: $next", sent.isEmpty())
            assertEquals("next: $next", Status.FAILED, delivery.status.value)
            settings.clearPairing()
        }
    }

    @Test
    fun `the phone has to be connected again between two tries - the page says failed and the queue stays`() = runBlocking {
        pair("dev-A")
        server = {
            context.getSharedPreferences("sos_secure", Context.MODE_PRIVATE).edit().clear().commit()
            settings = appStart()
            throw IOException("no network")
        }
        page.deliver(sos("dev-A"), 0L, progress)
        assertEquals(setOf("sos-dev-A"), queue.keys)
        queueRuns()
        assertEquals(setOf("sos-dev-A"), queue.keys)
        assertEquals("the child must not wait for it", Status.FAILED, progress.status.value)
        assertTrue(sent.isEmpty())
    }

    @Test
    fun `settings unreadable at the tap - the ids read last are used and the SOS is queued`() = runBlocking {
        pair("dev-A")
        settingsBroken = true
        assertEquals("dev-A" to "child-dev-A", settings.idsForSos())
        page.deliver(sos("dev-A"), 0L, progress)
        assertEquals(setOf("sos-dev-A"), queue.keys)

        settingsBroken = false
        settings.clearPairing()
        settingsBroken = true
        assertEquals("nothing is remembered after a removal", null to null, settings.idsForSos())
    }

    @Test
    fun `a healthy phone sends at once and leaves nothing in the queue`() = runBlocking {
        pair("dev-A")
        page.deliver(sos("dev-A"), 0L, progress)
        assertEquals(listOf("sos-dev-A"), sent)
        assertTrue(queue.isEmpty())
        assertEquals(Status.DELIVERED, progress.status.value)
    }

    @Test
    fun `without a pairing nothing is queued, and after pairing a new try is made`() = runBlocking {
        page.deliver(sos("dev-A"), 0L, progress)
        assertEquals(0, enqueues)
        assertEquals(Status.FAILED, progress.status.value)

        pair("dev-A")
        assertTrue("Try again starts a new try", progress.retry())
        page.deliver(sos("dev-A"), 0L, progress)
        assertEquals(listOf("sos-dev-A"), sent)
        assertEquals(Status.DELIVERED, progress.status.value)
    }
}
