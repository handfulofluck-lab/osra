package com.familyshield.agent.social

/**
 * Non-WhatsApp open-chat continuity. The shared [ConversationCapturePolicy.SeenTracker] owns both the
 * active-visit bridge and the bounded persistent occurrence state, so a process restart cannot turn an
 * old viewport into a new scan while an appended repeat still receives a fresh occurrence ID.
 */
internal class GenericWindowContinuity(
    private val tracker: ConversationCapturePolicy.SeenTracker,
) {
    constructor(elapsedRealtimeMs: () -> Long) : this(
        ConversationCapturePolicy.SeenTracker(monotonicClock = elapsedRealtimeMs),
    )

    fun newCaptures(
        appKey: String,
        packageId: String,
        userId: Int,
        windowId: Int?,
        contact: String?,
        messages: List<String>,
        windowGeneration: Long?,
        allowWindowLink: Boolean,
    ): List<ConversationCapturePolicy.Capture> {
        if (messages.isEmpty()) return emptyList()
        val conversation = ConversationCapturePolicy.Conversation(
            contact = contact,
            messages = messages,
            directions = List(messages.size) { Direction.UNKNOWN },
            windowId = windowId,
        )
        return tracker.newCaptures(
            appKey = appKey,
            conversation = conversation,
            packageId = packageId,
            userId = userId,
            windowGeneration = windowGeneration,
            allowWindowLink = allowWindowLink,
        )
    }

    suspend fun newCapturesDurable(
        appKey: String,
        packageId: String,
        userId: Int,
        windowId: Int?,
        contact: String?,
        messages: List<String>,
        windowGeneration: Long?,
        allowWindowLink: Boolean,
        expectedVersion: Long? = null,
        admit: suspend (ConversationCapturePolicy.Capture) -> Boolean,
    ): List<ConversationCapturePolicy.Capture> {
        if (messages.isEmpty()) return emptyList()
        val conversation = ConversationCapturePolicy.Conversation(
            contact = contact,
            messages = messages,
            directions = List(messages.size) { Direction.UNKNOWN },
            windowId = windowId,
        )
        return tracker.newCapturesDurable(
            appKey = appKey,
            conversation = conversation,
            packageId = packageId,
            userId = userId,
            windowGeneration = windowGeneration,
            allowWindowLink = allowWindowLink,
            expectedVersion = expectedVersion,
            admit = admit,
        )
    }

    fun filterOccurrences(
        appKey: String,
        packageId: String,
        userId: Int,
        windowId: Int?,
        contact: String?,
        occurrences: List<Pair<String, String>>,
        windowGeneration: Long?,
        allowWindowLink: Boolean,
    ): List<Pair<String, String>> = newCaptures(
        appKey = appKey,
        packageId = packageId,
        userId = userId,
        windowId = windowId,
        contact = contact,
        messages = occurrences.map { it.second },
        windowGeneration = windowGeneration,
        allowWindowLink = allowWindowLink,
    ).map { it.occurrenceId to it.text }

    fun invalidateWindowLinks(packageId: String, userId: Int = 0) {
        tracker.invalidateWindowLinks(packageId, userId)
    }

    fun forgetApp(appKey: String) {
        tracker.forgetApp(appKey)
    }

    fun retainOnly(enabled: (String) -> Boolean) {
        tracker.retainOnly(enabled)
    }

    fun clear() {
        tracker.clear()
    }
}
