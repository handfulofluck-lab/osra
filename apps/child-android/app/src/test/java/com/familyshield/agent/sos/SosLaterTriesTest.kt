package com.familyshield.agent.sos

import android.app.AlarmManager
import android.app.Application
import android.content.Context
import android.content.SharedPreferences
import android.os.Looper
import android.os.SystemClock
import androidx.datastore.core.DataStore
import androidx.datastore.preferences.core.Preferences
import androidx.datastore.preferences.core.emptyPreferences
import androidx.work.Configuration
import androidx.work.WorkInfo
import androidx.work.WorkManager
import androidx.work.impl.WorkManagerImpl
import com.familyshield.agent.data.AgentSettings
import com.familyshield.agent.di.WorkerEntryPoint
import com.familyshield.agent.network.ApiService
import com.familyshield.agent.network.dto.AlertDto
import com.familyshield.agent.security.NoopSharedPreferences
import com.familyshield.agent.security.PinAttemptStorage
import com.familyshield.agent.security.PinAttemptStore
import com.familyshield.agent.security.SecureStore
import com.familyshield.agent.security.SecureStoreOpener
import dagger.hilt.internal.GeneratedComponent
import dagger.hilt.internal.GeneratedComponentManager
import java.lang.reflect.Proxy
import java.time.Duration
import java.util.concurrent.CopyOnWriteArrayList
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.runBlocking
import okhttp3.ResponseBody.Companion.toResponseBody
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.After
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config
import org.robolectric.shadows.ShadowAlarmManager.ScheduledAlarm

/** The real [SosRetryWorker] in the real WorkManager, with a server that answers 503 until it is told not to. */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34], application = SosLaterTriesTest.App::class)
class SosLaterTriesTest {

    /** What Hilt would hand to the worker. */
    class App : Application(), GeneratedComponentManager<Any> {
        lateinit var entry: Any
        override fun generatedComponent(): Any = entry
    }

    private interface Entry : GeneratedComponent, WorkerEntryPoint

    private val app: App get() = RuntimeEnvironment.getApplication() as App
    private val alarms: List<ScheduledAlarm>
        get() = shadowOf(app.getSystemService(AlarmManager::class.java)).scheduledAlarms
    private fun aheadMs() = alarms.single().triggerAtTime - SystemClock.elapsedRealtime()

    private val tries = CopyOnWriteArrayList<String>()
    @Volatile private var serverIsUp = false

    private val saved = MutableStateFlow(emptyPreferences())
    private val disk = object : DataStore<Preferences> {
        override val data = saved
        override suspend fun updateData(transform: suspend (Preferences) -> Preferences): Preferences =
            transform(saved.value).also { saved.value = it }
    }

    @Before
    fun appStarts() {
        val settings = AgentSettings(
            context = app,
            secure = SecureStore {
                SecureStoreOpener<SharedPreferences>(
                    openEncrypted = { app.getSharedPreferences("sos_secure", Context.MODE_PRIVATE) },
                    openPlain = { app.getSharedPreferences("sos_plain", Context.MODE_PRIVATE) },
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
        runBlocking { assertTrue(settings.savePairing("https://example.test", "jwt", "device", "child", "hmac")) }
        val api = fake(ApiService::class.java) { name, args ->
            check(name == "postInternalAlert")
            tries += (args[0] as AlertDto).dedupeKey!!
            if (!serverIsUp) throw retrofit2.HttpException(retrofit2.Response.error<Any>(503, "".toResponseBody(null)))
            Unit
        }
        app.entry = fake(Entry::class.java) { name, _ ->
            when (name) {
                "agentSettings" -> settings
                "apiService" -> api
                else -> error(name)
            }
        }
        // A fresh WorkManager for each test: the ordinary start allows one per process.
        val here = Configuration.Builder()
            .setDefaultProcessName(Application.getProcessName())
            .setClock { STARTED_AT_MS + SystemClock.uptimeMillis() } // The time that the test lets pass.
            .build()
        WorkManagerImpl.setDelegate(WorkManagerImpl(app, here))
        SosReconnect.attach(app)
    }

    @After
    fun appEnds() = WorkManagerImpl.setDelegate(null)

    private fun <T> fake(type: Class<T>, answer: (String, Array<Any?>) -> Any?): T =
        type.cast(Proxy.newProxyInstance(type.classLoader, arrayOf(type)) { _, method, args ->
            answer(method.name, args ?: emptyArray())
        })!!

    private fun press(key: String) = SosAlertCodec.Queued(
        AlertDto(
            childId = "child", deviceId = "device", severity = "critical", category = "sos",
            title = "SOS", body = "SOS", metadata = emptyMap(), dedupeKey = key,
        ),
        tappedAtMs = System.currentTimeMillis(),
        retryIndex = 0,
    ).also { SosPendingStore.save(app, it) }

    /** WorkManager and the worker use their own threads. */
    private fun until(what: String, met: () -> Boolean) {
        repeat(500) {
            shadowOf(Looper.getMainLooper()).idle()
            if (met()) return
            Thread.sleep(10)
        }
        error("not within 5 s: $what; tries=$tries alarms=${alarms.map { it.triggerAtTime - SystemClock.elapsedRealtime() }}")
    }

    private fun waitingJobs(key: String) = WorkManager.getInstance(app).getWorkInfosByTag(SosRetryWorker.tagFor(key)).get()
        .count { it.state == WorkInfo.State.ENQUEUED }

    private fun waitingOrRunning(key: String) =
        WorkManager.getInstance(app).getWorkInfosByTag(SosRetryWorker.tagFor(key)).get().count { !it.state.isFinished }

    private fun retryIndex(key: String) = SosPendingStore.pending(app).single { it.alert.dedupeKey == key }.retryIndex

    @Test
    fun `after a restart of the phone a waiting SOS has its job and its alarm again`() = runBlocking {
        val sos = press("a")
        assertTrue(alarms.isEmpty())
        SosRetryWorker.requeue(app, sos)
        assertEquals(1, waitingJobs("a"))
        assertEquals(9_500L, aheadMs())
    }

    @Test
    fun `a timed try that fails moves the alarm, the one that arrives ends it`() = runBlocking {
        SosRetryWorker.requeue(app, press("a"))
        shadowOf(Looper.getMainLooper()).idleFor(Duration.ofMillis(10_100))
        until("the first try failed") { retryIndex("a") == 1 && waitingJobs("a") == 1 }
        assertEquals(listOf("a"), tries)
        assertTrue("${aheadMs()} ms ahead", aheadMs() in 9_000L..11_500L)

        serverIsUp = true
        shadowOf(Looper.getMainLooper()).idleFor(Duration.ofMillis(12_100))
        until("delivered") { SosPendingStore.pending(app).isEmpty() && alarms.isEmpty() }
        assertEquals(listOf("a", "a"), tries)
    }

    @Test
    fun `the timed job is late - the alarm's own try fails and the next one still comes`() = runBlocking {
        val first = press("a")
        val other = press("b")
        SosReconnect.armSecondWake("b")
        SosRetryWorker.enqueueReconnect(app, first)
        until("the alarm's try failed") { tries.size == 1 && alarms.size == 2 }
        assertEquals("the chain itself stands still", 0, retryIndex("a"))
        // The queue takes a second hand-over only once the first has ended, not already when its alarm is set.
        until("the alarm's try has ended") { waitingOrRunning("a") == 0 }

        serverIsUp = true
        SosRetryWorker.enqueueReconnect(app, first)
        until("delivered") { SosPendingStore.pending(app) == listOf(other) && alarms.size == 1 }
        assertEquals("b", shadowOf(alarms.single().operation).savedIntent.data?.schemeSpecificPart)
    }

    private companion object {
        val STARTED_AT_MS = System.currentTimeMillis()
    }
}
