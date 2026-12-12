package com.familyshield.agent.update

internal data class ChildUpdateReport(
    val installPermission: Boolean,
    val stale: Boolean,
    val pendingVersionCode: Long? = null,
    val pendingDetectedAtMs: Long? = null,
    val update: UpdateProgressReport? = null,
)

data class UpdateProgressReport(
    val channel: String,
    val lastCheckAt: String,
    val lastResult: String,
    val failureCode: String? = null,
)
