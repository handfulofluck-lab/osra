package com.familyshield.agent.social

import com.familyshield.agent.social.ConversationCapturePolicy.VisibleNode
import java.text.DateFormatSymbols
import java.util.Locale

/**
 * #2549: whose chat an open page shows, for every monitored app except WhatsApp (which names its title).
 *
 * The name comes from the title bar. A text inside the message list is never the name: a line with the day stands
 * there, often as the first text of the page. In doubt the name is "not known" (null) and the page is still read,
 * checked and sent.
 */
internal object ChatNamePolicy {

    fun nameOf(nodes: List<VisibleNode>): String? {
        val shown = nodes.filter { !it.text.isNullOrBlank() && !it.isEditable && !it.isFocused }
        // Without a readable list nothing says which text is a message and which is the title.
        if (shown.none { it.insideList }) return null
        val bar = titleBar(shown.filterNot { it.insideList })
        val title = bar.firstOrNull { !it.fromDescription && !isControl(it.className) && mayBeName(it.text.orEmpty()) }
            ?: return null
        val name = title.text.orEmpty().trim()
        // A lone "Sunday" or "May" can be a person or a day line drawn over the list. It counts as a name only next to
        // something else of the title bar, for example the back button.
        if (words(name).singleOrNull() in FULL_DATE_WORDS && (title.boundsTop == null || bar.size < 2)) return null
        return name
    }

    /**
     * The messages to check on a page whose chat has the name [contact], or null when it is not known.
     *
     * Where the app shows no list, nothing says which text is the title. It is left out only when its place proves it: in
     * the topmost line, with a button beside it. Otherwise a title may be checked like a message. The last line of the
     * page is then never left out as if it were the title, and if it may be one, the line before it is checked too.
     */
    fun messagesOf(page: List<VisibleNode>, contact: String?, drafts: List<String>): List<String> {
        if (page.any { it.insideList }) {
            // The title is no message. The same word in the list can be one.
            val rest = page.filter { it.insideList || contact == null || it.text?.trim() != contact }.mapNotNull { it.text }
            val firstShort = if (contact == null) SocialHeuristics.extractCandidates(rest, drafts).first else null
            val inList = page.any { it.insideList && it.text?.trim() == firstShort }
            return SocialHeuristics.pickMessages(rest, drafts, notAMessage = firstShort.takeUnless { inList })
        }
        val bar = provenTitleBar(page)
        val (buttons, plain) = page.filter { node -> bar.none { it === node } }.partition { isControl(it.className) }
        // A button never takes the place of a line. Its own text, or a long description, can be a message and is checked
        // beside the lines; a short description ("Back") only names the button.
        val onButtons = buttons
            .filter { !it.fromDescription || it.text.orEmpty().trim().length > SocialHeuristics.MAX_CONTACT_LENGTH }
            .mapNotNull { it.text }
        val lines = linesWithoutList(plain.mapNotNull { it.text }, drafts, titleKnown = bar.isNotEmpty())
        return (lines + SocialHeuristics.pickMessages(onButtons, drafts, notAMessage = null)).distinct()
    }

    private fun linesWithoutList(texts: List<String>, drafts: List<String>, titleKnown: Boolean): List<String> {
        val lines = SocialHeuristics.possibleLines(texts, drafts)
        val firstShort = if (titleKnown) null else SocialHeuristics.extractCandidates(texts, drafts).first
        val picked = SocialHeuristics.pickMessages(texts, drafts, notAMessage = firstShort.takeUnless { it == lines.lastOrNull() })
        val beforeTheLast = lines.dropLast(1).lastOrNull()?.takeIf { !titleKnown && mayBeName(lines.last()) }
        return picked + listOfNotNull(beforeTheLast).flatMap(ScanQueuePolicy::textLines)
    }

    /** The title and the buttons beside it, on a page without a list; empty when their place does not prove it. */
    private fun provenTitleBar(page: List<VisibleNode>): List<VisibleNode> {
        val shown = page.filter { !it.text.isNullOrBlank() && !it.isEditable && !it.isFocused }
        val placed = shown.filter { it.boundsTop != null && it.boundsBottom != null }
        val bar = titleBar(placed)
        val buttons = bar.filter { isControl(it.className) }
        val title = bar.firstOrNull { !it.fromDescription && !isControl(it.className) && mayBeName(it.text.orEmpty()) }
        // A line of the same page under the bar: without one, what stands beside the button is all there is to check.
        val hasMore = shown.any { node -> bar.none { it === node } && !isControl(node.className) }
        return if (title == null || buttons.isEmpty() || !hasMore) emptyList() else buttons + title
    }

    /** The texts in the topmost line of the page, from the top down; in the order of the page where no place is known. */
    private fun titleBar(outside: List<VisibleNode>): List<VisibleNode> {
        val placed = outside.filter { it.boundsTop != null && it.boundsBottom != null }
        val barBottom = placed.minOfOrNull { it.boundsBottom!! } ?: return outside
        return placed.filter { it.boundsTop!! < barBottom }.sortedBy { it.boundsTop }
    }

    fun isControl(className: String): Boolean =
        className.endsWith("Button") || className.endsWith("ImageView") || className.endsWith("EditText")

    private fun mayBeName(raw: String): Boolean {
        val text = raw.trim()
        return text.length in 2..SocialHeuristics.MAX_CONTACT_LENGTH && !text.contains('\n') &&
            text.any(Char::isLetter) && !isPageFurniture(text)
    }

    /** A time, a day, a date, a number of messages or members, or a status: never a name and never a message. */
    fun isPageFurniture(raw: String): Boolean {
        val text = raw.trim().lowercase(Locale.ROOT).replace('’', '\'').trimEnd('.', '…', ' ')
        if (text.none(Char::isLetter)) return true
        if (SocialHeuristics.isUiNoise(raw.trim()) || text in RELATIVE_DAYS || text in STATUS_WORDS) return true
        if (STATUS_STARTS.any(text::startsWith) || UNREAD_PARTS.any(text::contains)) return true
        if (COUNT_FIRST.containsMatchIn(text)) return true
        return text.any(Char::isDigit) && words(text).any { it in DATE_WORDS }
    }

    private fun words(text: String): List<String> =
        text.lowercase(Locale.ROOT).split(NOT_A_LETTER).filter { it.isNotEmpty() }

    private val NOT_A_LETTER = Regex("[^\\p{L}\\p{M}]+")

    /** "3 new messages", "12 members", "30 December". */
    private val COUNT_FIRST = Regex("^\\p{Nd}+\\+?\\s+\\p{L}")

    private val LANGUAGES = listOf("en", "ar", "fr", "tr", "ur", "in", "ms")

    private fun dateWords(pick: (DateFormatSymbols) -> List<Array<String>>): Set<String> =
        LANGUAGES.flatMap { pick(DateFormatSymbols.getInstance(Locale(it))) }
            .flatMap { it.asList() }
            .map { it.lowercase(Locale.ROOT).trimEnd('.') }
            .filter { it.isNotEmpty() }
            .toSet()

    private val FULL_DATE_WORDS: Set<String?> by lazy { dateWords { listOf(it.months, it.weekdays) } }
    private val DATE_WORDS: Set<String> by lazy {
        dateWords { listOf(it.months, it.weekdays, it.shortMonths, it.shortWeekdays) }
    }

    private val RELATIVE_DAYS = setOf(
        "today", "yesterday", "اليوم", "أمس", "امس", "aujourd'hui", "hier", "bugün", "dün", "آج", "کل", "گزشتہ کل",
        "hari ini", "kemarin", "semalam",
    )
    private val STATUS_WORDS = setOf(
        "online", "typing", "متصل", "متصل الآن", "يكتب", "en ligne", "çevrimiçi", "yazıyor", "آن لائن", "daring",
        "mengetik", "sedang mengetik", "dalam talian", "menaip", "sedang menaip",
    )
    private val STATUS_STARTS = listOf(
        "last seen ", "آخر ظهور", "vu à ", "vu récemment", "vu il y a ", "en train d'écrire", "son görülme",
        "آخری بار", "terakhir dilihat", "terakhir terlihat", "kali terakhir dilihat",
    )
    private val UNREAD_PARTS = listOf(
        "unread", "new message", "غير مقروء", "رسالة جديدة", "رسائل جديدة", "non lu", "nouveau message",
        "nouveaux messages", "okunmamış", "yeni mesaj", "غیر پڑھ", "نیا پیغام", "نئے پیغام", "belum dibaca",
        "pesan baru", "mesej baharu", "mesej baru",
    )
}
