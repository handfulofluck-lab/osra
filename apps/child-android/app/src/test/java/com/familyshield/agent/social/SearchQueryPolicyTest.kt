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
}
