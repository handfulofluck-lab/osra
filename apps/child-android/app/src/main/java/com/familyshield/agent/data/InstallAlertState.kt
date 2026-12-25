package com.familyshield.agent.data

/**
 * The slice of [AgentSettings] the install alert needs (#1066 part A).
 *
 * Exists so the alert path can be tested: [AgentSettings] is a final DataStore-backed class whose
 * methods are `suspend`, which a JVM test cannot stand in for — Mockito cannot complete a stubbed
 * suspend call, so the fixture hangs on matchers. A small interface costs one `override` per member
 * and lets the edge be driven by a plain in-memory fake.
 *
 * Seven members, all that the delivery path and the catch-up read or write. Everything else stays on
 * [AgentSettings]; this is not a general settings port.
 */
interface InstallAlertState {
    suspend fun childId(): String?

    suspend fun deviceId(): String?

    suspend fun installAlertTimestamp(packageId: String): Long?

    suspend fun recordInstallAlert(packageId: String, nowMs: Long)

    suspend fun installScanAtMs(): Long?

    suspend fun installScanSequence(): Long?

    suspend fun installScanBoot(): Int?

    suspend fun recordInstallScan(scanAtMs: Long, sequence: Long?, bootCount: Int?)
}
