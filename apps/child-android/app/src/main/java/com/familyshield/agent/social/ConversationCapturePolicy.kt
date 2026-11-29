package com.familyshield.agent.social

/** Recognised WhatsApp conversation rows and bounded occurrence tracking for visible bubbles. */
internal object ConversationCapturePolicy {
    const val MAX_MESSAGES_PER_EVENT: Int = 20
    private const val MAX_OCCURRENCE_SIGNATURES: Int = 128

    data class VisibleNode(
        val text: String?,
        val viewIdResourceName: String,
        val className: String,
        val isEditable: Boolean,
        val isFocused: Boolean,
        val parentViewIdResourceName: String = "",
        val conversationRowKey: String? = null,
        /** AccessibilityNodeInfo.windowId; header and every captured row must share it (#1305 item 6). */
        val windowId: Int = -1,
    )

    data class Conversation(
        val contact: String?,
        val messages: List<String>,
        val directions: List<Direction?> = emptyList(),
        /**
         * #1305 item 6: true only when this one snapshot names its chat unambiguously: exactly one top-bar
         * title, every row in the header's window, no in-chat search or selection mode, and a title that is
         * not a bare phone number. False never drops a line; it marks it "chat name not certain".
         */
        val identityCertain: Boolean = false,
    )
    data class Capture(
        val appKey: String,
        val contact: String?,
        val text: String,
        val occurrenceId: String,
        val direction: Direction? = null,
        val verifiedChatKey: String? = null,
    )

    fun parse(nodes: List<VisibleNode>, packageId: String = "com.whatsapp"): Conversation? {
        if (nodes.isEmpty()) return null
        val hasHeader = nodes.any { matches(it.viewIdResourceName, "conversation_contact_name", packageId) }
        val hasMessageRow = nodes.any { matches(it.viewIdResourceName, "conversation_text_row", packageId) }
        if (!hasHeader || !hasMessageRow) return null
        val headers = nodes.filter { matches(it.viewIdResourceName, "conversation_contact_name", packageId) }
        val contact = headers.firstOrNull()?.text?.trim()?.takeIf { it.isNotEmpty() }
        val messageRows = nodes.filter {
            matches(it.viewIdResourceName, "message_text", packageId) &&
                matches(it.parentViewIdResourceName, "conversation_text_row", packageId) &&
                !it.isEditable && !it.isFocused && !it.text.isNullOrBlank()
        }.map { it to it.text!!.trim() }.filter { !isNoise(it.second) }.takeLast(MAX_MESSAGES_PER_EVENT)
        if (messageRows.isEmpty()) return null
        val header = headers.singleOrNull()
        val identityCertain = header != null &&
            contact != null &&
            !looksLikePhoneNumber(contact) &&
            messageRows.all { (node, _) -> node.windowId == header.windowId } &&
            nodes.none { isSearchOrSelectionMode(it) }
        return Conversation(
            contact = contact,
            messages = messageRows.map { it.second },
            directions = messageRows.map { (node, _) -> directionFor(node.conversationRowKey, nodes, packageId) },
            identityCertain = identityCertain,
        )
    }

    /** An unsaved number in the top bar is not a certain chat name (Karim 29 Nov). */
    fun looksLikePhoneNumber(title: String): Boolean =
        PHONE_TITLE.matches(title.trim()) && title.count { it.isDigit() } >= 6

    private val PHONE_TITLE = Regex("^[+\\d\\s\\-().\\u200e\\u200f\\u202a-\\u202e]{6,}$")

    /** In-chat search or long-press selection: the top bar no longer names the chat reliably. */
    private fun isSearchOrSelectionMode(node: VisibleNode): Boolean {
        val id = node.viewIdResourceName.substringAfter(":id/", "")
        if (id.isEmpty()) return false
        if (node.isEditable && id.contains("search")) return true
        return id.startsWith("action_mode") || id == "search_holder" || id == "search_src_text"
    }

    private fun directionFor(rowKey: String?, nodes: List<VisibleNode>, packageId: String): Direction? {
        if (rowKey == null) return null
        val row = nodes.filter { it.conversationRowKey == rowKey }
        val hasDate = row.any {
            matches(it.viewIdResourceName, "date", packageId) && !it.text.isNullOrBlank()
        }
        if (!hasDate) return null
        val hasStatus = row.any {
            matches(it.viewIdResourceName, "status", packageId) && it.className == "android.widget.ImageView"
        }
        return if (hasStatus) Direction.OUTBOUND else Direction.INBOUND
    }

    class SeenTracker(
        private val maxConversations: Int = 32,
        private val ttlMs: Long = 30 * 60 * 1000L,
        private val clock: () -> Long = System::currentTimeMillis,
    ) {
        private data class Seen(
            val signatures: LinkedHashSet<String>,
            var nextOccurrenceId: Long,
            val touchedAtMs: Long,
        )

        private val seen = LinkedHashMap<String, Seen>()
        val trackedConversations: Int get() = seen.size

        fun newCaptures(
            appKey: String,
            nodes: List<VisibleNode>,
            packageId: String = "com.whatsapp",
        ): List<Capture> {
            val conversation = parse(nodes, packageId) ?: return emptyList()
            return newCaptures(appKey, conversation, packageId)
        }

        fun newCaptures(
            appKey: String,
            conversation: Conversation,
            packageId: String = "com.whatsapp",
        ): List<Capture> {
            prune()
            val key = conversationKey(appKey, conversation.contact, packageId)
            val previous = seen[key]
            val signatures = previous?.signatures ?: LinkedHashSet()
            var nextId = previous?.nextOccurrenceId ?: 1L
            val captures = mutableListOf<Capture>()
            conversation.messages.forEachIndexed { index, text ->
                val previousText = conversation.messages.getOrNull(index - 1)
                val nextText = conversation.messages.getOrNull(index + 1)
                val predecessor = occurrenceSignature("P\u0000$previousText\u0000$text")
                val successor = occurrenceSignature("S\u0000$text\u0000$nextText")
                val isNew = predecessor !in signatures &&
                    (index == conversation.messages.lastIndex || successor !in signatures)
                if (isNew) {
                    captures += Capture(
                        appKey,
                        conversation.contact,
                        text,
                        "$key\u0000${nextId++}",
                        direction = conversation.directions.getOrNull(index),
                    )
                }
                signatures += predecessor
                signatures += successor
            }
            while (signatures.size > MAX_OCCURRENCE_SIGNATURES) {
                signatures.remove(signatures.first())
            }
            remember(key, Seen(signatures, nextId, clock()))
            return captures
        }

        fun forgetApp(appKey: String) {
            seen.keys.removeAll { key -> key.split('\u0000').getOrNull(1) == appKey }
        }

        fun retainOnly(keepApp: (String) -> Boolean) {
            seen.keys.removeAll { key -> !keepApp(key.split('\u0000').getOrNull(1).orEmpty()) }
        }

        fun clear() = seen.clear()

        private fun conversationKey(appKey: String, contact: String?, packageId: String): String =
            "$packageId\u0000$appKey\u0000${occurrenceSignature(contact.orEmpty())}"

        private fun prune() {
            val cutoff = clock() - ttlMs
            seen.entries.removeAll { it.value.touchedAtMs < cutoff }
        }

        private fun remember(key: String, value: Seen) {
            seen.remove(key)
            seen[key] = value
            while (seen.size > maxConversations) {
                val oldest = seen.keys.firstOrNull() ?: return
                seen.remove(oldest)
            }
        }
    }

    fun occurrenceSignature(raw: String): String {
        val digest = java.security.MessageDigest.getInstance("SHA-256").digest(raw.toByteArray(Charsets.UTF_8))
        return digest.joinToString("") { "%02x".format(it) }
    }

    fun isConversationRow(viewIdResourceName: String): Boolean =
        viewIdResourceName == "com.whatsapp:id/conversation_row_text" ||
            viewIdResourceName == "com.whatsapp.w4b:id/conversation_row_text"

    fun isStructuralMarker(viewIdResourceName: String): Boolean = listOf(
        "conversation_contact_name",
        "conversation_text_row",
        "message_text",
        "status",
        "action_mode_bar",
        "search_src_text",
        "search_holder",
    ).any { base ->
        viewIdResourceName == "com.whatsapp:id/$base" || viewIdResourceName == "com.whatsapp.w4b:id/$base"
    }

    private fun matches(actual: String, base: String, packageId: String): Boolean = when (packageId) {
        "com.whatsapp" -> actual == "com.whatsapp:id/$base"
        "com.whatsapp.w4b" -> actual == "com.whatsapp.w4b:id/$base"
        else -> false
    }

    private fun isNoise(text: String): Boolean {
        val lower = text.lowercase()
        if (lower in NOISE) return true
        if (NOISE_PREFIXES.any(lower::startsWith)) return true
        if (lower.contains("end-to-end encrypted") || lower.contains("مشفرة") || lower.contains("مشفر")) return true
        return DATE_TIME_PATTERNS.any { it.matches(lower) }
    }

    private val NOISE = setOf(
        "online", "typing…", "typing...", "recording audio…", "recording audio...",
        "today", "yesterday", "tomorrow", "اليوم", "أمس", "امس", "غدًا", "غدا",
        "type a message", "message", "reply", "forwarded", "edited",
        "you deleted this message", "this message was deleted",
    )

    private val NOISE_PREFIXES = listOf(
        "last seen", "you deleted", "this message was deleted", "only people in this chat",
    )

    private val DATE_TIME_PATTERNS = listOf(
        Regex("^\\d{1,2}:\\d{2}(?::\\d{2})?(\\s*[ap]m)?$"),
        Regex("^\\d{1,2}[/.-]\\d{1,2}([/.-]\\d{2,4})?$"),
        Regex("^\\d{1,2}\\s+\\p{L}+\\s+\\d{4}$"),
        Regex("^\\p{L}+\\s+\\d{1,2},?\\s+\\d{4}$"),
    )
}
