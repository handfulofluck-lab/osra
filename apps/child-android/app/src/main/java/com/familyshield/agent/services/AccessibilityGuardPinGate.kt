package com.familyshield.agent.services

import com.familyshield.agent.security.ParentPinStatus
import com.familyshield.agent.security.ParentPinStore
import com.familyshield.agent.security.TamperScreen
import com.familyshield.agent.security.TamperScreenPolicy

/**
 * Pure JVM-callable PIN-guard decision seam for [AccessibilityMonitorService].
 *
 * Keeps the three-way [ParentPinStatus] decision directly testable on the JVM with real
 * [ParentPinStore] inputs so reverting the accessibility service's guard or cover check to a
 * two-way `isConfigured()` read fails behavioral tests immediately.
 */
internal object AccessibilityGuardPinGate {
    fun resolvePinStatus(
        pinStore: ParentPinStore,
        deviceId: String?,
        setupCompleted: Boolean,
    ): ParentPinStatus = pinStore.resolveStatus(
        deviceId = deviceId,
        setupCompletedOnce = setupCompleted,
    )

    fun shouldGuardScreen(
        screen: TamperScreen,
        pinStore: ParentPinStore,
        deviceId: String?,
        setupCompleted: Boolean,
        graceUntilMs: Long,
        nowMs: Long,
    ): Boolean = TamperScreenPolicy.shouldGuard(
        screen = screen,
        pinStatus = resolvePinStatus(pinStore, deviceId, setupCompleted),
        graceUntilMs = graceUntilMs,
        nowMs = nowMs,
    )

    fun isGuardCoverActive(
        pinStore: ParentPinStore,
        deviceId: String?,
        setupCompleted: Boolean,
        graceUntilMs: Long,
        nowMs: Long,
    ): Boolean = resolvePinStatus(pinStore, deviceId, setupCompleted).guardsArmed && nowMs >= graceUntilMs
}
