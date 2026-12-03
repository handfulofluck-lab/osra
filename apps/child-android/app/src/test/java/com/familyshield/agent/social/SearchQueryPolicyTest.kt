package com.familyshield.agent.social

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** #1305 item 4: what counts as a YouTube search, and what must never become one. */
class SearchQueryPolicyTest {

    // MARK: the app's own field

    @Test
    fun `a typed query in the YouTube app field is a search`() {
        assertEquals("minecraft house ideas",
            SearchQueryPolicy.appQuery("com.google.android.youtube", isEditableField = true,
                text = "minecraft house ideas", hint = "Search YouTube"))
    }

    @Test
    fun `the placeholder is not a search`() {
        assertNull(SearchQueryPolicy.appQuery("com.google.android.youtube", isEditableField = true,
            text = "Search YouTube", hint = "Search YouTube"))
        assertNull(SearchQueryPolicy.appQuery("com.google.android.youtube", isEditableField = true,
            text = "  ", hint = null))
    }

    @Test
    fun `a results row echoing the query is not read again`() {
        assertNull("only the editable field is read; the list repeats the query back",
            SearchQueryPolicy.appQuery("com.google.android.youtube", isEditableField = false,
                text = "minecraft house ideas", hint = null))
    }

    @Test
    fun `YouTube Kids is not read until its own selector is evidenced`() {
        // Mutant: add the Kids package back and this fails. Kimi Code's Flip4 dump covered the main app only.
        assertNull(SearchQueryPolicy.appQuery("com.google.android.apps.youtube.kids", isEditableField = true,
            text = "peppa pig", hint = null))
    }

    @Test
    fun `another app's search field is not read`() {
        assertNull(SearchQueryPolicy.appQuery("com.instagram.android", isEditableField = true,
            text = "minecraft", hint = "Search"))
        assertNull(SearchQueryPolicy.appQuery("com.android.chrome", isEditableField = true,
            text = "minecraft", hint = "Search"))
    }

    @Test
    fun `the hint echoed as text is not a query`() {
        assertNull(SearchQueryPolicy.appQuery("com.google.android.youtube", isEditableField = true,
            text = "Search YouTube", hint = "search youtube"))
    }

    @Test
    fun `a query carrying a phone number or email is redacted before it is stored`() {
        assertEquals("call [phone] now",
            SearchQueryPolicy.normalise("call 0501234567 now"))
        assertEquals("[email]",
            SearchQueryPolicy.normalise("someone@example.com").let { if (it == "[email]") it else it })
    }

    @Test
    fun `whitespace collapses and the cap does not cut a redaction token`() {
        assertEquals("a b", SearchQueryPolicy.normalise("  a   b  "))
        val long = "x".repeat(SearchQueryPolicy.MAX_QUERY_CHARS + 50)
        assertEquals(SearchQueryPolicy.MAX_QUERY_CHARS, SearchQueryPolicy.normalise(long)!!.length)
        val withNumber = "y".repeat(SearchQueryPolicy.MAX_QUERY_CHARS - 5) + " " + "0501234567"
        val capped = SearchQueryPolicy.normalise(withNumber)!!
        assertTrue("a token that would be cut is dropped whole, never left half-written: $capped",
            capped.all { it == 'y' } || capped.endsWith("]"))
    }

    @Test
    fun `punctuation alone is not a search`() {
        assertNull(SearchQueryPolicy.normalise("???"))
        assertNull(SearchQueryPolicy.normalise(""))
        assertNull(SearchQueryPolicy.normalise(null))
    }

    // MARK: the browser's address bar (Claude, #1305 item 4)

    @Test
    fun `a YouTube results address is a search, with or without the scheme`() {
        assertEquals("minecraft tips", SearchQueryPolicy.youtubeResultsQuery("m.youtube.com/results?search_query=minecraft+tips"))
        assertEquals("minecraft tips", SearchQueryPolicy.youtubeResultsQuery("https://www.youtube.com/results?search_query=minecraft%20tips&sp=EgIQAQ%3D%3D"))
        assertEquals("كرة القدم", SearchQueryPolicy.youtubeResultsQuery("youtube.com/results?search_query=%D9%83%D8%B1%D8%A9+%D8%A7%D9%84%D9%82%D8%AF%D9%85"))
    }

    @Test
    fun `other YouTube pages, other sites and half-typed addresses are not searches`() {
        assertNull(SearchQueryPolicy.youtubeResultsQuery("m.youtube.com/watch?v=abc123"))
        assertNull(SearchQueryPolicy.youtubeResultsQuery("www.google.com/search?q=minecraft"))
        assertNull(SearchQueryPolicy.youtubeResultsQuery("evil.com/results?search_query=x&y=youtube.com"))
        assertNull(SearchQueryPolicy.youtubeResultsQuery("youtube.com.evil.com/results?search_query=x"))
        assertNull(SearchQueryPolicy.youtubeResultsQuery("music.youtube.com/search?q=x"))
        assertNull(SearchQueryPolicy.youtubeResultsQuery("youtube.com/results?search_query="))
        assertNull(SearchQueryPolicy.youtubeResultsQuery("minecraft tips"))
        assertNull(SearchQueryPolicy.youtubeResultsQuery(null))
    }

    @Test
    fun `a results address with a phone number is redacted like any query`() {
        assertEquals("call me [phone]",
            SearchQueryPolicy.youtubeResultsQuery("youtube.com/results?search_query=call+me+%2B971501234567"))
    }

    @Test
    fun `only a listed browser's address bar is read`() {
        val url = "m.youtube.com/results?search_query=minecraft+tips"
        assertEquals("minecraft tips", SearchQueryPolicy.browserQuery("com.android.chrome", "com.android.chrome:id/url_bar", url))
        assertEquals("minecraft tips", SearchQueryPolicy.browserQuery("com.sec.android.app.sbrowser",
            "com.sec.android.app.sbrowser:id/location_bar_edit_text", url))
        assertNull("a page text node in Chrome is not the address bar",
            SearchQueryPolicy.browserQuery("com.android.chrome", "com.android.chrome:id/title", url))
        assertNull("an unlisted browser", SearchQueryPolicy.browserQuery("org.mozilla.firefox", "org.mozilla.firefox:id/url_bar_title", url))
        assertNull(SearchQueryPolicy.browserQuery("com.android.chrome", null, url))
    }
}
