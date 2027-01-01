package com.familyshield.agent.data

/**
 * ADR-0099: what the phone has heard about the family's plan. [version] is the highest number that came with "running", which
 * always counts. "paused" needs a higher one, so an old answer that arrives late changes nothing. A server that does not send
 * the fields changes nothing either.
 */
data class HeardPlan(val paused: Boolean = false, val version: Int? = null) {
    fun after(service: String?, serviceVersion: Int?): HeardPlan = when {
        service == "running" -> HeardPlan(false, listOfNotNull(version, serviceVersion).maxOrNull())
        service == "paused" && serviceVersion != null && serviceVersion > (version ?: -1) -> copy(paused = true)
        else -> this
    }
}
