package com.familyshield.agent.network.dto

/** Wire payloads for the OSRA backend (pure Kotlin / Moshi models). */

/** A single location sample; [timestamp] is an ISO-8601 instant. */
data class LocationPingDto(
    val lat: Double,
    val lng: Double,
    val accuracyM: Float,
    val timestamp: String,
    val consentPeriod: String? = null,
)

/** Batched location upload for POST /v1/location/ping. */
data class LocationPingBatchDto(
    val pings: List<LocationPingDto>,
    /** Whose pings these are: the server refuses them when the phone signs for another pairing meanwhile. */
    val childId: String? = null,
    val deviceId: String? = null,
)

/** One app's minutes in a telemetry delta; the contract the server reads (#830). */
data class AppUsageDto(
    val packageId: String,
    val minutes: Int,
)

/**
 * One child-local calendar slice of a telemetry upload (#1729).
 *
 * [windowId] is sealed before the first send and replayed verbatim on retries so a dropped HTTP
 * response never double-counts minutes even after wall-clock time moves on.
 */
data class UsageWindowDto(
    val windowId: String,
    val startedAt: String,
    val endedAt: String,
    val childLocalDate: String,
    val totalMinutes: Int,
    val appUsage: List<AppUsageDto>,
    val consentPeriod: String? = null,
)

/** Aggregated usage delta for POST /v1/devices/<id>/telemetry. */
data class TelemetryDto(
    /**
     * Per-app minutes for this window (#830). The server's `TelemetrySchema.appUsage` is the contract;
     * the old `perAppMinutes` map is no longer sent, and the server still accepts it from an agent
     * installed before this change for one release.
     */
    val appUsage: List<AppUsageDto>,
    val totalMinutes: Int,
    val unlockCount: Int,
    val batteryPct: Int? = null,
    /**
     * Issue #221 (D1): `background` | `while_in_use` | `none`, from
     * [com.familyshield.agent.telemetry.LocationGrantState]. Non-null and always sent: the server
     * uses it to fail a `locate_now` at once when no background fix is possible, instead of letting
     * it expire before WorkManager's 15-minute poll.
     */
    val locationGrant: String,
    /**
     * Issue #475: the rules version this agent has saved and applied, or null when it has never applied one
     * (a fresh install). Omitted rather than sent as 0, because null is "never reported" and the server
     * stores it as such.
     */
    val appliedRulesVersion: Int? = null,
    /**
     * ADR-0034 decision 1 + 2: the capability report, or absent when this build cannot name itself.
     *
     * The server validates it strictly and on its own, so a bad report costs the `capabilities` field and not
     * the telemetry beside it (A2). Absent means "no new report", which leaves the stored one alone — an old
     * agent must never erase what a newer one said.
     */
    val capabilities: Map<String, Any?>? = null,
    /**
     * Issue #867: the instant this device booted (ISO-8601, UTC), from
     * [com.familyshield.agent.telemetry.BootClock]. Sent on every upload rather than only on the first
     * one after a restart, because the server is the side that remembers the last value and decides what
     * counts as a new boot — a client-side "already sent" flag would be a second source of truth that a
     * `pm clear` desynchronises from the server's. Nullable only so the field can be absent from a build
     * that does not compute it yet.
     */
    val bootedAt: String? = null,
    /**
     * Issue #867 / #884 review: `Settings.Global.BOOT_COUNT`, from
     * [com.familyshield.agent.telemetry.BootClock.bootCountNow]. Sent beside [bootedAt] because the
     * instant is derived from a wall clock a child can move, while this counter ignores the clock: where the
     * server has one stored, a change in the count is the restart and the instant only dates it. Nullable
     * for the same reasons as [bootedAt] — an older build, or a device whose setting is absent.
     */
    val bootCount: Int? = null,
    /** #1729: child device's local calendar date (`YYYY-MM-DD`) at upload time (informational only). */
    val childLocalDate: String? = null,
    /** #1729: midnight-split usage windows; when non-empty, upgraded APIs ingest exclusively from this list. */
    val usageWindows: List<UsageWindowDto>? = null,
    /**
     * #442: false when app information is switched off on this phone, so an empty usage report is not read as "no
     * screen time". The server stores telemetry fields it does not know, so an older server accepts it.
     */
    val appInfoShared: Boolean? = null,
)

/**
 * Push-token registration for `POST /v1/devices/<id>/push-token` (#319; the decided contract,
 * device-only, server half in PR #320).
 *
 * The field is `token` because that is the name `PushTokenSchema`
 * (`services/api/src/routes/devices.ts`) reads, and the value is the FCM registration token
 * (20–4096 characters). It was briefly `pushToken` while the client pointed at a different route;
 * that is a `400` against this schema, which is why `PushTokenRouteTest` pins the serialised JSON.
 */
data class PushTokenDto(
    val token: String,
)

/**
 * #1419: device-authenticated notice for `POST /v1/devices/{id}/protection-removed` (server half #1422).
 *
 * Sent only after a parent-PIN-verified Device Admin removal when a parent PIN is configured
 * (`reason = "parent_pin"`, `at` = ISO-8601 UTC instant). Never sent on unsanctioned removal or
 * on the no-PIN path (Ahmed R3 condition, #1422 7351921666).
 */
data class ProtectionRemovedDto(
    val reason: String,
    val at: String,
)

/**
 * Roadmap 3.4: one installed-launchable app for POST /v1/devices/<id>/apps. The wire payload carries
 * no usage or launch data — package, launcher label, the OS system flag and (Karim, 23 Nov) the app's
 * launcher icon. The server caps the same values (500 apps, 100-character labels, about 9 KB per icon).
 */
data class InstalledAppDto(
    val packageId: String,
    val label: String,
    val isSystem: Boolean,
    /**
     * Issue #199 item 5: whether Android treats this package as essential (dialer, HOME, the agent).
     * Computed here with [com.familyshield.agent.enforcement.EssentialPackages.isEssential] and
     * [com.familyshield.agent.enforcement.PackageFacts], because the phone is the only side that knows
     * the OS roles. The parent shows it; nothing enforces with it.
     */
    val essential: Boolean,
    /** Base64 WebP or PNG launcher icon from [com.familyshield.agent.apps.AppIconEncoder]; omitted when null. */
    val icon: String? = null,
)

/** Replace-wholesale inventory report for POST /v1/devices/<id>/apps (`version` is the contract). */
data class InstalledAppsDto(
    val version: Int,
    val apps: List<InstalledAppDto>,
)

/**
 * Alert creation payload for POST /v1/alerts/internal (HMAC-signed via X-FamilyShield-Signature).
 * [severity] is info|warning|critical; [category] matches the shared Alert category enum.
 */
data class AlertDto(
    val childId: String? = null,
    val deviceId: String? = null,
    val severity: String,
    val category: String,
    val title: String,
    val body: String,
    val metadata: Map<String, String> = emptyMap(),
    /** Issue #225: makes a retried alert a no-op server-side instead of a second parent page. */
    val dedupeKey: String? = null,
    /**
     * Issue #227: the number of attempts this aggregate alert represents. When a later POST repeats
     * [dedupeKey] with a higher count, the server updates the existing row instead of inserting and
     * does not push again. Null (the default) keeps the #225 duplicate-is-a-no-op rule.
     */
    val attemptCount: Int? = null,
    /** The settings period the thing happened in. Only for alerts about what the child did. */
    val consentPeriod: String? = null,
    /** Only `helpline_visit` and `install_request`: how long ago it happened, by the running clock. */
    val capturedAgoMs: Long? = null,
)
