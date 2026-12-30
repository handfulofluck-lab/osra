package com.familyshield.agent.data

import com.familyshield.agent.network.dto.RuleSetDto

/**
 * Karim, 25 Dec: the optional web-filter categories (`OPTIONAL_BLOCK_CATEGORIES` in
 * packages/shared-types/src/world-class.ts) belong to OSRA Kids Full and are not part of the store build. The
 * store build drops them from the rules as they arrive, so nothing after that point blocks, stores or names them.
 */
object OptionalWebCategories {
    val ALL: Set<String> = setOf("lgbt")

    fun forBuild(rules: RuleSetDto, fullBuild: Boolean): RuleSetDto {
        if (fullBuild) return rules
        val kept = rules.webFilter.blockedCategories.filterNot { it.trim().lowercase() in ALL }
        if (kept.size == rules.webFilter.blockedCategories.size) return rules
        return rules.copy(webFilter = rules.webFilter.copy(blockedCategories = kept))
    }
}
