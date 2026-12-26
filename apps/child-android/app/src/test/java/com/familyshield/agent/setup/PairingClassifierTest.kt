package com.familyshield.agent.setup

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * Piece 1: table-driven verification of [PairingClassifier] and
 * [PairingSeal] against Claude's section 2 protection matrix, 3.1 legacy upgrade boundary, and
 * Three independent decisions (sign/upload, managed, mayCollect).
 */
class PairingClassifierTest {

    private fun validSealedSnapshot(
        devId: String = "dev-1",
        chId: String = "child-1",
        envKey: String = "env-1",
        tok: String = "jwt-1",
        hmac: String = "hmac-1",
        consentCurrent: Boolean? = true,
        scopeStillCurrent: Boolean? = true,
    ): PairingSnapshot {
        val scope = PairingClassifier.enrollmentScope(chId, devId)
        val seal = PairingSeal.compute(
            deviceToken = tok,
            hmacSecret = hmac,
            deviceId = devId,
            childId = chId,
            enrollmentKey = envKey,
            scanScope = scope,
        )
        return PairingSnapshot(
            initialized = true,
            settingsReadable = true,
            secureReadable = true,
            deviceId = devId,
            childId = chId,
            enrollmentKey = envKey,
            scanScope = scope,
            pairingFormat = PairingSeal.FORMAT_V1,
            pairingSeal = seal,
            deviceToken = tok,
            hmacSecret = hmac,
            inProcessVerifiedScope = scope,
            consentCurrent = consentCurrent,
            scopeStillCurrent = scopeStillCurrent,
        )
    }

    @Test
    fun `uninitialized process returns NO_CHANGE managed, sign false, collect false, hold unclassified`() {
        val decision = PairingClassifier.classify(
            PairingSnapshot(initialized = false, settingsReadable = true, secureReadable = true),
        )
        assertEquals(PairingLifecycleState.UNCLASSIFIED, decision.state)
        assertFalse(decision.canSignAndUpload)
        assertEquals(ManagedDecision.NO_CHANGE, decision.managed)
        assertFalse(decision.mayCollect)
        assertEquals(ScanScopeDecision.HoldUnclassified, decision.scanScopeDecision)
        assertFalse(PairingClassifier.canStartSave(decision))
    }

    @Test
    fun `unreadable settings return S2 with NO_CHANGE managed, sign false, collect false, zero writes`() {
        val decision = PairingClassifier.classify(
            PairingSnapshot(
                initialized = true,
                settingsReadable = false,
                secureReadable = true,
                inProcessVerifiedScope = "child-1:dev-1",
                consentCurrent = true,
                scopeStillCurrent = true,
            ),
        )
        assertEquals(PairingLifecycleState.TEMPORARILY_UNAVAILABLE, decision.state)
        assertFalse(decision.canSignAndUpload)
        assertEquals(ManagedDecision.NO_CHANGE, decision.managed)
        assertFalse(decision.mayCollect)
        assertEquals(ScanScopeDecision.HoldUnavailable, decision.scanScopeDecision)
        assertEquals(SettlementAction.NONE, decision.settlementAction)
        assertFalse(decision.persistPairingRequired)
        assertFalse(PairingClassifier.canStartSave(decision))
    }

    @Test
    fun `claude section 2 matrix across first setup and previously protected devices`() {
        // 1. Live switch (flag set, saveLockHeld = true)
        val liveFirst = PairingClassifier.classify(
            PairingSnapshot(
                initialized = true,
                settingsReadable = true,
                secureReadable = true,
                transitionPendingFlag = "pending-1",
                saveLockHeld = true,
                consentCurrent = true,
                scopeStillCurrent = true,
            ),
        )
        assertEquals(PairingLifecycleState.TRANSITION_IN_PROGRESS, liveFirst.state)
        assertFalse(liveFirst.canSignAndUpload)
        assertEquals(ManagedDecision.UNMANAGED, liveFirst.managed)
        assertFalse(liveFirst.mayCollect)
        assertEquals(SettlementAction.NONE, liveFirst.settlementAction)
        assertEquals(ScanScopeDecision.HoldTransition, liveFirst.scanScopeDecision)

        val livePrior = PairingClassifier.classify(
            validSealedSnapshot().copy(
                transitionPendingFlag = "pending-1",
                saveLockHeld = true,
            ),
        )
        assertEquals(PairingLifecycleState.TRANSITION_IN_PROGRESS, livePrior.state)
        assertFalse(livePrior.canSignAndUpload)
        assertEquals(ManagedDecision.MANAGED, livePrior.managed)
        assertFalse(livePrior.mayCollect)
        assertEquals(SettlementAction.NONE, livePrior.settlementAction)
        assertEquals(ScanScopeDecision.HoldTransition, livePrior.scanScopeDecision)

        // 2. Restart with flag, both stores readable (saveLockHeld = false) -> settles S0 vs S3
        val settleFirst = PairingClassifier.classify(
            PairingSnapshot(
                initialized = true,
                settingsReadable = true,
                secureReadable = true,
                transitionPendingFlag = "pending-1",
                saveLockHeld = false,
                deviceToken = "orphan-jwt",
                hmacSecret = "orphan-hmac",
            ),
        )
        assertEquals(PairingLifecycleState.UNPAIRED, settleFirst.state)
        assertFalse(settleFirst.canSignAndUpload)
        assertEquals(ManagedDecision.UNMANAGED, settleFirst.managed)
        assertFalse(settleFirst.mayCollect)
        assertEquals(SettlementAction.SETTLE_TO_UNPAIRED, settleFirst.settlementAction)
        assertEquals(ScanScopeDecision.HoldTransition, settleFirst.scanScopeDecision)

        val settlePrior = PairingClassifier.classify(
            validSealedSnapshot().copy(transitionPendingFlag = "pending-1", saveLockHeld = false),
        )
        assertEquals(PairingLifecycleState.PAIRING_REQUIRED, settlePrior.state)
        assertFalse(settlePrior.canSignAndUpload)
        assertEquals(ManagedDecision.MANAGED, settlePrior.managed)
        assertFalse(settlePrior.mayCollect)
        assertEquals(SettlementAction.SETTLE_TO_PAIRING_REQUIRED, settlePrior.settlementAction)
        assertEquals(ScanScopeDecision.HoldPairingRequired, settlePrior.scanScopeDecision)

        // 3 & 4. Retry / cold start with credential store unreadable, settings readable (flag set or cleared)
        val retryUnreadableFirst = PairingClassifier.classify(
            PairingSnapshot(
                initialized = true,
                settingsReadable = true,
                secureReadable = false,
                transitionPendingFlag = "pending-1",
                saveLockHeld = false,
            ),
        )
        assertEquals(PairingLifecycleState.TEMPORARILY_UNAVAILABLE, retryUnreadableFirst.state)
        assertFalse(retryUnreadableFirst.canSignAndUpload)
        assertEquals(ManagedDecision.UNMANAGED, retryUnreadableFirst.managed)
        assertFalse(retryUnreadableFirst.mayCollect)
        assertEquals(SettlementAction.NONE, retryUnreadableFirst.settlementAction)

        val retryUnreadablePrior = PairingClassifier.classify(
            validSealedSnapshot().copy(
                secureReadable = false,
                transitionPendingFlag = "pending-1",
                saveLockHeld = false,
            ),
        )
        assertEquals(PairingLifecycleState.TEMPORARILY_UNAVAILABLE, retryUnreadablePrior.state)
        assertFalse(retryUnreadablePrior.canSignAndUpload)
        assertEquals(ManagedDecision.MANAGED, retryUnreadablePrior.managed)
        assertFalse(retryUnreadablePrior.mayCollect)
        assertEquals(SettlementAction.NONE, retryUnreadablePrior.settlementAction)

        val s2NoFlagFirst = PairingClassifier.classify(
            PairingSnapshot(
                initialized = true,
                settingsReadable = true,
                secureReadable = false,
                consentCurrent = true,
                scopeStillCurrent = true,
            ),
        )
        assertEquals(ManagedDecision.UNMANAGED, s2NoFlagFirst.managed)
        assertFalse(s2NoFlagFirst.mayCollect)
    }

    @Test
    fun `decision 3 collection rules in S1 and S2 require verified scope plus independent consent and scope checks`() {
        // S1 with consent + scope current -> collect = true
        val s1Collect = PairingClassifier.classify(validSealedSnapshot(consentCurrent = true, scopeStillCurrent = true))
        assertEquals(PairingLifecycleState.PAIRED, s1Collect.state)
        assertTrue(s1Collect.canSignAndUpload)
        assertEquals(ManagedDecision.MANAGED, s1Collect.managed)
        assertTrue(s1Collect.mayCollect)

        // S1 with consent withdrawn or uncertain -> collect = false
        assertFalse(PairingClassifier.classify(validSealedSnapshot(consentCurrent = false)).mayCollect)
        assertFalse(PairingClassifier.classify(validSealedSnapshot(consentCurrent = null)).mayCollect)
        assertFalse(PairingClassifier.classify(validSealedSnapshot(scopeStillCurrent = false)).mayCollect)
        assertFalse(PairingClassifier.classify(validSealedSnapshot(scopeStillCurrent = null)).mayCollect)

        // S2 with in-process S1 scope + current consent + current scope -> collect = true
        val s2WithVerifiedScope = PairingClassifier.classify(
            validSealedSnapshot(consentCurrent = true, scopeStillCurrent = true).copy(secureReadable = false),
        )
        assertEquals(PairingLifecycleState.TEMPORARILY_UNAVAILABLE, s2WithVerifiedScope.state)
        assertFalse(s2WithVerifiedScope.canSignAndUpload)
        assertEquals(ManagedDecision.MANAGED, s2WithVerifiedScope.managed)
        assertTrue(s2WithVerifiedScope.mayCollect)

        // S2 on cold restart (inProcessVerifiedScope == null) -> collect = false even when consent/scope true
        val s2ColdRestart = PairingClassifier.classify(
            validSealedSnapshot(consentCurrent = true, scopeStillCurrent = true).copy(
                secureReadable = false,
                inProcessVerifiedScope = null,
            ),
        )
        assertFalse(s2ColdRestart.mayCollect)

        // S2 with mismatched inProcessVerifiedScope or uncertain consent -> collect = false
        assertFalse(
            PairingClassifier.classify(
                validSealedSnapshot(consentCurrent = true, scopeStillCurrent = true).copy(
                    secureReadable = false,
                    inProcessVerifiedScope = "other-child:other-dev",
                ),
            ).mayCollect,
        )
        assertFalse(
            PairingClassifier.classify(
                validSealedSnapshot(consentCurrent = null, scopeStillCurrent = true).copy(secureReadable = false),
            ).mayCollect,
        )
        assertFalse(
            PairingClassifier.classify(
                validSealedSnapshot(consentCurrent = true, scopeStillCurrent = null).copy(secureReadable = false),
            ).mayCollect,
        )
    }

    @Test
    fun `3_1 legacy ids without format scope seal resolve S1 when healthy or S3 with flag when creds missing`() {
        val healthyLegacy = PairingClassifier.classify(
            PairingSnapshot(
                initialized = true,
                settingsReadable = true,
                secureReadable = true,
                deviceId = "dev-leg",
                childId = "child-leg",
                deviceToken = "tok-leg",
                hmacSecret = "hmac-leg",
                consentCurrent = true,
                scopeStillCurrent = true,
            ),
        )
        assertEquals(PairingLifecycleState.PAIRED, healthyLegacy.state)
        assertTrue(healthyLegacy.legacyAdoptable)
        assertEquals(ScanScopeDecision.Value("child-leg:dev-leg"), healthyLegacy.scanScopeDecision)

        // Missing hmacSecret or missing token -> S3 with persistPairingRequired = true
        for (missingCred in listOf(
            PairingSnapshot(
                initialized = true,
                settingsReadable = true,
                secureReadable = true,
                deviceId = "dev-leg",
                childId = "child-leg",
                deviceToken = "tok-leg",
                hmacSecret = null,
            ),
            PairingSnapshot(
                initialized = true,
                settingsReadable = true,
                secureReadable = true,
                deviceId = "dev-leg",
                childId = "child-leg",
                deviceToken = null,
                hmacSecret = "hmac-leg",
            ),
        )) {
            val d = PairingClassifier.classify(missingCred)
            assertEquals(PairingLifecycleState.PAIRING_REQUIRED, d.state)
            assertFalse(d.legacyAdoptable)
            assertFalse(d.canSignAndUpload)
            assertEquals(ManagedDecision.MANAGED, d.managed)
            assertFalse(d.mayCollect)
            assertEquals(ScanScopeDecision.HoldPairingRequired, d.scanScopeDecision)
            assertTrue(d.persistPairingRequired)
        }

        // Scope present without seal -> never adopts, must resolve S3
        val scopeWithoutSeal = PairingClassifier.classify(
            PairingSnapshot(
                initialized = true,
                settingsReadable = true,
                secureReadable = true,
                deviceId = "dev-leg",
                childId = "child-leg",
                enrollmentKey = "env-leg",
                scanScope = "child-leg:dev-leg",
                deviceToken = "tok-leg",
                hmacSecret = "hmac-leg",
            ),
        )
        assertEquals(PairingLifecycleState.PAIRING_REQUIRED, scopeWithoutSeal.state)
        assertFalse(scopeWithoutSeal.legacyAdoptable)
        assertFalse(scopeWithoutSeal.canSignAndUpload)
        assertTrue(scopeWithoutSeal.persistPairingRequired)
    }

    @Test
    fun `split token or tampered seal fails closed to S3 and never matches canonical HMAC seal`() {
        val base = validSealedSnapshot()
        // A14: new token with old secret fails seal
        val splitCred = PairingClassifier.classify(base.copy(deviceToken = "jwt-2"))
        assertEquals(PairingLifecycleState.PAIRING_REQUIRED, splitCred.state)
        assertFalse(splitCred.canSignAndUpload)
        assertEquals(ManagedDecision.MANAGED, splitCred.managed)
        assertFalse(splitCred.mayCollect)
        assertEquals(ScanScopeDecision.HoldPairingRequired, splitCred.scanScopeDecision)

        // Canonical framing avoids boundary collisions between adjacent fields
        val s1 = PairingSeal.compute("ab", "key", "cd", "e", "f", "g")
        val s2 = PairingSeal.compute("a", "key", "bcd", "e", "f", "g")
        assertNotEquals(s1, s2)
    }

    @Test
    fun `orphan credential on S0 with no prior fields is ignored and never paired or collected`() {
        val decision = PairingClassifier.classify(
            PairingSnapshot(
                initialized = true,
                settingsReadable = true,
                secureReadable = true,
                deviceToken = "orphan-jwt",
                hmacSecret = "orphan-hmac",
                consentCurrent = true,
                scopeStillCurrent = true,
            ),
        )
        assertEquals(PairingLifecycleState.UNPAIRED, decision.state)
        assertFalse(decision.canSignAndUpload)
        assertEquals(ManagedDecision.UNMANAGED, decision.managed)
        assertFalse(decision.mayCollect)
        assertEquals(ScanScopeDecision.Unpaired, decision.scanScopeDecision)
        assertTrue(PairingClassifier.canStartSave(decision))
    }

    @Test
    fun `C8 entry rule allows save from S0, S3, or settleable S4 and refuses S1 and S2`() {
        assertTrue(PairingClassifier.canStartSave(PairingClassifier.classify(
            PairingSnapshot(initialized = true, settingsReadable = true, secureReadable = true),
        )))
        assertTrue(PairingClassifier.canStartSave(PairingClassifier.classify(
            PairingSnapshot(initialized = true, settingsReadable = true, secureReadable = true, pairingRequiredFlag = true),
        )))
        assertFalse(PairingClassifier.canStartSave(PairingClassifier.classify(validSealedSnapshot())))
        assertFalse(PairingClassifier.canStartSave(PairingClassifier.classify(
            validSealedSnapshot().copy(secureReadable = false),
        )))
    }
}
