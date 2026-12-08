package com.familyshield.agent.telemetry

import com.familyshield.agent.enforcement.EssentialPackages
import com.familyshield.agent.network.dto.ActivityEventDto

/**
 * Pure builder for the Feature #29 live-activity event posted to POST /v1/devices/<id>/activity.
 * [snapshot] is today's per-app minutes; the payload carries the running total across countable
 * apps (excluding OS chrome per #1283) and the foreground package, or "idle" when no foreground
 * transition has been recorded yet.
 */
fun liveActivityPayload(
    snapshot: Map<String, Int>,
    foreground: String?,
    totalMinutesOverride: Int? = null,
): ActivityEventDto {
    val app = foreground ?: "idle"
    val minutes = totalMinutesOverride ?: EssentialPackages.sumDailyBudgetMinutes(snapshot)
    return ActivityEventDto(type = "app_usage", payload = mapOf("app" to app, "minutes" to minutes))
}
