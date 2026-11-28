package com.familyshield.agent.social

/**
 * #1305 item 4, the entry point below the accessibility service: given the facts one accessibility event carries,
 * decide whether it is a YouTube search and return the redacted query.
 *
 * Deliberately a separate object from [SearchQueryPolicy]: the policy answers "is this text a search", this answers
 * "is this **event** one" — which event type, which package, whether the node is an editable field. Keeping them
 * apart means the event rules can change (a new YouTube build, a browser that stops exposing its address bar as
 * text) without touching the redaction and shape rules the tests pin.
 *
 * The caller (`AccessibilityMonitorService`) supplies:
 *  - `isTextChanged` — the event is `TYPE_VIEW_TEXT_CHANGED` (for the app path, the only event that carries a
 *    submitted query; scrolling the results list is not a search);
 *  - `isEditableField` — the node's class is `EditText` or a subclass;
 *  - `text` and `hint` — the node's own text and hint, already read from the node.
 *
 * The storage contract is **not** here: this returns a query, and nothing downstream is decided.
 */
object SearchCaptureGate {

    fun query(
        packageId: String,
        isTextChanged: Boolean,
        isEditableField: Boolean,
        text: String?,
        hint: String?,
    ): String? = when {
        SearchQueryPolicy.isYoutubeApp(packageId) ->
            if (!isTextChanged) null else SearchQueryPolicy.appQuery(packageId, isEditableField, text, hint)
        // A browser's address bar reaches us as text or as the field's hint depending on the build, so both are read
        // through the same URL rule. The URL rule itself rejects anything that is not a YouTube results page.
        SearchQueryPolicy.isBrowser(packageId) ->
            SearchQueryPolicy.browserQuery(packageId, text) ?: SearchQueryPolicy.browserQuery(packageId, hint)
        else -> null
    }
}
