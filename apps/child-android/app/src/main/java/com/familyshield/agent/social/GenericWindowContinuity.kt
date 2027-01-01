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

    /** What the last read of an app showed, to see whether the next one without a name is still the same chat. */
    private data class Page(val windowId: Int?, val generation: Long?, val lines: List<String>, val visit: Long?)

    /** [id] keeps chats without a name apart; [linked] is false when this page can't be the chat read before it. */
    data class Visit(val id: Long?, val linked: Boolean)

    private val lastPages = HashMap<String, Page>()
    private var visits = 0L

    /**
     * #2549: a chat whose name is not known is never taken for another one. The page itself has to show that the same
     * chat goes on: the same lines, the same lines with new ones below, or the page moved up or down with at
     * least two lines still there. Two pages that only end alike are two chats. Otherwise it is a new visit and all
     * its lines are new.
     */
    fun visit(packageId: String, userId: Int, windowId: Int?, generation: Long?, named: Boolean, lines: List<String>): Visit {
        val key = "$packageId\u0000$userId"
        val before = lastPages[key]
        if (named) {
            lastPages[key] = Page(windowId, generation, lines, visit = null)
            return Visit(before?.visit, linked = true)
        }
        val sameWindow = before?.takeIf { it.windowId == windowId }
        val sameChat = sameWindow != null && sameWindow.generation == generation && goesOn(sameWindow, lines)
        val id = sameWindow?.visit?.takeIf { sameChat } ?: ++visits
        lastPages[key] = Page(windowId, generation, lines, id)
        // After a window change the tracker has its own, stricter rule for the same page (#1721).
        return Visit(id, linked = sameChat || (sameWindow != null && sameWindow.generation != generation))
    }

    private fun goesOn(page: Page, now: List<String>): Boolean {
        val before = page.lines
        if (before.isEmpty() || now.isEmpty()) return false
        if (now == before) return true
        // One line says little. It counts only right after the name was still on the page (#1721).
        if (before.size == 1) return page.visit == null && now.first() == before.first()
        // The page grew at the bottom, or new lines came and old ones left at the top.
        return movedOn(before, now) || movedOn(now, before)
    }

    /** At least two lines at the end of [upper] are the first ones of [lower]. */
    private fun movedOn(upper: List<String>, lower: List<String>): Boolean =
        (minOf(upper.size, lower.size) downTo 2).any { n -> upper.takeLast(n) == lower.take(n) }

    fun newCaptures(
        appKey: String,
        packageId: String,
        userId: Int,
        windowId: Int?,
        contact: String?,
        messages: List<String>,
        windowGeneration: Long?,
        allowWindowLink: Boolean,
        anonymousVisit: Long? = windowGeneration,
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
            anonymousVisit = anonymousVisit,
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
        anonymousVisit: Long? = windowGeneration,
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
            anonymousVisit = anonymousVisit,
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
        lastPages.clear()
        tracker.clear()
    }
}
