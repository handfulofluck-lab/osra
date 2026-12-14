package com.familyshield.agent.network.dto

/**
 * Moshi models mirroring the shared-types BlocklistPack (GET /v1/blocklists, Feature #1).
 * Pure Kotlin so the merge logic and unit tests run on the JVM.
 */
data class BlocklistPackDto(
    val version: Int = 0,
    val updatedAt: String = "",
    val categories: List<BlocklistCategoryDto> = emptyList(),
    /** #1811: alert-only helplines (never blocked; raise a deduped `helpline_visit` alert). */
    val helplines: List<HelplineEntryDto> = emptyList(),
)

/** One category entry of the pack; [appsAndroid] are package ids, [appsWindows] process names. */
data class BlocklistCategoryDto(
    val category: String = "",
    val domains: List<String> = emptyList(),
    /** Flip4, 11 Dec: `host/path` prefixes matched on the browser address bar ([com.familyshield.agent.vpn.UrlCategoryPolicy]). */
    val paths: List<String> = emptyList(),
    val appsAndroid: List<String> = emptyList(),
    val appsWindows: List<String> = emptyList(),
)

/** #1811: one alert-only helpline entry from `pack.json`. Never merged into blocked categories. */
data class HelplineEntryDto(
    val id: String = "",
    val name: String = "",
    val topic: String = "",
    val domains: List<String> = emptyList(),
    val paths: List<String> = emptyList(),
)
