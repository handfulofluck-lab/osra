package com.familyshield.agent.update

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.pm.PackageInstaller
import androidx.core.content.IntentCompat
import com.familyshield.agent.data.AgentSettings
import com.familyshield.agent.di.WorkerEntryPoint
import com.familyshield.agent.telemetry.UsageReporter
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
        val settings = Mockito.mock(AgentSettings::class.java)
        val reporter = Mockito.mock(UsageReporter::class.java)
        val entry = Mockito.mock(WorkerEntryPoint::class.java)
        Mockito.`when`(entry.agentSettings()).thenReturn(settings)
        Mockito.`when`(entry.usageReporter()).thenReturn(reporter)
        val receiver = Mockito.spy(FullUpdater.ResultReceiver(entry))
        Mockito.doReturn(pending).`when`(receiver).goAsync()
        Mockito.doNothing().`when`(receiver).rememberInstallConfirmation(
            Mockito.any(Context::class.java) ?: context,
            Mockito.eq(3L),
            Mockito.eq(7),
            Mockito.any(Intent::class.java) ?: confirmation,
        )
        Mockito.doNothing().`when`(receiver).cancelInstallConfirmation(
            Mockito.any(Context::class.java) ?: context,
            Mockito.eq(7),
        )
        Mockito.doReturn(confirmation).`when`(receiver).createInstallConfirmationIntent(
            Mockito.any(Context::class.java) ?: context,
            Mockito.any(Intent::class.java) ?: confirmation,
            Mockito.anyLong(),
            Mockito.anyInt(),
        )
        Mockito.doReturn(true).`when`(receiver).showInstallConfirmation(
            Mockito.any(Context::class.java) ?: context,
            Mockito.any(Intent::class.java) ?: confirmation,
        )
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
                Mockito.mockStatic(FullUpdateInstallActivity::class.java).use {
                    intentCompat.`when`<Intent> {
                        IntentCompat.getParcelableExtra(intent, Intent.EXTRA_INTENT, Intent::class.java)
                    }.thenReturn(confirmation)
                    receiver.onReceive(context, intent)
                }
            }
        }
        try {
            future.get(2, TimeUnit.SECONDS)
            assertTrue(FullUpdateState(context).updateReport()?.lastResult == "prompted")
            org.junit.Assert.assertFalse(
                "a pending callback is not proof that Android's confirmation became visible",
                FullUpdateState(context).wasConfirmationPrompted(7, 3L),
            )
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
