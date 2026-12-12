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
    fun `shared alert gate precedes installed state and duplicate state does not upload`() = runBlocking {
        val preferences = FakePreferences()
        val context = Mockito.mock(Context::class.java)
        Mockito.`when`(context.getSharedPreferences("full_update_state", Context.MODE_PRIVATE)).thenReturn(preferences)
        val settings = Mockito.mock(AgentSettings::class.java)
        val api = Mockito.mock(ApiService::class.java)
        assertEquals(UpdateRecordResult.WRITTEN, FullUpdateState(context).recordCheckResult("test", 1_000L, "installed"))
        Mockito.`when`(settings.isPaired()).thenAnswer {
            assertEquals("the shared alert gate must run before the new tuple commits", 1, preferences.commitCount)
            false
        }

        ExposedReceiver().callAlert(context, api, settings)

        Mockito.verify(settings).isPaired()
        Mockito.verifyNoInteractions(api)
        assertEquals(2, preferences.commitCount)
        assertEquals("installed", FullUpdateState(context).updateReport()?.lastResult)
    }

    private class ExposedReceiver : FullPackageReplacedReceiver() {
        suspend fun callAlert(context: Context, api: ApiService, settings: AgentSettings) = alert(context, api, settings)
    }
}
