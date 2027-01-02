package com.familyshield.agent.data

import com.familyshield.agent.data.db.CommsEventEntity
import com.familyshield.agent.data.db.PendingPingEntity
import com.familyshield.agent.data.db.UsageEventEntity
import java.nio.ByteBuffer
import java.security.MessageDigest

/**
 * The pairing ([scope], "childId:deviceId") and the settings period a waiting row was collected in, and [planVersion]: the
 * highest number of the family's plan that the phone had heard with "running" then (ADR-0099), null when it knew none.
 */
data class RowOwner(val scope: String, val consentPeriod: String?, val planVersion: Int? = null)

/** [readAt] is the [WaitingClock]'s value when the phone read the row, not the row's own time. */
fun PendingPingEntity.ownedBy(owner: RowOwner, readAt: Long) =
    copy(scanScope = owner.scope, consentPeriod = owner.consentPeriod, planVersion = owner.planVersion, readAt = readAt)
fun UsageEventEntity.ownedBy(owner: RowOwner, readAt: Long) =
    copy(scanScope = owner.scope, consentPeriod = owner.consentPeriod, planVersion = owner.planVersion, readAt = readAt)
fun CommsEventEntity.ownedBy(owner: RowOwner, readAt: Long) =
    copy(scanScope = owner.scope, consentPeriod = owner.consentPeriod, planVersion = owner.planVersion, readAt = readAt)

/**
 * The pairing as one number, for `agent_state`, which holds numbers only. The upload streams store it beside their
 * position ("read up to here"): another number there means that the position belongs to an earlier pairing.
 */
fun pairingMark(scope: String): Long =
    ByteBuffer.wrap(MessageDigest.getInstance("SHA-256").digest(scope.toByteArray(Charsets.UTF_8))).long
