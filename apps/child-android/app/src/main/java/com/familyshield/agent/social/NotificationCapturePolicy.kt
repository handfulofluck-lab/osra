package com.familyshield.agent.social

import android.app.Notification
import android.os.Bundle

/**
 * Plan 2.6, second half — the decisions a notification capture has to make, as a pure function.
 *
 * Android delivers the same notification over and over (every update), plus a group summary that
 * repeats its children, plus "3 new messages" placeholders, plus removals when the user swipes it
 * away or the sender deletes it. Scanning all of that would send the parent duplicate and empty
 * rows, so the judgement lives here where it can be tested case by case, and
 * [com.familyshield.agent.services.NotificationCaptureService] is the thin adapter that feeds it.
 *
 * [Snapshot] is the subset of `StatusBarNotification` this needs, as primitives: the unit suite has
 * no Robolectric, and a test that builds a snapshot is exactly as honest as one that builds the
 * platform object — the only unverified line is the field mapping in the adapter, which
 * `assembleDebug` and the hardware row cover.
 */
object NotificationCapturePolicy {

    /** The fields of a posted/removed notification that decide whether it is worth a scan. */
    data class Snapshot(
        val packageId: String,
        /** `StatusBarNotification.key` — stable for the same notification across updates. */
        val key: String,
        val isGroupSummary: Boolean = false,
        val groupKey: String? = null,
        val category: String? = null,
        val title: String? = null,
        val text: String? = null,
        val bigText: String? = null,
        /** `MessagingStyle` lines, oldest first, when the app used that style (WhatsApp does). */
        val messages: List<String?> = emptyList(),
        /**
         * The timestamp of each entry in [messages], same order and length when the platform supplies it.
         * Issue #1027: a burst updates one notification, so the only way to tell "already scanned" from
         * "new line" is the message's own time; an empty list means the entries carry none.
         */
        val messageTimesMs: List<Long?> = emptyList(),
        val messageSenders: List<String?> = emptyList(),
        val conversationTitle: String? = null,
        /** True when this snapshot came from `onNotificationRemoved`. */
        val isRemoved: Boolean = false,
        val postedAtMs: Long = 0L,
        /** #1642: Android user profile id (`0` = primary, `95`/`999` = Dual Messenger / Dual Apps clone). */
        val userId: Int = 0,
        /** #1708 / osra-security#147: stable `key:` or `uri:` identity from `EXTRA_MESSAGING_PERSON` (never display name). */
        val selfPersonId: String? = null,
        /** #1708 / osra-security#147: stable `key:` or `uri:` identity per MessagingStyle message from `sender_person`. */
        val messageSenderIds: List<String?> = emptyList(),
        /** #1708 / osra-security#147: true when a MessagingStyle message omits both `sender_person` and `sender` (documented self-message signal). */
        val messageExplicitSelf: List<Boolean> = emptyList(),
        /** #1708 / osra-security#147: true when the notification carries `EXTRA_MESSAGING_PERSON` or `EXTRA_SELF_DISPLAY_NAME`. */
        val hasMessagingSelf: Boolean = false,
    )

    /** One thing worth scanning: the app key the backend knows, the sender, and the newest line. */
    data class Capture(
        val appKey: String,
        val contact: String?,
        val text: String,
        val key: String,
        val postedAtMs: Long,
        val occurrenceId: String = "",
        /** #1642: Android user profile id (`0` = primary, `> 0` = second app copy). */
        val userId: Int = 0,
        /** #1708: verified direction from MessagingStyle self vs sender, or [Direction.UNKNOWN] when unconfirmed. */
        val direction: Direction = Direction.UNKNOWN,
        /** True when the live tracker already followed this text at this time, so this line is a further one. */
        val continuesTracked: Boolean = false,
    ) {
        val secondCopy: Boolean get() = userId > 0
    }

    fun occurrenceIdOf(capture: Capture): String =
        capture.occurrenceId.ifBlank {
            if (capture.userId == 0) "${capture.key}:${capture.postedAtMs}" else "u${capture.userId}:${capture.key}:${capture.postedAtMs}"
        }

    /** One `EXTRA_MESSAGES` entry as the adapter hands it over: the line, its time, sender label, stable identity and explicit-self bit. */
    data class Entry(
        val text: CharSequence?,
        val atMs: Long?,
        val sender: CharSequence? = null,
        val senderId: String? = null,
        val isExplicitSelf: Boolean = false,
    )

    /**
     * #1708 / osra-security#147: extracts a stable, comparable identity from an Android [android.app.Person]
     * (`key:` or `uri:`). Display names are explicitly ignored because different people can share a name.
     */
    @Suppress("NewApi")
    internal fun stablePersonId(person: android.app.Person?): String? {
        if (person == null || android.os.Build.VERSION.SDK_INT < 28) return null
        val key = person.key?.trim()?.takeIf { it.isNotEmpty() }
        if (key != null) return "key:$key"
        val uri = person.uri?.trim()?.takeIf { it.isNotEmpty() }
        if (uri != null) return "uri:$uri"
        return null
    }

    /**
     * Issue #1027, review finding (Codex, on #1032): the platform fills `EXTRA_MESSAGES` with
     * `Notification.MessagingStyle.Message.getMessagesFromBundleArray(...)` — a `Parcelable[]` of `Bundle`s,
     * the line under `"text"` and its time under `"time"` — while `NotificationCompat` callers put an
     * `ArrayList<Bundle>` and pre-MessagingStyle senders put plain `CharSequence`s. Every one of those shapes
     * arrives here. A shape nobody handles does not fail loudly: the caller falls back to the
     * `bigText`, which is the exact bug this issue fixes, so the shapes are enumerated rather than guessed.
     */
    fun entriesOf(raw: Any?): List<Entry> = when (raw) {
        // Parcelable[] from the platform, and ArrayList from NotificationCompat: same items, two containers.
        is Array<*> -> raw.mapNotNull(::entryOf)
        is List<*> -> raw.mapNotNull(::entryOf)
        else -> emptyList()
    }

    @Suppress("DEPRECATION")
    private fun entryOf(item: Any?): Entry? = when (item) {
        null -> null
        is Notification.MessagingStyle.Message -> {
            val person = if (android.os.Build.VERSION.SDK_INT >= 28) item.senderPerson else null
            val legacySender = item.sender
            Entry(
                text = item.text,
                atMs = item.timestamp.takeIf { it > 0L },
                sender = person?.name ?: legacySender,
                senderId = stablePersonId(person),
                isExplicitSelf = person == null && legacySender == null,
            )
        }
        is Bundle -> {
            val person = senderPersonOf(item)
            val legacySender = item.getCharSequence(KEY_SENDER)
            Entry(
                text = item.getCharSequence(KEY_TEXT),
                atMs = item.getLong(KEY_TIME).takeIf { it > 0L },
                sender = person?.name ?: legacySender,
                senderId = stablePersonId(person),
                isExplicitSelf = person == null && legacySender == null,
            )
        }
        is CharSequence -> Entry(item, null)
        else -> null
    }

    @Suppress("DEPRECATION")
    private fun senderPersonOf(bundle: Bundle): android.app.Person? = when {
        android.os.Build.VERSION.SDK_INT >= 33 ->
            bundle.getParcelable(KEY_SENDER_PERSON, android.app.Person::class.java)
        android.os.Build.VERSION.SDK_INT >= 28 ->
            bundle.getParcelable(KEY_SENDER_PERSON) as? android.app.Person
        else -> null
    }

    /** The keys `Notification.MessagingStyle.Message.getBundle()` writes; not part of the public SDK. */
    private const val KEY_TEXT = "text"
    private const val KEY_TIME = "time"
    private const val KEY_SENDER = "sender"
    private const val KEY_SENDER_PERSON = "sender_person"

    /**
     * Returns the capture to enqueue, or null when the notification carries nothing to scan.
     *
     * The order of the checks is the point: a cheap identity check first (is the app monitored at
     * all), then the structural ones (removal, group summary), then the text extraction, so a
     * "3 new messages" summary never reaches the queue even if its wording changes.
     */
    fun decide(snapshot: Snapshot): Capture? {
        val appKey = MonitoredApps.appKeyFor(snapshot.packageId) ?: return null
        if (snapshot.isRemoved) return null
        // A group summary repeats its children's text — enqueuing it too is how a parent gets two
        // alerts for one message, which is the failure mode this whole class exists to prevent.
        if (snapshot.isGroupSummary) return null
        if (isKnownNonMessage(snapshot, appKey)) return null
        val (contact, body) = ScanQueuePolicy.fromNotification(
            snapshot.title,
            snapshot.text,
            snapshot.bigText,
            // Snapshot keeps primitives (it is built from a Bundle in an Android-free unit suite);
            // fromNotification takes CharSequence, so the upcast is explicit rather than positional.
            snapshot.messages.map { it as CharSequence? },
        ) ?: return null
        val lastIndex = snapshot.messages.lastIndex
        val lastSenderId = if (lastIndex >= 0) snapshot.messageSenderIds.getOrNull(lastIndex) else null
        val lastExplicitSelf = if (lastIndex >= 0) snapshot.messageExplicitSelf.getOrNull(lastIndex) == true else false
        return Capture(
            appKey = appKey,
            contact = contact,
            text = body,
            key = snapshot.key,
            postedAtMs = snapshot.postedAtMs,
            userId = snapshot.userId,
            direction = directionFor(snapshot, lastSenderId, lastExplicitSelf),
        )
    }

    /**
     * Issue #1027 security review (`osra-security#73`): **scope is decided before any state is kept.**
     *
     * [BurstTracker] remembers message-derived occurrence IDs, so it must never see a line the parent has not
     * designated. A conversation title is the explicit authorization scope when present; otherwise each message
     * sender (or the notification title fallback) is authorized independently. Only the authorized snapshot reaches
     * [BurstTracker.newCaptures]. Output attribution remains sender-first in [contactFor].
     * A removal releases the key instead of returning early, so a chat the parent de-scopes does not leave
     * its text behind for the life of the service.
     *
     * Pure, with the gate injected, so the ordering itself is a testable claim rather than a line in the
     * service that a reviewer has to trust.
     */
    fun capturesFor(
        snapshot: Snapshot,
        tracker: BurstTracker,
        monitoringEnabled: (appKey: String) -> Boolean = { true },
        eligible: (appKey: String, contact: String?) -> Boolean,
    ): List<Capture> {
        val appKey = MonitoredApps.appKeyFor(snapshot.packageId) ?: return emptyList()
        if (snapshot.isRemoved) {
            tracker.forget(snapshot.key, snapshot.userId)
            return emptyList()
        }
        if (isKnownNonMessage(snapshot, appKey)) return emptyList()
        if (snapshot.isGroupSummary) return emptyList()
        if (ScanQueuePolicy.isPresenceTitle(snapshot.title) && !hasChatIdentity(snapshot)) return emptyList()
        // Issue #1035: a parent's per-app OFF stops the scan *and* releases what this notification left behind,
        // so turning an app off cannot leave its text in memory until the tracker's lifetime runs out.
        if (!monitoringEnabled(appKey)) {
            tracker.forget(snapshot.key, snapshot.userId)
            return emptyList()
        }
        val authorized = authorizedSnapshot(snapshot, appKey, eligible) ?: return emptyList()
        return tracker.newCaptures(authorized)
    }

    private fun isKnownNonMessage(snapshot: Snapshot, appKey: String): Boolean =
        appKey == "whatsapp" && snapshot.category in WHATSAPP_NON_MESSAGE_CATEGORIES

    private val WHATSAPP_NON_MESSAGE_CATEGORIES = setOf(
        Notification.CATEGORY_CALL,
        Notification.CATEGORY_MISSED_CALL,
        Notification.CATEGORY_PROGRESS,
        Notification.CATEGORY_SERVICE,
        Notification.CATEGORY_STATUS,
        Notification.CATEGORY_SYSTEM,
        Notification.CATEGORY_TRANSPORT,
    )

    private fun authorizedSnapshot(
        snapshot: Snapshot,
        appKey: String,
        eligible: (appKey: String, contact: String?) -> Boolean,
    ): Snapshot? {
        if (snapshot.messages.isEmpty()) {
            return snapshot.takeIf { eligible(appKey, authorizationContactFor(snapshot, null)) }
        }
        val authorizationScopes = snapshot.messages.indices.map { index ->
            authorizationContactFor(snapshot, snapshot.messageSenders.getOrNull(index))
        }
        val allowedIndices = authorizationScopes.indices.filter { index ->
            eligible(appKey, authorizationScopes[index])
        }
        if (allowedIndices.isEmpty()) return null
        val notificationScope = authorizationContactFor(snapshot, null)
        val summaryAuthorized = allowedIndices.size == authorizationScopes.size &&
            authorizationScopes.all { it == notificationScope }
        val authorized = if (allowedIndices.size == snapshot.messages.size) {
            snapshot
        } else {
            snapshot.copy(
                messages = allowedIndices.map { snapshot.messages[it] },
                messageTimesMs = allowedIndices.map { snapshot.messageTimesMs.getOrNull(it) },
                messageSenders = allowedIndices.map { snapshot.messageSenders.getOrNull(it) },
                messageSenderIds = allowedIndices.map { snapshot.messageSenderIds.getOrNull(it) },
                messageExplicitSelf = allowedIndices.map { snapshot.messageExplicitSelf.getOrNull(it) == true },
            )
        }
        return if (summaryAuthorized) authorized else authorized.copy(text = null, bigText = null)
    }

    private fun hasChatIdentity(snapshot: Snapshot): Boolean =
        !snapshot.conversationTitle.isNullOrBlank() || snapshot.messageSenders.any { !it.isNullOrBlank() }

    private fun authorizationContactFor(snapshot: Snapshot, sender: String?): String? =
        ScanQueuePolicy.contactOf(snapshot.conversationTitle)
            ?: ScanQueuePolicy.contactOf(sender)
            ?: ScanQueuePolicy.contactOf(snapshot.title)

    private fun contactFor(snapshot: Snapshot, sender: String?): String? =
        ScanQueuePolicy.contactOf(sender)
            ?: ScanQueuePolicy.contactOf(snapshot.conversationTitle)
            ?: ScanQueuePolicy.contactOf(snapshot.title)

    /**
     * #1708 / osra-security#147: positive-only direction for a notification line across all 14 monitored apps.
     *
     * - Returns [Direction.OUTBOUND] when Android's documented `MessagingStyle.Message` null-sender self
     *   signal is present on a `MessagingStyle` notification (`isExplicitSelf` && `hasMessagingSelf` / `selfPersonId`).
     * - Returns [Direction.OUTBOUND] / [Direction.INBOUND] when BOTH [Snapshot.selfPersonId] and the message's
     *   [senderId] carry comparable stable `Person` identities in the same scheme (`key:` vs `key:` or `uri:` vs `uri:`).
     * - Never compares display names: a display-name-only, missing, or incomparable identity returns [Direction.UNKNOWN]
     *   while leaving scanning enabled.
     */
    internal fun directionFor(
        snapshot: Snapshot,
        senderId: String?,
        isExplicitSelf: Boolean,
    ): Direction {
        if (isExplicitSelf && (snapshot.hasMessagingSelf || !snapshot.selfPersonId.isNullOrBlank())) {
            return Direction.OUTBOUND
        }
        val selfId = snapshot.selfPersonId?.trim()?.takeIf { it.isNotEmpty() } ?: return Direction.UNKNOWN
        val cleanSenderId = senderId?.trim()?.takeIf { it.isNotEmpty() } ?: return Direction.UNKNOWN
        val selfScheme = selfId.substringBefore(':', "")
        val senderScheme = cleanSenderId.substringBefore(':', "")
        if (selfScheme.isEmpty() || selfScheme != senderScheme) return Direction.UNKNOWN
        return if (cleanSenderId == selfId) Direction.OUTBOUND else Direction.INBOUND
    }

    /**
     * Issue #1027: the stateful half of the capture decision — which lines of a notification have already been
     * scanned. A WhatsApp burst updates **one** notification and Android re-delivers it on every update, so the
     * service needs to answer "what is new in this notification?" rather than "what does it say now?".
     *
     * Kept separate from the pure policy so it can be tested without Android, and kept in the service instance
     * rather than in a singleton so a process death simply re-reads the current notification (at worst one line
     * is scanned twice; the queue's content-hash dedupe still drops the repeat).
     *
     * **Bounded on purpose** (`osra-security#73`): an entry holds message-derived state, so its lifetime is capped by
     * [ttlMs], its total size by [maxKeys] keys and [maxLinesPerKey] signed occurrences, and both are enforced on every
     * call rather than only on removal — a notification the user swipes away may never produce a removal at all.
     */
    class BurstTracker(
        private val maxLinesPerKey: Int = 64,
        private val maxKeys: Int = 32,
        private val ttlMs: Long = 10 * 60 * 1000L,
        private val clock: () -> Long = System::currentTimeMillis,
    ) {

        private data class Seen(
            val lastAtMs: Long,
            val touchedAtMs: Long,
            val occurrences: ArrayDeque<Occurrence>,
            /** The next ordinal per (time, text) for lines at or after [lastAtMs]; older lines are never fresh again. */
            val nextOrdinals: Map<Pair<Long, String>, Long> = emptyMap(),
        )

        private data class Occurrence(
            val occurrenceId: String,
            val atMs: Long? = null,
            val textSignature: String? = null,
            val identity: LineIdentity? = null,
        )

        private data class LineIdentity(
            val contact: String?,
            val senderId: String?,
            val direction: Direction,
        )

        /** Insertion order is touch order: the least recently touched key is the first one. */
        private val seen = LinkedHashMap<String, Seen>()

        /** How many notifications currently hold state; the tests assert this returns to zero. */
        val trackedKeys: Int get() = seen.size

        /** Release everything this notification produced; called on removal and available to the service. */
        fun forget(key: String, userId: Int = 0) {
            seen.remove(trackerKey(key, userId))
        }

        private fun trackerKey(key: String, userId: Int): String =
            if (userId == 0) key else "u$userId:$key"

        /** Every line of [snapshot] that has not been scanned yet, oldest first. */
        fun newCaptures(snapshot: Snapshot): List<Capture> {
            prune()
            val appKey = MonitoredApps.appKeyFor(snapshot.packageId) ?: return emptyList()
            if (snapshot.isRemoved) return emptyList()
            if (snapshot.isGroupSummary) return emptyList()

            val lines = linesOf(snapshot)
            if (lines.isEmpty()) return emptyList()

            val stateKey = trackerKey(snapshot.key, snapshot.userId)
            val state = seen[stateKey]
            if (lines.any { it.atMs != null }) {
                return newTimestampedCaptures(snapshot, stateKey, state, lines, appKey)
            }

            // No timestamps on this platform path: compare occurrence ids, so repeated text at a new
            // position is not mistaken for a redraw. Bounded, so a chatty thread cannot grow the map.
            val indexedLines = lines.withIndex()
            val fresh = indexedLines.filter { line ->
                state?.occurrences?.any { it.occurrenceId == occurrenceId(snapshot, line.index) } != true
            }
            if (fresh.isEmpty()) return emptyList()

            val lastAt = lines.mapNotNull { it.atMs }.maxOrNull() ?: state?.lastAtMs ?: 0L
            val occurrences = state?.occurrences ?: ArrayDeque()
            fresh.forEach { line ->
                if (occurrences.size >= maxLinesPerKey) occurrences.removeFirst()
                occurrences.addLast(Occurrence(occurrenceId = occurrenceId(snapshot, line.index)))
            }
            remember(
                stateKey,
                Seen(
                    lastAtMs = lastAt,
                    touchedAtMs = clock(),
                    occurrences = occurrences,
                    nextOrdinals = state?.nextOrdinals.orEmpty(),
                ),
            )

            return fresh.map { indexed ->
                Capture(
                    appKey = appKey,
                    contact = contactFor(snapshot, indexed.value.sender),
                    text = indexed.value.text,
                    key = snapshot.key,
                    postedAtMs = indexed.value.atMs ?: snapshot.postedAtMs,
                    occurrenceId = occurrenceId(snapshot, indexed.index),
                    userId = snapshot.userId,
                    direction = directionFor(snapshot, indexed.value.senderId, indexed.value.isExplicitSelf),
                )
            }
        }

        private data class Line(
            val text: String,
            val atMs: Long?,
            val sender: String?,
            val senderId: String? = null,
            val isExplicitSelf: Boolean = false,
        )

        private data class TimestampedLine(
            val text: String,
            val atMs: Long,
            val textSignature: String,
            val identity: LineIdentity,
        )

        private fun newTimestampedCaptures(
            snapshot: Snapshot,
            stateKey: String,
            state: Seen?,
            lines: List<Line>,
            appKey: String,
        ): List<Capture> {
            val current = lines.mapNotNull { line ->
                val atMs = line.atMs ?: return@mapNotNull null
                TimestampedLine(
                    text = line.text,
                    atMs = atMs,
                    textSignature = ConversationCapturePolicy.occurrenceSignature(line.text),
                    identity = LineIdentity(
                        contact = contactFor(snapshot, line.sender),
                        senderId = line.senderId?.trim()?.takeIf { it.isNotEmpty() },
                        direction = directionFor(snapshot, line.senderId, line.isExplicitSelf),
                    ),
                )
            }
            val previous = state?.occurrences?.filter { it.atMs != null }.orEmpty()
            val overlap = longestSuffixPrefixOverlap(previous, current)
            val lastAt = state?.lastAtMs ?: 0L
            val knownOrdinals = state?.nextOrdinals.orEmpty()
            val nextOrdinals = LinkedHashMap(knownOrdinals)
            val resolved = current.mapIndexed { index, line ->
                if (index < overlap) {
                    previous[previous.size - overlap + index]
                } else {
                    val group = line.atMs to line.textSignature
                    val ordinal = nextOrdinals[group] ?: 0L
                    nextOrdinals[group] = ordinal + 1L
                    val occurrence = Occurrence(
                        occurrenceId = timestampedOccurrenceId(snapshot, line, ordinal),
                        atMs = line.atMs,
                        textSignature = line.textSignature,
                        identity = line.identity,
                    )
                    occurrence
                }
            }
            val unmatchedSuffix = resolved.zip(current).drop(overlap)
            // The matched prefix is already seen. Newer and same-timestamp suffix occurrences are fresh;
            // older suffix occurrences are scroll-back. Without timestamped history, admit as before.
            val fresh = if (previous.isEmpty()) {
                unmatchedSuffix
            } else {
                unmatchedSuffix.filter { it.second.atMs >= lastAt }
            }
            if (fresh.isEmpty()) return emptyList()

            val occurrences = ArrayDeque<Occurrence>()
            resolved.forEach { occurrence ->
                if (occurrences.size >= maxLinesPerKey) occurrences.removeFirst()
                occurrences.addLast(occurrence)
            }
            val newestAt = maxOf(lastAt, current.maxOf { it.atMs })
            remember(
                stateKey,
                Seen(
                    lastAtMs = newestAt,
                    touchedAtMs = clock(),
                    occurrences = occurrences,
                    nextOrdinals = nextOrdinals.filterKeys { it.first >= newestAt },
                ),
            )

            return fresh.map { (occurrence, line) ->
                Capture(
                    appKey = appKey,
                    contact = line.identity.contact,
                    text = line.text,
                    key = snapshot.key,
                    postedAtMs = line.atMs,
                    occurrenceId = occurrence.occurrenceId,
                    userId = snapshot.userId,
                    direction = line.identity.direction,
                    continuesTracked = (line.atMs to line.textSignature) in knownOrdinals,
                )
            }
        }

        private fun longestSuffixPrefixOverlap(
            previous: List<Occurrence>,
            current: List<TimestampedLine>,
        ): Int {
            for (size in minOf(previous.size, current.size) downTo 1) {
                val previousOffset = previous.size - size
                if ((0 until size).all { index ->
                        val old = previous[previousOffset + index]
                        val new = current[index]
                        old.atMs == new.atMs &&
                            old.textSignature == new.textSignature &&
                            identitiesMatch(old.identity, new.identity)
                    }
                ) {
                    return size
                }
            }
            return 0
        }

        private fun identitiesMatch(previous: LineIdentity?, current: LineIdentity): Boolean {
            if (previous == null) return true
            if (previous.contact != current.contact) return false
            if (previous.senderId != null && current.senderId != null && previous.senderId != current.senderId) return false
            return previous.direction == Direction.UNKNOWN || current.direction == Direction.UNKNOWN ||
                previous.direction == current.direction
        }

        private fun occurrenceId(snapshot: Snapshot, index: Int): String {
            val line = linesOf(snapshot)[index]
            val prefix = trackerKey(snapshot.key, snapshot.userId)
            return "$prefix:fallback:$index:${ConversationCapturePolicy.occurrenceSignature(line.text)}"
        }

        private fun timestampedOccurrenceId(snapshot: Snapshot, line: TimestampedLine, ordinal: Long): String =
            NotificationLineMarks.id(
                group = "${trackerKey(snapshot.key, snapshot.userId)}:${line.atMs}:${line.textSignature}",
                mark = NotificationLineMarks.Mark(line.identity.direction, ordinal),
            )

        /** Drops entries older than [ttlMs]; called on every access so an idle key cannot outlive its use. */
        private fun prune() {
            val cutoff = clock() - ttlMs
            seen.entries.removeAll { it.value.touchedAtMs < cutoff }
        }

        /** Records [value] as the most recently touched key and evicts the oldest when over [maxKeys]. */
        private fun remember(key: String, value: Seen) {
            seen.remove(key)
            seen[key] = value
            while (seen.size > maxKeys) {
                val oldest = seen.keys.firstOrNull() ?: return
                seen.remove(oldest)
            }
        }

        /**
         * The message entries, with their timestamps when the notification carries them, falling back to the
         * `bigText`/`text` lines for apps that do not use MessagingStyle. [ScanQueuePolicy.cleanText]
         * drops placeholders line by line, which is the difference from the old behaviour: a burst whose newest
         * line was "3 new messages" used to hide the real messages behind it.
         */
        private fun linesOf(snapshot: Snapshot): List<Line> {
            val fromMessages = snapshot.messages.flatMapIndexed { index, raw ->
                ScanQueuePolicy.textLines(raw).mapNotNull(ScanQueuePolicy::cleanText).map { text ->
                    Line(
                        text = text,
                        atMs = snapshot.messageTimesMs.getOrNull(index),
                        sender = snapshot.messageSenders.getOrNull(index),
                        senderId = snapshot.messageSenderIds.getOrNull(index),
                        isExplicitSelf = snapshot.messageExplicitSelf.getOrNull(index) == true,
                    )
                }
            }
            if (fromMessages.isNotEmpty()) return fromMessages
            val bigTextLines = ScanQueuePolicy.textLines(snapshot.bigText).mapNotNull(ScanQueuePolicy::cleanText)
            val fallback = if (bigTextLines.isNotEmpty()) {
                bigTextLines
            } else {
                ScanQueuePolicy.textLines(snapshot.text).mapNotNull(ScanQueuePolicy::cleanText)
            }
            return fallback.map { Line(it, null, null) }
        }
    }
}
