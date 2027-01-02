package com.familyshield.agent.network

import com.familyshield.agent.network.dto.AlertDto
import com.familyshield.agent.network.dto.BlocklistPackDto
import com.familyshield.agent.network.dto.CommandAckDto
import com.familyshield.agent.network.dto.DeviceCommandDto
import com.familyshield.agent.network.dto.InstalledAppsDto
import com.familyshield.agent.network.dto.LocationPingBatchDto
import com.familyshield.agent.network.dto.ProtectionRemovedDto
import com.familyshield.agent.network.dto.PushTokenDto
import com.familyshield.agent.network.dto.RuleSetDto
import com.familyshield.agent.network.dto.SearchEventDto
import com.familyshield.agent.network.dto.SuggestiveSiteVisitDto
import com.familyshield.agent.network.dto.SocialContextUploadDto
import com.familyshield.agent.network.dto.SocialContextUploadResultDto
import com.familyshield.agent.network.dto.SocialScanBatchDto
import com.familyshield.agent.network.dto.SocialScanBatchResultDto
import com.familyshield.agent.network.dto.SocialScanDto
import com.familyshield.agent.network.dto.TelemetryDto
import com.familyshield.agent.network.dto.ActivityEventBatchDto
import retrofit2.Response
import retrofit2.http.Body
import retrofit2.http.GET
import retrofit2.http.Header
import retrofit2.http.POST
import retrofit2.http.Path
import retrofit2.http.Query

/** Retrofit API surface used by the child agent. */
interface ApiService {

    /** Fetches the child's current rule set. */
    @GET("v1/rules/{childId}")
    suspend fun getRules(@Path("childId") childId: String): RuleSetDto

    /** Creates an alert; HMAC-signed by SignatureInterceptor. */
    @POST("v1/alerts/internal")
    suspend fun postInternalAlert(@Body alert: AlertDto, @Header(SERVICE_VERSION_HEADER) planVersion: Int? = null)

    /** Uploads a batch of location pings (device-authenticated). */
    @POST("v1/location/ping")
    suspend fun postLocationPings(@Body batch: LocationPingBatchDto, @Header(SERVICE_VERSION_HEADER) planVersion: Int? = null)

    /** Uploads an aggregated usage delta for a device. */
    @POST("v1/devices/{id}/telemetry")
    suspend fun postTelemetry(
        @Path("id") deviceId: String,
        @Body telemetry: TelemetryDto,
        @Header(SERVICE_VERSION_HEADER) planVersion: Int? = null,
    )

    @POST("v1/devices/{id}/suggestive-site-visit")
    suspend fun postSuggestiveSiteVisit(@Path("id") deviceId: String, @Body visit: SuggestiveSiteVisitDto)

    /**
     * Roadmap 3.4: replaces this device's installed-launchable-app inventory. Device JWT, self-scoped
     * by the server (`requireOwnDevice`); a replace, not a merge, so uninstalled apps disappear.
     */
    @POST("v1/devices/{id}/apps")
    suspend fun postInstalledApps(@Path("id") deviceId: String, @Body body: InstalledAppsDto)

    /**
     * Publishes this device's FCM registration token (#319).
     *
     * The decided contract (Claude, #319, 2026-10-23; server half in PR #320): the **existing**
     * `POST /v1/devices/:id/push-token`, device-only, body `{ "token": string }` (20–4096 characters),
     * response `204`. The route writes only the caller's own `Device.pushToken`; a device JWT naming
     * another device is refused. Pinned by `PushTokenRouteTest` — do not repoint this annotation at
     * another path without a new decision, and do not rename the body field: `PushTokenSchema`
     * (`services/api/src/routes/devices.ts`) reads `token`, so any other name is a `400` on every
     * upload.
     */
    @POST("v1/devices/{id}/push-token")
    suspend fun postPushToken(@Path("id") deviceId: String, @Body body: PushTokenDto)

    /**
     * Reports a PIN-authorized protection removal (`POST /v1/devices/:id/protection-removed`, #1419).
     *
     * Device-authenticated via [DeviceAuthInterceptor] (same auth as [postTelemetry] / [postPushToken]);
     * server contract in PR #1422 expects `{ "reason": "parent_pin", "at": <ISO-8601 UTC> }` and
     * answers `204`.
     */
    @POST("v1/devices/{id}/protection-removed")
    suspend fun postProtectionRemoved(
        @Path("id") deviceId: String,
        @Body body: ProtectionRemovedDto,
    )

    /**
     * Drains pending parent commands (FCM-free polling fallback, §14.2).
     *
     * Issue #231: `ack=1` declares this agent ack-capable, which is what makes the server re-offer a
     * `delivered`-but-unacked row after 120 s (up to three attempts). Without it, a command whose
     * ack was lost — `locate_now` with a failed upload deliberately sends none — would stay
     * `delivered` forever, which is the defect #231 exists to remove.
     */
    @GET("v1/devices/{id}/commands")
    suspend fun getCommands(
        @Path("id") deviceId: String,
        @Query("ack") ackCapable: Int = ACK_CAPABLE,
    ): List<DeviceCommandDto>

    /**
     * The same poll as [getCommands], with the response headers kept: roadmap 5.8 (#353). The server
     * says how long to wait before the next poll in `X-Poll-After` (see
     * [com.familyshield.agent.services.IdleCadence]), and only the foreground service's loop reads
     * it. A non-2xx answer is not thrown by Retrofit for a `Response` return type, so the caller
     * throws `HttpException` itself and the 428 consent path stays the same.
     */
    @GET("v1/devices/{id}/commands")
    suspend fun getCommandsWithCadence(
        @Path("id") deviceId: String,
        @Query("ack") ackCapable: Int = ACK_CAPABLE,
        @Query("release") runsReleaseCommands: Int = RUNS_RELEASE_COMMANDS,
    ): Response<List<DeviceCommandDto>>

    /**
     * Reports the outcome of one delivered command (Phase 2b). Issue #132: a `locate_now` the agent
     * refuses for a missing grant must reach the parent's `/commands/history` as `failed`, not stay
     * `delivered` forever or vanish.
     */
    @POST("v1/devices/{id}/commands/{commandId}/ack")
    suspend fun ackCommand(
        @Path("id") deviceId: String,
        @Path("commandId") commandId: String,
        @Body body: CommandAckDto,
    )

    /** Fetches the default blocklist pack (device JWT or parent, Feature #1). */
    @GET("v1/blocklists")
    suspend fun getBlocklists(): BlocklistPackDto

    /** Scans one redacted social/chat capture (Feature #2/#17); server raises alerts on flags. */
    @POST("v1/social/scan")
    suspend fun postSocialScan(@Body scan: SocialScanDto)

    /** #490: scans a whole flush in one request; each item is answered on its own, in order. */
    @POST("v1/social/scan")
    suspend fun postSocialScanBatch(
        @Body batch: SocialScanBatchDto,
        @Header(SERVICE_VERSION_HEADER) planVersion: Int? = null,
    ): SocialScanBatchResultDto

    /** #1305 item 7 (ADR-0051): uploads receipt-authorized 3-before / 3-after context (HMAC-signed). */
    @POST("v1/social/context")
    suspend fun postSocialContext(
        @Body body: SocialContextUploadDto,
        @Header(SERVICE_VERSION_HEADER) planVersion: Int? = null,
    ): SocialContextUploadResultDto

    /** Uploads a batch of call/SMS (Feature #6) or app_usage live-activity (Feature #29) events (device JWT). */
    @POST("v1/devices/{id}/activity")
    suspend fun postActivityEvents(
        @Path("id") deviceId: String,
        @Body batch: ActivityEventBatchDto,
        @Header(SERVICE_VERSION_HEADER) planVersion: Int? = null,
    )

    /**
     * #1305 item 4: one search the child made (YouTube app field or a YouTube results address). HMAC-signed by
     * SignatureInterceptor; the server scores it, stores it as `search:<engine>` and alerts on a concerning one.
     */
    @POST("v1/content/search-event")
    suspend fun postSearchEvent(
        @Body event: SearchEventDto,
        @Header(SERVICE_VERSION_HEADER) planVersion: Int? = null,
    ): retrofit2.Response<okhttp3.ResponseBody>
}

/**
 * ADR-0099: the highest plan number the phone had heard with "running" when it collected what the request carries, never the
 * one it knows when it sends. The server then still takes it after a payment pause began. SOS, ringing and removal send none.
 */
const val SERVICE_VERSION_HEADER = "X-OSRA-Service-Version"

/** `ack=1` on the command poll: this build acks every command it is given (issue #231). */
private const val ACK_CAPABLE = 1

/** `release=1` on the command poll: this build runs the safe commands inside a 428 (ADR-0008, amendment 2026-12-24). */
private const val RUNS_RELEASE_COMMANDS = 1
