package com.familyshield.agent.setup

import android.content.Context

/**
 * #1374: the child and teen notice of the final legal pack (Schedule 4). The words are legal text and live
 * unchanged in `res/raw/child_notice.txt` (4.1) and `res/raw/child_notice_teen.txt` (4.2); a new wording is a new
 * file and a new [VERSION]. The approval lets a passage be published only when its feature is
 * live, so 4.1 stands here without message alerts, the messages around an alert, Windows and Mac, and "Ask for help".
 * A feature stays off until its passage is back in this file. 
 * A translation is OSRA's checked draft in `raw-<language>/`: both files, the same
 * paragraphs in the same order. The screen says that it is a draft and keeps the approved English one tap away
 * (approval page, point 5).
 */
object ChildNotice {
    /** Date of the pack the text comes from. Set it on the day version 4 is signed. */
    const val VERSION = "version-4-not-signed"

    /** Paragraphs of 4.1 on each page, in order: Schedule 4.3 asks for short screens. */
    internal val PARAGRAPHS_PER_PAGE = listOf(2, 2, 2, 1, 2)

    fun paragraphs(text: String): List<String> =
        text.replace("\r\n", "\n").split(Regex("\n{2,}")).map { it.trim() }.filter { it.isNotEmpty() }

    /** The pages in order. The teen page comes last and only for a teen. */
    fun pages(notice: String, teenSupplement: String, teen: Boolean): List<List<String>> {
        val words = paragraphs(notice)
        require(words.size == PARAGRAPHS_PER_PAGE.sum()) { "child notice has ${words.size} paragraphs" }
        var from = 0
        val pages = PARAGRAPHS_PER_PAGE.map { count -> words.subList(from, from + count).also { from += count } }
        return if (teen) pages + listOf(paragraphs(teenSupplement)) else pages
    }

    /** True until this version was displayed, and once more when a child who saw it has become a teen. */
    fun isDue(shownVersion: String?, teenPageVersion: String?, teen: Boolean): Boolean =
        shownVersion != VERSION || (teen && teenPageVersion != VERSION)
}

/**
 * Which notice version this phone displayed and when (Schedule 4.3). It holds nothing about how the child read it,
 * stays on the phone, and belongs to the pairing: `AgentSettings.clearPairing` clears it.
 */
object ChildNoticeStore {
    private const val FILE = "child_notice"
    private const val VERSION = "child_notice_version"
    private const val SHOWN_AT = "child_notice_shown_at"
    private const val TEEN_VERSION = "child_notice_teen_version"
    private const val TEEN_SHOWN_AT = "child_notice_teen_shown_at"

    private fun prefs(context: Context) = context.getSharedPreferences(FILE, Context.MODE_PRIVATE)

    fun isDue(context: Context, teen: Boolean): Boolean = prefs(context).let {
        ChildNotice.isDue(it.getString(VERSION, null), it.getString(TEEN_VERSION, null), teen)
    }

    /**
     * True until the first page of the notice has been on this phone's screen. Location updates and Chat Check wait
     * for it (`AgentSettings.childNoticeWaiting`). A later version of the notice is offered again, but stops nothing.
     */
    fun isWaiting(context: Context): Boolean = prefs(context).getString(VERSION, null) == null

    /** Keeps the first time this version was displayed; reopening it changes nothing. */
    fun recordDisplayed(context: Context, teenPage: Boolean, nowMs: Long = System.currentTimeMillis()) {
        val key = if (teenPage) TEEN_VERSION else VERSION
        if (prefs(context).getString(key, null) == ChildNotice.VERSION) return
        prefs(context).edit()
            .putString(key, ChildNotice.VERSION)
            .putLong(if (teenPage) TEEN_SHOWN_AT else SHOWN_AT, nowMs)
            .apply()
    }

    fun clear(context: Context) {
        prefs(context).edit().clear().apply()
    }
}
