package com.familyshield.agent.receivers

import android.content.Context
import com.familyshield.agent.data.AgentSettings
import com.familyshield.agent.network.ApiService
import com.familyshield.agent.update.FakePreferences
import com.familyshield.agent.update.FullUpdateState
import com.familyshield.agent.update.UpdateRecordResult
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Test
import org.mockito.Mockito

class FullPackageReplacedReceiverTest {

    @Test
    fun `unpaired broadcast adds no installed commit or alert`() = runBlocking {
        val preferences = FakePreferences()
        val context = Mockito.mock(Context::class.java)
        Mockito.`when`(context.getSharedPreferences("full_update_state", Context.MODE_PRIVATE)).thenReturn(preferences)
        val settings = Mockito.mock(AgentSettings::class.java)
        val api = Mockito.mock(ApiService::class.java)
        assertEquals(UpdateRecordResult.WRITTEN, FullUpdateState(context).recordCheckResult("test", 1_000L, "installed"))
        Mockito.`when`(settings.isManagedToStartNew()).thenAnswer {
            assertEquals("the shared alert gate must run before any new tuple commit", 1, preferences.commitCount)
            false
        }

        // Mutant: record installed after the shared receiver refuses an unpaired broadcast.
        ExposedReceiver().callAlert(context, api, settings)

        Mockito.verify(settings).isManagedToStartNew()
        Mockito.verifyNoInteractions(api)
        assertEquals(1, preferences.commitCount)
    }

    @Test
    fun `broadcast without genuine package replacement adds no installed commit or alert`() = runBlocking {
        val preferences = FakePreferences()
        val context = Mockito.mock(Context::class.java)
        Mockito.`when`(context.getSharedPreferences("full_update_state", Context.MODE_PRIVATE)).thenReturn(preferences)
        val settings = Mockito.mock(AgentSettings::class.java)
        val api = Mockito.mock(ApiService::class.java)
        assertEquals(UpdateRecordResult.WRITTEN, FullUpdateState(context).recordCheckResult("test", 1_000L, "installed"))
        Mockito.`when`(settings.isManagedToStartNew()).thenReturn(true)

        // Mutant: let the subclass bypass genuineSelfReplace after super.alert returns.
        ExposedReceiver().callAlert(context, api, settings)

        Mockito.verify(settings).isManagedToStartNew()
        Mockito.verifyNoInteractions(api)
        assertEquals(1, preferences.commitCount)
    }

    private class ExposedReceiver : FullPackageReplacedReceiver() {
        suspend fun callAlert(context: Context, api: ApiService, settings: AgentSettings) = alert(context, api, settings)
    }
}
