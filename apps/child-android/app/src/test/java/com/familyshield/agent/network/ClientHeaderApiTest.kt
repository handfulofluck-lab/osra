package com.familyshield.agent.network

import com.familyshield.agent.BuildConfig
import com.familyshield.agent.data.AgentSettings
import com.familyshield.agent.di.NetworkModule
import com.familyshield.agent.network.dto.ActivityEventBatchDto
import com.familyshield.agent.network.dto.AlertDto
import com.familyshield.agent.network.dto.CommandAckDto
import com.familyshield.agent.network.dto.InstalledAppsDto
import com.familyshield.agent.network.dto.LocationPingBatchDto
import com.familyshield.agent.network.dto.ProtectionRemovedDto
import com.familyshield.agent.network.dto.PushTokenDto
import com.familyshield.agent.network.dto.SearchEventDto
import com.familyshield.agent.network.dto.SocialContextUploadDto
import com.familyshield.agent.network.dto.SocialScanBatchDto
import com.familyshield.agent.network.dto.SocialScanDto
import com.familyshield.agent.network.dto.SuggestiveSiteVisitDto
import com.familyshield.agent.network.dto.TelemetryDto
import java.util.concurrent.TimeUnit
import kotlinx.coroutines.runBlocking
import okhttp3.mockwebserver.MockResponse
import okhttp3.mockwebserver.MockWebServer
import org.junit.Assert.assertEquals
import org.junit.Test
import org.mockito.Mockito

class ClientHeaderApiTest {

    @Test
    fun `every declared ApiService method carries the build header`() = runBlocking {
        val server = MockWebServer()
        server.start()
        try {
            val settings = Mockito.mock(AgentSettings::class.java)
            Mockito.`when`(settings.baseUrlSync()).thenReturn(server.url("/").toString())
            Mockito.`when`(settings.deviceTokenSync()).thenReturn("synthetic-device")
            Mockito.`when`(settings.hmacSecretSync()).thenReturn("synthetic-only-hmac")
            val api = NetworkModule.provideRetrofit(
                NetworkModule.provideOkHttpClient(settings),
                NetworkModule.provideMoshi(),
            ).create(ApiService::class.java)
            val calls = linkedMapOf<String, suspend () -> Any?>(
                "getRules" to { api.getRules("child") },
                "postInternalAlert" to {
                    api.postInternalAlert(
                        AlertDto(
                            childId = "child",
                            deviceId = "device",
                            severity = "info",
                            category = "tamper",
                            title = "synthetic",
                            body = "synthetic",
                        ),
                    )
                },
                "postLocationPings" to { api.postLocationPings(LocationPingBatchDto(emptyList())) },
                "postSuggestiveSiteVisit" to {
                    api.postSuggestiveSiteVisit("device", SuggestiveSiteVisitDto(domain = "example.com"))
                },
                "postTelemetry" to {
                    api.postTelemetry(
                        "device",
                        TelemetryDto(appUsage = emptyList(), totalMinutes = 0, unlockCount = 0, locationGrant = "none"),
                    )
                },
                "postInstalledApps" to { api.postInstalledApps("device", InstalledAppsDto(version = 1, apps = emptyList())) },
                "postPushToken" to { api.postPushToken("device", PushTokenDto("x".repeat(20))) },
                "postProtectionRemoved" to {
                    api.postProtectionRemoved("device", ProtectionRemovedDto(reason = "parent_pin", at = "2026-12-12T00:00:00Z"))
                },
                "getCommands" to { api.getCommands("device") },
                "getCommandsWithCadence" to { api.getCommandsWithCadence("device") },
                "ackCommand" to { api.ackCommand("device", "command", CommandAckDto(status = "ok")) },
                "getBlocklists" to { api.getBlocklists() },
                "postSocialScan" to {
                    api.postSocialScan(SocialScanDto(childId = "child", deviceId = "device", app = "whatsapp", text = "synthetic"))
                },
                "postSocialScanBatch" to { api.postSocialScanBatch(SocialScanBatchDto(deviceId = "device", items = emptyList())) },
                "postSocialContext" to { api.postSocialContext(SocialContextUploadDto(deviceId = "device", receipt = "synthetic")) },
                "postActivityEvents" to { api.postActivityEvents("device", ActivityEventBatchDto(events = emptyList())) },
                "postSearchEvent" to {
                    api.postSearchEvent(SearchEventDto(childId = "child", deviceId = "device", engine = "youtube", query = "synthetic"))
                },
            )
            assertEquals(
                "the test enumerates the whole interface",
                ApiService::class.java.declaredMethods.map { it.name }.toSet(),
                calls.keys,
            )
            val expected = ClientHeader.value(
                ClientHeader.wireVersionName(BuildConfig.VERSION_NAME),
                BuildConfig.VERSION_CODE,
                if (BuildConfig.CAPTURE_CALL_SMS) ClientHeader.FLAVOUR_FULL else ClientHeader.FLAVOUR_PLAY,
            )
            for ((name, call) in calls) {
                server.enqueue(MockResponse().setResponseCode(500))
                try {
                    call()
                } catch (_: Exception) {
                    // The request, not the fixture response, is under test.
                }
                val request = server.takeRequest(2, TimeUnit.SECONDS)
                    ?: throw AssertionError("$name did not send a request")
                assertEquals(name, expected, request.getHeader(ClientHeader.NAME))
            }
        } finally {
            server.shutdown()
        }
    }
}
