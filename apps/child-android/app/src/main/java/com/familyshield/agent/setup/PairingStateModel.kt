package com.familyshield.agent.setup

import java.nio.ByteBuffer
import java.security.MessageDigest
import javax.crypto.Mac
import javax.crypto.spec.SecretKeySpec

/**
 * Reconciled F2 pairing lifecycle states and independent
 * capabilities derived strictly from durable evidence and read outcomes.
 */
enum class PairingLifecycleState {
    /** Before the first full read/classification completes in this process. */
    UNCLASSIFIED,

    /** S0: No prior pairing fields on readable stores (or confirmed unlink completed). */
    UNPAIRED,

    /** S1: Confirmed intact pairing whose seal matches both stores cleanly. */
    PAIRED,

    /** S2: Either store is temporarily unreadable; hold state with zero destructive writes. */
    TEMPORARILY_UNAVAILABLE,

    /** S3: Readable stores show an incomplete/missing/mismatched pairing requiring parent reconnect. */
    PAIRING_REQUIRED,

    /** S4 / live switch: `KEY_PAIRING_TRANSITION_PENDING` is set on disk while save lock is held. */
    TRANSITION_IN_PROGRESS,
}

/**
 * Capability 2 (local protection: PIN gate, web filter watchdog, lock/block enforcement).
 */
enum class ManagedDecision {
    /** Start nothing new and stop nothing currently running (unclassified or unreadable settings). */
    NO_CHANGE,

    /** Explicitly unmanaged (confirmed S0 / first setup with no prior pairing fields). */
    UNMANAGED,

    /** Local protection stays armed (prior pairing evidence exists). */
    MANAGED,
}

/**
 * Explicit queue-scope read classification separating confirmed S0 unlink (`Unpaired`) from all
 * non-destructive hold states (`Hold*`) so held rows are never purged on S2/S3/transition.
 */
sealed class ScanScopeDecision {
    /** S0 only: confirmed unpaired; queue may purge any leftover rows for confirmed unlink. */
    data object Unpaired : ScanScopeDecision()

    /** S1 only: active verified scope; deliver rows matching [scope] and clean up other scopes. */
    data class Value(val scope: String) : ScanScopeDecision()

    /** Process has not yet classified durable state; pause delivery with zero purge. */
    data object HoldUnclassified : ScanScopeDecision()

    /** S2: store temporarily unreadable; pause delivery with zero purge. */
    data object HoldUnavailable : ScanScopeDecision()

    /** S3: parent reconnect required; pause delivery with zero purge. */
    data object HoldPairingRequired : ScanScopeDecision()

    /** Switch in progress / unsettled flag; pause delivery with zero purge. */
    data object HoldTransition : ScanScopeDecision()
}

enum class SettlementAction {
    NONE,
    SETTLE_TO_UNPAIRED,
    SETTLE_TO_PAIRING_REQUIRED,
}

/**
 * Pure snapshot inputs for [PairingClassifier.classify]. Contains no Android dependencies so every
 * transition row in the F2 contract can be verified exhaustively in JVM tests.
 */
data class PairingSnapshot(
    val initialized: Boolean,
    val settingsReadable: Boolean,
    val secureReadable: Boolean,
    val transitionPendingFlag: String? = null,
    val saveLockHeld: Boolean = false,
    val pairingRequiredFlag: Boolean = false,
    val deviceId: String? = null,
    val childId: String? = null,
    val enrollmentKey: String? = null,
    val scanScope: String? = null,
    val pairingFormat: String? = null,
    val pairingSeal: String? = null,
    val deviceToken: String? = null,
    val hmacSecret: String? = null,
    val inProcessVerifiedScope: String? = null,
    val consentCurrent: Boolean? = null,
    val scopeStillCurrent: Boolean? = null,
)

data class PairingDecision(
    val state: PairingLifecycleState,
    val canSignAndUpload: Boolean,
    val managed: ManagedDecision,
    val mayCollect: Boolean,
    val scanScopeDecision: ScanScopeDecision,
    val collectScope: String? = null,
    val hasCollectibleIdentity: Boolean = false,
    val legacyAdoptable: Boolean = false,
    val settlementAction: SettlementAction = SettlementAction.NONE,
    val persistPairingRequired: Boolean = false,
    val hasAnyPriorPairingField: Boolean = false,
)

/**
 * Keyed HMAC-SHA256 steady-state pairing seal:
 * - Domain-separated fixed purpose label (`OSRA-PAIRING-SEAL-v1`).
 * - Covers `deviceToken`, `hmacSecret`, `deviceId`, `childId`, `enrollmentKey`, and `scanScope`
 *   using explicit length-prefixed canonical framing (never logs or leaks secrets).
 * - Compared strictly in constant time via [MessageDigest.isEqual].
 */
object PairingSeal {
    const val FORMAT_V1: String = "v1"
    private val DOMAIN_LABEL = "OSRA-PAIRING-SEAL-v1".toByteArray(Charsets.UTF_8)

    fun compute(
        deviceToken: String,
        hmacSecret: String,
        deviceId: String,
        childId: String,
        enrollmentKey: String,
        scanScope: String,
    ): String {
        require(hmacSecret.isNotBlank()) { "hmacSecret must be non-blank" }
        val mac = Mac.getInstance("HmacSHA256")
        val keySpec = SecretKeySpec(hmacSecret.toByteArray(Charsets.UTF_8), "HmacSHA256")
        mac.init(keySpec)
        val payload = canonicalPayload(
            deviceToken = deviceToken,
            deviceId = deviceId,
            childId = childId,
            enrollmentKey = enrollmentKey,
            scanScope = scanScope,
        )
        return toHex(mac.doFinal(payload))
    }

    fun verify(
        expectedSealHex: String,
        deviceToken: String,
        hmacSecret: String,
        deviceId: String,
        childId: String,
        enrollmentKey: String,
        scanScope: String,
    ): Boolean {
        val expectedBytes = fromHexOrNull(expectedSealHex) ?: return false
        val actualBytes = runCatching {
            val mac = Mac.getInstance("HmacSHA256")
            mac.init(SecretKeySpec(hmacSecret.toByteArray(Charsets.UTF_8), "HmacSHA256"))
            mac.doFinal(canonicalPayload(deviceToken, deviceId, childId, enrollmentKey, scanScope))
        }.getOrNull() ?: return false
        return MessageDigest.isEqual(actualBytes, expectedBytes)
    }

    private fun canonicalPayload(
        deviceToken: String,
        deviceId: String,
        childId: String,
        enrollmentKey: String,
        scanScope: String,
    ): ByteArray {
        val fields = listOf(
            DOMAIN_LABEL,
            deviceToken.toByteArray(Charsets.UTF_8),
            deviceId.toByteArray(Charsets.UTF_8),
            childId.toByteArray(Charsets.UTF_8),
            enrollmentKey.toByteArray(Charsets.UTF_8),
            scanScope.toByteArray(Charsets.UTF_8),
        )
        val totalSize = fields.sumOf { 4 + it.size }
        val buffer = ByteBuffer.allocate(totalSize)
        fields.forEach { bytes ->
            buffer.putInt(bytes.size)
            buffer.put(bytes)
        }
        return buffer.array()
    }

    private fun toHex(bytes: ByteArray): String =
        buildString(bytes.size * 2) {
            for (b in bytes) {
                val i = b.toInt() and 0xFF
                append("0123456789abcdef"[i ushr 4])
                append("0123456789abcdef"[i and 0x0F])
            }
        }

    private fun fromHexOrNull(hex: String): ByteArray? {
        if (hex.isEmpty() || hex.length % 2 != 0) return null
        val out = ByteArray(hex.length / 2)
        for (i in out.indices) {
            val hi = Character.digit(hex[i * 2], 16)
            val lo = Character.digit(hex[i * 2 + 1], 16)
            if (hi < 0 || lo < 0) return null
            out[i] = ((hi shl 4) or lo).toByte()
        }
        return out
    }
}

/**
 * Pure Decision 1A pairing state classifier implementing:
 * - Decision 1: Sign & upload in verified S1 only; distinct Hold results vs Unpaired.
 * - Decision 2: Local protection (`isManaged`) from prior pairing evidence, never from error alone.
 * - Decision 3: Sensitive collection (`mayCollect`) allowed in S1 with consent/scope, or in S2 only
 *   when BOTH an in-process verified S1 scope AND independent current consent/scope evidence hold.
 */
object PairingClassifier {

    fun enrollmentScope(childId: String, deviceId: String): String =
        "${childId.trim()}:${deviceId.trim()}"

    fun hasPriorIdentityOrPolicyField(snapshot: PairingSnapshot): Boolean =
        !snapshot.deviceId.isNullOrBlank() ||
            !snapshot.childId.isNullOrBlank() ||
            !snapshot.enrollmentKey.isNullOrBlank() ||
            !snapshot.scanScope.isNullOrBlank() ||
            !snapshot.pairingFormat.isNullOrBlank() ||
            !snapshot.pairingSeal.isNullOrBlank()

    fun hasAnyPriorPairingField(snapshot: PairingSnapshot): Boolean =
        hasPriorIdentityOrPolicyField(snapshot) || snapshot.pairingRequiredFlag

    /** C8 entry rule: savePairing is allowed only from S0 or S3 (classify already settles recoverable S4). */
    fun canStartSave(decision: PairingDecision): Boolean =
        decision.state == PairingLifecycleState.UNPAIRED ||
            decision.state == PairingLifecycleState.PAIRING_REQUIRED

    fun classify(snapshot: PairingSnapshot): PairingDecision {
        if (!snapshot.initialized) {
            return PairingDecision(
                state = PairingLifecycleState.UNCLASSIFIED,
                canSignAndUpload = false,
                managed = ManagedDecision.NO_CHANGE,
                mayCollect = false,
                scanScopeDecision = ScanScopeDecision.HoldUnclassified,
            )
        }
        if (!snapshot.settingsReadable) {
            return PairingDecision(
                state = PairingLifecycleState.TEMPORARILY_UNAVAILABLE,
                canSignAndUpload = false,
                managed = ManagedDecision.NO_CHANGE,
                mayCollect = false,
                scanScopeDecision = ScanScopeDecision.HoldUnavailable,
            )
        }

        val hasPriorField = hasPriorIdentityOrPolicyField(snapshot)
        val hasAnyPrior = hasPriorField || snapshot.pairingRequiredFlag
        val managedByEvidence = if (hasAnyPrior) ManagedDecision.MANAGED else ManagedDecision.UNMANAGED

        val pendingFlagSet = !snapshot.transitionPendingFlag.isNullOrBlank()
        if (pendingFlagSet) {
            if (snapshot.saveLockHeld) {
                return PairingDecision(
                    state = PairingLifecycleState.TRANSITION_IN_PROGRESS,
                    canSignAndUpload = false,
                    managed = managedByEvidence,
                    mayCollect = false,
                    scanScopeDecision = ScanScopeDecision.HoldTransition,
                    settlementAction = SettlementAction.NONE,
                    hasAnyPriorPairingField = hasAnyPrior,
                )
            }
            if (!snapshot.secureReadable) {
                return PairingDecision(
                    state = PairingLifecycleState.TEMPORARILY_UNAVAILABLE,
                    canSignAndUpload = false,
                    managed = managedByEvidence,
                    mayCollect = false,
                    scanScopeDecision = ScanScopeDecision.HoldUnavailable,
                    settlementAction = SettlementAction.NONE,
                    hasAnyPriorPairingField = hasAnyPrior,
                )
            }
            // S4 recovery settlement on readable stores with save lock free.
            return if (!hasAnyPrior) {
                PairingDecision(
                    state = PairingLifecycleState.UNPAIRED,
                    canSignAndUpload = false,
                    managed = ManagedDecision.UNMANAGED,
                    mayCollect = false,
                    scanScopeDecision = ScanScopeDecision.HoldTransition,
                    settlementAction = SettlementAction.SETTLE_TO_UNPAIRED,
                    hasAnyPriorPairingField = false,
                )
            } else {
                PairingDecision(
                    state = PairingLifecycleState.PAIRING_REQUIRED,
                    canSignAndUpload = false,
                    managed = ManagedDecision.MANAGED,
                    mayCollect = false,
                    scanScopeDecision = ScanScopeDecision.HoldPairingRequired,
                    settlementAction = SettlementAction.SETTLE_TO_PAIRING_REQUIRED,
                    hasAnyPriorPairingField = true,
                )
            }
        }

        if (!snapshot.secureReadable) {
            val expectedScope = if (!snapshot.deviceId.isNullOrBlank() && !snapshot.childId.isNullOrBlank()) {
                snapshot.scanScope?.takeIf { it.isNotBlank() } ?: enrollmentScope(snapshot.childId, snapshot.deviceId)
            } else {
                null
            }
            val verifiedInProcess = !snapshot.pairingRequiredFlag &&
                hasPriorField &&
                expectedScope != null &&
                !snapshot.inProcessVerifiedScope.isNullOrBlank() &&
                snapshot.inProcessVerifiedScope == expectedScope
            val mayCollectInS2 = verifiedInProcess &&
                snapshot.consentCurrent == true &&
                snapshot.scopeStillCurrent == true
            return PairingDecision(
                state = PairingLifecycleState.TEMPORARILY_UNAVAILABLE,
                canSignAndUpload = false,
                managed = managedByEvidence,
                mayCollect = mayCollectInS2,
                scanScopeDecision = ScanScopeDecision.HoldUnavailable,
                collectScope = if (mayCollectInS2) expectedScope else null,
                hasCollectibleIdentity = verifiedInProcess,
                hasAnyPriorPairingField = hasAnyPrior,
            )
        }

        // Both stores are readable and no transition is pending.
        if (snapshot.pairingRequiredFlag) {
            return PairingDecision(
                state = PairingLifecycleState.PAIRING_REQUIRED,
                canSignAndUpload = false,
                managed = ManagedDecision.MANAGED,
                mayCollect = false,
                scanScopeDecision = ScanScopeDecision.HoldPairingRequired,
                hasAnyPriorPairingField = true,
            )
        }
        if (!hasPriorField) {
            return PairingDecision(
                state = PairingLifecycleState.UNPAIRED,
                canSignAndUpload = false,
                managed = ManagedDecision.UNMANAGED,
                mayCollect = false,
                scanScopeDecision = ScanScopeDecision.Unpaired,
                hasAnyPriorPairingField = false,
            )
        }

        val devId = snapshot.deviceId?.takeIf { it.isNotBlank() }
        val chId = snapshot.childId?.takeIf { it.isNotBlank() }
        val tok = snapshot.deviceToken?.takeIf { it.isNotBlank() }
        val hmac = snapshot.hmacSecret?.takeIf { it.isNotBlank() }

        // Legacy shipped main install (ids present, no format/scope/seal yet).
        val isLegacyCandidate = devId != null &&
            chId != null &&
            snapshot.pairingFormat.isNullOrBlank() &&
            snapshot.scanScope.isNullOrBlank() &&
            snapshot.pairingSeal.isNullOrBlank()

        if (isLegacyCandidate) {
            return if (tok != null && hmac != null) {
                val adoptedScope = enrollmentScope(chId!!, devId!!)
                val collect = snapshot.consentCurrent == true && snapshot.scopeStillCurrent == true
                PairingDecision(
                    state = PairingLifecycleState.PAIRED,
                    canSignAndUpload = true,
                    managed = ManagedDecision.MANAGED,
                    mayCollect = collect,
                    scanScopeDecision = ScanScopeDecision.Value(adoptedScope),
                    collectScope = if (collect) adoptedScope else null,
                    hasCollectibleIdentity = true,
                    legacyAdoptable = true,
                    hasAnyPriorPairingField = true,
                )
            } else {
                // 3.1: ids present with no format/scope/seal, upgrade conditions not met -> S3.
                PairingDecision(
                    state = PairingLifecycleState.PAIRING_REQUIRED,
                    canSignAndUpload = false,
                    managed = ManagedDecision.MANAGED,
                    mayCollect = false,
                    scanScopeDecision = ScanScopeDecision.HoldPairingRequired,
                    persistPairingRequired = true,
                    hasAnyPriorPairingField = true,
                )
            }
        }

        val envKey = snapshot.enrollmentKey?.takeIf { it.isNotBlank() }
        val scope = snapshot.scanScope?.takeIf { it.isNotBlank() }
        val seal = snapshot.pairingSeal?.takeIf { it.isNotBlank() }
        val sealValid = devId != null &&
            chId != null &&
            envKey != null &&
            scope != null &&
            tok != null &&
            hmac != null &&
            seal != null &&
            snapshot.pairingFormat == PairingSeal.FORMAT_V1 &&
            PairingSeal.verify(
                expectedSealHex = seal,
                deviceToken = tok,
                hmacSecret = hmac,
                deviceId = devId,
                childId = chId,
                enrollmentKey = envKey,
                scanScope = scope,
            )

        return if (sealValid) {
            val collect = snapshot.consentCurrent == true && snapshot.scopeStillCurrent == true
            PairingDecision(
                state = PairingLifecycleState.PAIRED,
                canSignAndUpload = true,
                managed = ManagedDecision.MANAGED,
                mayCollect = collect,
                scanScopeDecision = ScanScopeDecision.Value(scope!!),
                collectScope = if (collect) scope else null,
                hasCollectibleIdentity = true,
                hasAnyPriorPairingField = true,
            )
        } else {
            PairingDecision(
                state = PairingLifecycleState.PAIRING_REQUIRED,
                canSignAndUpload = false,
                managed = ManagedDecision.MANAGED,
                mayCollect = false,
                scanScopeDecision = ScanScopeDecision.HoldPairingRequired,
                persistPairingRequired = true,
                hasAnyPriorPairingField = true,
            )
        }
    }
}

enum class PairingUiRoute {
    PAIRED_ACTIVE,
    TEMPORARILY_UNAVAILABLE_RETRY,
    PAIRING_REQUIRED_RECONNECT,
    UNPAIRED,
}

/** Routes UI entry/resume/action checks without turning S2 or S4 into S0/S3. */
fun resolvePairingUiRoute(decision: PairingDecision): PairingUiRoute = when (decision.state) {
    PairingLifecycleState.PAIRED -> PairingUiRoute.PAIRED_ACTIVE
    PairingLifecycleState.TEMPORARILY_UNAVAILABLE,
    PairingLifecycleState.TRANSITION_IN_PROGRESS,
    PairingLifecycleState.UNCLASSIFIED,
    -> PairingUiRoute.TEMPORARILY_UNAVAILABLE_RETRY
    PairingLifecycleState.PAIRING_REQUIRED -> PairingUiRoute.PAIRING_REQUIRED_RECONNECT
    PairingLifecycleState.UNPAIRED -> PairingUiRoute.UNPAIRED
}
