package com.familyshield.agent.update

internal data class ChildUpdateReport(
    val installPermission: Boolean,
    val stale: Boolean,
    val pendingVersionCode: Long? = null,
    val pendingDetectedAtMs: Long? = null,
)

internal data class ReadyUpdateCard(
    val targetVersion: Long,
    val title: String,
    val body: String,
    val buttonLabel: String,
)
