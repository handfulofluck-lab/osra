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
    fun `the YouTube Kids field is read too`() {
        assertEquals("peppa pig",
            SearchQueryPolicy.appQuery("com.google.android.apps.youtube.kids", isEditableField = true,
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

    // MARK: the address bar

    @Test
    fun `a results URL yields its query`() {
        assertEquals("minecraft house ideas",
            SearchQueryPolicy.browserQuery("com.android.chrome",
                "https://www.youtube.com/results?search_query=minecraft+house+ideas&sp=EgIQAQ%253D%253D"))
    }

    @Test
    fun `m-dot and the search path are both read`() {
        assertEquals("ربنا", SearchQueryPolicy.browserQuery("com.android.chrome",
            "https://m.youtube.com/results?search_query=%D8%B1%D8%A8%D9%86%D8%A7"))
        assertEquals("cat videos", SearchQueryPolicy.browserQuery("org.mozilla.firefox",
            "https://youtube.com/search?search_query=cat%20videos"))
    }

    @Test
    fun `a watch or channel URL is not a search`() {
        assertNull(SearchQueryPolicy.browserQuery("com.android.chrome",
            "https://www.youtube.com/watch?v=dQw4w9WgXcQ"))
        assertNull(SearchQueryPolicy.browserQuery("com.android.chrome",
            "https://www.youtube.com/results"))
        assertNull(SearchQueryPolicy.browserQuery("com.android.chrome",
            "https://www.youtube.com/@someone"))
    }

    @Test
    fun `a look-alike host is not YouTube`() {
        assertNull("youtube.com.evil.example is a different site",
            SearchQueryPolicy.browserQuery("com.android.chrome",
                "https://youtube.com.evil.example/results?search_query=x"))
        assertNull(SearchQueryPolicy.browserQuery("com.android.chrome",
                "https://notyoutube.com/results?search_query=x"))
    }

    @Test
    fun `an app that is not a browser is not read`() {
        assertNull(SearchQueryPolicy.browserQuery("com.instagram.android",
            "https://www.youtube.com/results?search_query=x"))
        assertNull(SearchQueryPolicy.browserQuery("com.google.android.youtube",
            "https://www.youtube.com/results?search_query=x"))
    }

    // MARK: redaction and shape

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

    @Test
    fun `the app and browser answers agree for the same query`() {
        val typed = SearchQueryPolicy.appQuery("com.google.android.youtube", true, "funny cats", "Search YouTube")
        val browsed = SearchQueryPolicy.browserQuery("com.android.chrome",
            "https://youtube.com/results?search_query=funny+cats")
        assertEquals("one query, one stored string, whichever way it was typed", typed, browsed)
    }
}
