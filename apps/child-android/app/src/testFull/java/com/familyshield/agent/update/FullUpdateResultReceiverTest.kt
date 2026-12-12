package com.familyshield.agent.update

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.pm.PackageInstaller
import androidx.core.content.IntentCompat
import com.familyshield.agent.data.AgentSettings
import com.familyshield.agent.di.WorkerEntryPoint
import com.familyshield.agent.telemetry.UsageReporter
import dagger.hilt.android.EntryPointAccessors
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertTrue
import org.junit.Test
import org.mockito.Mockito

class FullUpdateResultReceiverTest {

    @Test
    fun `confirmation notice does not wait for capability upload`() {
        val context = Mockito.mock(Context::class.java)
        val preferences = FakePreferences()
        Mockito.`when`(context.getSharedPreferences("full_update_state", Context.MODE_PRIVATE)).thenReturn(preferences)
        FullUpdateState(context).recordCheckResult("test", 1_000L, "downloaded")
        val intent = Mockito.mock(Intent::class.java)
        Mockito.`when`(intent.action).thenReturn("com.osratech.child.full.UPDATE_SESSION_RESULT")
        Mockito.`when`(intent.getIntExtra(PackageInstaller.EXTRA_STATUS, PackageInstaller.STATUS_FAILURE))
            .thenReturn(PackageInstaller.STATUS_PENDING_USER_ACTION)
        Mockito.`when`(intent.getIntExtra(PackageInstaller.EXTRA_SESSION_ID, -1)).thenReturn(7)
        Mockito.`when`(intent.getLongExtra(FullUpdater.EXTRA_TARGET_VERSION, 0L)).thenReturn(3L)
        val confirmation = Mockito.mock(Intent::class.java)
        val pending = Mockito.mock(BroadcastReceiver.PendingResult::class.java)
        val receiver = Mockito.spy(FullUpdater.ResultReceiver())
        Mockito.doReturn(pending).`when`(receiver).goAsync()
        Mockito.doNothing().`when`(receiver).showInstallConfirmation(
            Mockito.any(Context::class.java) ?: context,
            Mockito.any(Intent::class.java) ?: confirmation,
        )
        val settings = Mockito.mock(AgentSettings::class.java)
        val reporter = Mockito.mock(UsageReporter::class.java)
        val entry = Mockito.mock(WorkerEntryPoint::class.java)
        Mockito.`when`(entry.agentSettings()).thenReturn(settings)
        Mockito.`when`(entry.usageReporter()).thenReturn(reporter)
        val response = CompletableDeferred<Unit>()
        runBlocking {
            Mockito.doAnswer {
                runBlocking { response.await() }
                null
            }.`when`(reporter).reportCapabilitiesIfChanged()
        }
        val executor = Executors.newSingleThreadExecutor()

        val future = executor.submit {
            Mockito.mockStatic(IntentCompat::class.java).use { intentCompat ->
                Mockito.mockStatic(EntryPointAccessors::class.java).use { entryPoints ->
                    intentCompat.`when`<Intent> {
                        IntentCompat.getParcelableExtra(intent, Intent.EXTRA_INTENT, Intent::class.java)
                    }.thenReturn(confirmation)
                    entryPoints.`when`<WorkerEntryPoint> {
                        EntryPointAccessors.fromApplication(context, WorkerEntryPoint::class.java)
                    }.thenReturn(entry)
                    try {
                        receiver.onReceive(context, intent)
                    } catch (error: Throwable) {
                        error.printStackTrace()
                        throw error
                    }
                }
            }
        }
        try {
            future.get(2, TimeUnit.SECONDS)
            assertTrue(FullUpdateState(context).updateReport()?.lastResult == "prompted")
            Mockito.verify(receiver).showInstallConfirmation(
                Mockito.any(Context::class.java) ?: context,
                Mockito.any(Intent::class.java) ?: confirmation,
            )
        } finally {
            response.complete(Unit)
            future.get(2, TimeUnit.SECONDS)
            executor.shutdownNow()
        }
        Mockito.verify(pending, Mockito.timeout(2_000)).finish()
    }
}
