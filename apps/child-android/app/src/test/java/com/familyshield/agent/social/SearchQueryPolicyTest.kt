package com.familyshield.agent.social

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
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
        assertNull("an unlisted browser", SearchQueryPolicy.browserQuery("com.example.browser", "com.example.browser:id/url_bar", url))
        assertNull(SearchQueryPolicy.browserQuery("com.android.chrome", null, url))
    }

    // MARK: #1436 web search engines in every browser

    private fun search(address: String?) = SearchQueryPolicy.searchResultsQuery(address)

    @Test
    fun `every listed engine's results address gives its id and the query`() {
        val rows = listOf(
            "https://www.google.com/search?q=minecraft+mods&oq=minecraft&sourceid=chrome-mobile" to "google",
            "google.ae/search?q=minecraft+mods" to "google",
            "www.google.co.uk/search?client=ms-android-samsung&q=minecraft+mods" to "google",
            "google.com.tr/search?q=minecraft+mods" to "google",
            "m.google.com/search?q=minecraft+mods" to "google",
            "www.bing.com/search?q=minecraft+mods&form=QBLH" to "bing",
            "duckduckgo.com/?q=minecraft+mods&t=h_" to "duckduckgo",
            "html.duckduckgo.com/html?q=minecraft+mods" to "duckduckgo",
            "search.yahoo.com/search?p=minecraft+mods" to "yahoo",
            "uk.search.yahoo.com/mobile/s?p=minecraft+mods" to "yahoo",
            "yandex.ru/search/?text=minecraft+mods&lr=213" to "yandex",
            "ya.ru/search/?text=minecraft+mods" to "yandex",
            "yandex.com.tr/search/touch/?text=minecraft+mods" to "yandex",
            "search.brave.com/search?q=minecraft+mods&source=android" to "brave",
            "www.ecosia.org/search?method=index&q=minecraft+mods" to "ecosia",
            "www.startpage.com/sp/search?query=minecraft+mods" to "startpage",
            "m.baidu.com/s?word=minecraft+mods" to "baidu",
        )
        for ((address, engine) in rows) {
            assertEquals(address, SearchQueryPolicy.BrowserSearch(engine, "minecraft mods"), search(address))
        }
    }

    @Test
    fun `Arabic and percent-encoded queries are decoded and kept`() {
        assertEquals(SearchQueryPolicy.BrowserSearch("google", "كيف أنتحر"),
            search("google.com/search?q=%D9%83%D9%8A%D9%81+%D8%A3%D9%86%D8%AA%D8%AD%D8%B1"))
    }

    @Test
    fun `a YouTube results page stays engine youtube`() {
        assertEquals(SearchQueryPolicy.BrowserSearch("youtube", "minecraft tips"),
            search("m.youtube.com/results?search_query=minecraft+tips"))
    }

    @Test
    fun `engine home pages, other pages on the host, lookalike hosts and typing are not searches`() {
        assertNull(search("www.google.com/"))
        assertNull(search("google.com/maps?q=dubai+mall"))
        assertNull(search("www.google.com/imgres?imgurl=x&q=y"))
        assertNull("a host that only contains google", search("google.com.evil.com/search?q=x"))
        assertNull(search("evilgoogle.com/search?q=x"))
        assertNull(search("www.bing.com/maps?q=x"))
        assertNull("another site's ?q= is not a search engine", search("example.com/search?q=minecraft"))
        assertNull(search("duckduckgo.com/about?q=x"))
        assertNull(search("google.com/search?q="))
        assertNull(search("google.com/search?tbm=isch"))
        assertNull("the child's own typing contains spaces", search("minecraft mods"))
        assertNull(search(null))
    }

    @Test
    fun `a web search with a phone number or email is redacted before it leaves the phone`() {
        assertEquals(SearchQueryPolicy.BrowserSearch("google", "call me [phone]"),
            search("google.com/search?q=call+me+%2B971501234567"))
    }

    @Test
    fun `every browser the plan lists reads its address bar, normal and private tabs alike`() {
        val url = "www.google.com/search?q=minecraft+mods"
        val bars = mapOf(
            "com.android.chrome" to "com.android.chrome:id/url_bar",
            "com.sec.android.app.sbrowser" to "com.sec.android.app.sbrowser:id/location_bar_edit_text",
            "org.mozilla.firefox" to "org.mozilla.firefox:id/mozac_browser_toolbar_url_view",
            "com.microsoft.emmx" to "com.microsoft.emmx:id/url_bar",
            "com.opera.browser" to "com.opera.browser:id/url_field",
            "com.brave.browser" to "com.brave.browser:id/url_bar",
        )
        for ((pkg, id) in bars) {
            assertEquals(pkg, SearchQueryPolicy.BrowserSearch("google", "minecraft mods"),
                SearchQueryPolicy.browserSearch(pkg, id, url))
        }
    }

    @Test
    fun `a lookalike address-bar id is read only when allowed and only inside a listed browser`() {
        val url = "www.bing.com/search?q=minecraft+mods"
        assertNull(SearchQueryPolicy.browserSearch("com.android.chrome", "com.android.chrome:id/url_bar_v2", url))
        assertEquals(SearchQueryPolicy.BrowserSearch("bing", "minecraft mods"),
            SearchQueryPolicy.browserSearch("com.android.chrome", "com.android.chrome:id/url_bar_v2", url, allowLookalike = true))
        assertNull(SearchQueryPolicy.browserSearch("com.example.browser", "com.example.browser:id/url_bar", url, allowLookalike = true))
        assertNull("a page text node is never a lookalike",
            SearchQueryPolicy.browserSearch("com.android.chrome", "com.android.chrome:id/title", url, allowLookalike = true))
    }

    @Test
    fun `address-bar lookalike ids`() {
        for (id in listOf("x:id/url_bar", "x:id/url_field", "x:id/location_bar_edit_text", "x:id/omnibarTextInput",
                "x:id/mozac_browser_toolbar_url_view", "x:id/address_bar_text", "x:id/url", "x:id/display_url")) {
            assertTrue(id, SearchQueryPolicy.isAddressBarLikeId(id))
        }
        for (id in listOf("x:id/title", "x:id/search_box", "x:id/curl", "x:id/url_preview_text", null, "")) {
            assertFalse(id.toString(), SearchQueryPolicy.isAddressBarLikeId(id))
        }
    }

    @Test
    fun `browserQuery stays YouTube only, so the YouTube switch path is unchanged`() {
        assertNull(SearchQueryPolicy.browserQuery("com.android.chrome", "com.android.chrome:id/url_bar",
            "www.google.com/search?q=minecraft+mods"))
    }
}
