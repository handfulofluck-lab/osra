package com.familyshield.agent.data

import com.familyshield.agent.data.db.FamilyShieldDatabase
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.launch

/**
 * ADR-0094 §5: places, app use, calls, texts and searches that wait are deleted as soon as the phone hears that protection has ended
 * for good, that it was unpaired or that it was paired again. The uploads check the same before they send, so rows that
 * could not be deleted here go there. Waiting messages: [com.familyshield.agent.social.SocialScanQueue].
 */
class WaitingRowsCleaner(
    private val db: FamilyShieldDatabase,
    private val settings: AgentSettings,
    private val consent: ConsentState,
    private val scope: CoroutineScope,
    /** Help service alerts wait as jobs, not as rows. */
    private val cancelAlerts: () -> Unit,
) {
    fun start() {
        settings.addPairingListener { _, _ -> clean() }
        consent.addEndListener { if (it == ProtectionEnd.Kind.FINAL) clean() }
        // Learned before a restart, and perhaps not finished then.
        if (consent.removalReleased()) clean()
    }

    private fun clean() {
        runCatching { cancelAlerts() }
        scope.launch { deleteNow() }
    }

    internal suspend fun deleteNow() {
        // A row of the new pairing may be there already, so only what is not its own goes.
        val present = if (consent.removalReleased()) null else settings.ownerForNewRowSync()?.scope
        runCatching { db.pendingPingDao().run { if (present == null) clear() else deleteOtherScopes(present) } }
        // A new pairing and an unpairing remove these with the old one, in the same step.
        if (present == null) runCatching { settings.forgetWaitingUsage() }
        runCatching { db.usageEventDao().run { if (present == null) clear() else deleteOtherScopes(present) } }
        runCatching { db.pendingSearchDao().run { if (present == null) clear() else deleteOtherScopes(present) } }
        runCatching { db.commsEventDao().run { if (present == null) clear() else deleteOtherScopes(present) } }
    }
}
