package com.familyshield.agent.social

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

/** #1305 item 4: which accessibility event is a YouTube search. */
class SearchCaptureGateTest {

    private val youtube = "com.google.android.youtube"
    private val chrome = "com.android.chrome"

    @Test
    fun `a text change in the app's search field is a search`() {
        assertEquals("minecraft house",
            SearchCaptureGate.query(youtube, isTextChanged = true, isEditableField = true,
                text = "minecraft house", hint = "Search YouTube"))
    }

    @Test
    fun `scrolling the results is not a search`() {
        assertNull(SearchCaptureGate.query(youtube, isTextChanged = false, isEditableField = false,
            text = "minecraft house", hint = null))
    }

    @Test
    fun `the same field re-read on a non-text event is not a second search`() {
        assertNull("the field keeps its text; only a text-changed event is the search",
            SearchCaptureGate.query(youtube, isTextChanged = false, isEditableField = true,
                text = "minecraft house", hint = "Search YouTube"))
    }

    @Test
    fun `a text change on a non-field node is not a search`() {
        assertNull(SearchCaptureGate.query(youtube, isTextChanged = true, isEditableField = false,
            text = "minecraft house", hint = null))
    }

    @Test
    fun `a browser is not this gate's business at all`() {
        // #958 owns browser capture (ADR-0039); this gate must stay silent for any browser package so the two paths
        // can never both fire on one search. Mutant: route browsers here again and this fails.
        assertNull(SearchCaptureGate.query(chrome, isTextChanged = true, isEditableField = true,
            text = "https://www.youtube.com/results?search_query=minecraft+house", hint = null))
    }

    @Test
    fun `an unmonitored app is never read`() {
        assertNull(SearchCaptureGate.query("com.example.notes", isTextChanged = true, isEditableField = true,
            text = "minecraft house", hint = null))
    }
}
