package com.familyshield.agent.data.db

import androidx.room.Entity
import androidx.room.PrimaryKey

/** A location sample that has not yet been uploaded to the backend. */
@Entity(tableName = "pending_pings")
data class PendingPingEntity(
    @PrimaryKey(autoGenerate = true) val id: Long = 0,
    val lat: Double,
    val lng: Double,
    val accuracyM: Float,
    val timestamp: Long,
)

/** A foreground-app transition observed by the accessibility service. */
@Entity(tableName = "usage_events")
data class UsageEventEntity(
    @PrimaryKey(autoGenerate = true) val id: Long = 0,
    val packageId: String,
    val timestamp: Long,
)

/** Single-row key/value long store for aggregation watermarks. */
@Entity(tableName = "agent_state")
data class AgentStateEntity(
    @PrimaryKey val key: String,
    val valueLong: Long,
)

/** A call or SMS event that has not yet been uploaded (Feature #6). */
@Entity(tableName = "comms_events")
data class CommsEventEntity(
    @PrimaryKey(autoGenerate = true) val id: Long = 0,
    /** call | sms. */
    val type: String,
    /**
     * The call log's number, or — for a WhatsApp call (roadmap 4.5) — the contact name WhatsApp gave us.
     * WhatsApp never shows a number, so the name is the only identity there is; the parent app renders this
     * field as the row's label.
     *
     * **When [source] is `whatsapp` this is a name, never a number, and nothing may treat it as one:** no
     * normalising, dialling or allowlist-matching, because `"Mama 2"` normalises to `"2"` and would either be
     * dialled or matched against a stranger's digits (Claude, #532 review). `CommsLogger.recordCall` never
     * reaches `maybeAlertUnknownContact`, and that must stay true.
     */
    val number: String,
    /** incoming | outgoing | missed | unknown | other. */
    val direction: String,
    /**
     * Seconds, or **null when the length is not known** — a WhatsApp call that was never answered has none,
     * and `0` would read as a call that connected and ended instantly. Nullable since room version 4.
     */
    val durationSec: Int? = null,
    /** SMS body preview (capped at 120 chars), null for calls. */
    val bodyPreview: String? = null,
    val timestamp: Long,
    /** `whatsapp` for a call read from its notifications; null for a row the call log wrote (roadmap 4.5). */
    val source: String? = null,
    /** True when [durationSec] was measured from notifications rather than timed, so the screen says "about". */
    val durationApprox: Boolean = false,
)

/**
 * Plan 2.6: a redacted social capture waiting to be scanned by the server. Rows survive a process
 * kill, a reboot and an offline stretch; [attempts] counts failed POSTs so a poison row is dropped
 * instead of blocking the queue (see [com.familyshield.agent.social.ScanQueuePolicy]).
 */
@Entity(tableName = "pending_scans")
data class PendingScanEntity(
    @PrimaryKey(autoGenerate = true) val id: Long = 0,
    val app: String,
    val contact: String?,
    val text: String,
    /** screen | notification — where the text came from. */
    val source: String,
    val createdAt: Long,
    val attempts: Int = 0,
    val contactUncertain: Boolean = false,
    /** #1642: true when captured from a Dual Messenger / Dual Apps clone profile (userId > 0). */
    val secondCopy: Boolean = false,
    /** #1708: "inbound" | "outbound" when verified, or null when direction could not be confirmed. */
    val direction: String? = null,
    /** enrollment scope ("childId:deviceId") binding queued rows to one confirmed pairing. */
    val scanScope: String? = null,
    /**
     * ADR-0096: the line of an open chat may have been read before, but not before this moment on the
     * [com.familyshield.agent.data.WaitingClock]. 0: no such moment is known. Empty: it notifies as usual.
     */
    val maybeReadSince: Long? = null,
    /** The message's own time from its app, by the ordinary clock. Empty when the app gave none. */
    val writtenAt: Long? = null,
)

/**
 * #1435: durable crash-consistent occurrence ledger stored in the same Room database as
 * [CommsEventEntity] and [PendingScanEntity]. Written atomically inside the same SQLite
 * transaction as the row insert, preventing duplicate Insights rows and permanent suppression of
 * unique SMS/timestamped-notification occurrences after flush. Screen/fallback redraw suppression
 * is tracker-owned; death between durable admission and state commitment may deliberately re-admit.
 * Stores only opaque stage/occurrence keys (never message text or phone numbers).
 */
@Entity(tableName = "sms_harvest_occurrences", primaryKeys = ["stage", "occurrenceId"])
data class SmsHarvestOccurrenceEntity(
    /** "insights" | "scan". */
    val stage: String,
    val occurrenceId: String,
    val committedAtMs: Long,
)
