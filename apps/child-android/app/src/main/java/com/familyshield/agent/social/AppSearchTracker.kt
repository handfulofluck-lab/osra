package com.familyshield.agent.social

/**
 * #1815: Pure-JVM draft & commit state machine for the Google app and the 12 supported monitored apps.
 *
 * Key invariants:
 * 1. Never emits raw keystrokes/drafts while a search field is focused.
 * 2. Abandoned search with an unchanged unfocused echo (e.g. dismissing the keyboard or tapping outside so the
 *    exact same `EditText` goes `isFocused=true -> isFocused=false` with unchanged text and NO independent submit
 *    click, expanded suggestion, or corroborated results title) stays SILENT — never emits.
 * 3. Dedupe runs on the RAM-only `dedupeScope` (e.g. `"google"` shared between Google app and browser Google;
 *    per-app engine for monitored apps) with a 60-second window.
 * 4. Consent pause, `web_search` switch off, package switch, clear/cancel click, or draft TTL expiry immediately
 *    drops any active draft; consent pause and `web_search` off also drop every remembered search text ([clearAll]).
 * 5. A Google app results page is reported once (#1866 review): a page already reported, already dropped by the
 *    dedupe, or left on screen under an abandoned edit is remembered for [GOOGLE_RESULTS_MEMORY_MS] after it was
 *    last seen, so later redraws or returns to that unchanged page never emit. A different results page, an
 *    explicit submit click, or the same page met again after the child left the Google app still emits.
 *
 * Used from the accessibility thread, but the consent listener calls [clearAll] from whichever thread withdrew
 * consent, so every public call is serialized (`@Synchronized`) and a reset never interleaves with a scan (#1866).
 */
class AppSearchTracker(
    private val dedupeWindowMs: Long = DEDUPE_WINDOW_MS,
    private val draftTtlMs: Long = DRAFT_TTL_MS,
    private val clickTtlMs: Long = CLICK_TTL_MS,
) {
    data class CapturedSearch(
        val engine: String,
        val query: String,
        val source: SearchCaptureDiagPolicy.CaptureSource,
    )

    private data class Draft(
        val packageId: String,
        val engine: String,
        val dedupeScope: String,
        val conservativeChatApp: Boolean,
        val isGenericInApp: Boolean,
        val source: SearchCaptureDiagPolicy.CaptureSource,
        var query: String,
        var viewId: String?,
        var updatedAtMs: Long,
        val visibleResultsTitlesWhileFocused: MutableSet<String> = HashSet(),
        val visibleEchoesWhileFocused: MutableSet<String> = HashSet(),
        var submitClickAtMs: Long? = null,
        var clickedQuery: String? = null,
    )

    private var activeDraft: Draft? = null
    private val recent = LinkedHashMap<String, Long>()
    private val googleResultsSeen = LinkedHashMap<String, Long>()
    private var lastWasDeduped = false

    /** True once after [onScreenObserved] confirmed a search that the 60-second dedupe then dropped. */
    @Synchronized
    fun consumeDeduped(): Boolean {
        val deduped = lastWasDeduped
        lastWasDeduped = false
        return deduped
    }

    @Synchronized
    fun hasDraft(): Boolean = activeDraft != null

    @Synchronized
    fun hasDraftFor(packageId: String): Boolean = activeDraft?.packageId == packageId

    @Synchronized
    fun activeDraftQueryFor(packageId: String): String? =
        activeDraft?.takeIf { it.packageId == packageId }?.query

    @Synchronized
    fun activeDraftViewIdFor(packageId: String): String? =
        activeDraft?.takeIf { it.packageId == packageId }?.viewId

    @Synchronized
    fun activeDraftEngineFor(packageId: String): String? =
        activeDraft?.takeIf { it.packageId == packageId }?.engine

    @Synchronized
    fun clearDraft() {
        activeDraft = null
    }

    /**
     * Consent pause (#1866, Ahmed): drops the draft AND every remembered search text (the 60-second dedupe keys
     * and the Google results-page memory), so no search text stays in memory while monitoring is paused.
     * A duplicate after resume is accepted.
     */
    @Synchronized
    fun clearAll() {
        activeDraft = null
        recent.clear()
        googleResultsSeen.clear()
        lastWasDeduped = false
    }

    /**
     * `web_search` off (#1866 + #1863): drops a web (non-generic) draft and the web search texts kept for dedupe
     * (every scope except generic in-app) and the Google results-page memory. Generic in-app memory stays, since
     * `in_app_search` has its own switch.
     */
    @Synchronized
    fun clearWebSearchDraft() {
        if (activeDraft?.isGenericInApp == false) {
            activeDraft = null
        }
        recent.keys.removeAll { !it.startsWith(IN_APP_SCOPE_PREFIX) }
        googleResultsSeen.clear()
    }

    /** `in_app_search` off (#1863 + #1866): drops a generic in-app draft and the generic in-app dedupe texts. */
    @Synchronized
    fun clearGenericInAppDraft() {
        if (activeDraft?.isGenericInApp == true) {
            activeDraft = null
        }
        recent.keys.removeAll { it.startsWith(IN_APP_SCOPE_PREFIX) }
    }

    @Synchronized
    fun onPackageChanged(nextPackage: String) {
        if (activeDraft != null && activeDraft?.packageId != nextPackage) {
            activeDraft = null
        }
        // Leaving the Google app ends the "same page" memory: a results page met again after the child came back
        // can be a genuine repeat search (#1815 Chrome handoff test), and a duplicate is better than a miss.
        if (nextPackage != AppSearchPolicy.GOOGLE_APP_PACKAGE) googleResultsSeen.clear()
    }

    /**
     * Records an explicit submit button or suggestion item click for [packageId] while a draft is active.
     */
    @Synchronized
    fun onClickSignal(packageId: String, signal: AppSearchPolicy.ClickSignal, nowMs: Long) {
        val draft = activeDraft ?: return
        if (draft.packageId != packageId) return
        if (isExpired(draft.updatedAtMs, nowMs, draftTtlMs)) {
            activeDraft = null
            return
        }
        when (signal) {
            AppSearchPolicy.ClickSignal.None -> Unit
            AppSearchPolicy.ClickSignal.ClearOrCancel -> activeDraft = null
            AppSearchPolicy.ClickSignal.Submit -> {
                draft.submitClickAtMs = nowMs
            }
            is AppSearchPolicy.ClickSignal.Suggestion -> {
                draft.submitClickAtMs = nowMs
                draft.clickedQuery = signal.expandedQuery
            }
        }
    }

    /**
     * Processes one observed screen snapshot for [packageId] and returns a [CapturedSearch] only when
     * a committed search is confirmed and passes the 60-second per-`dedupeScope` dedupe check.
     */
    @Synchronized
    fun onScreenObserved(
        packageId: String,
        target: AppSearchPolicy.Target,
        observation: AppSearchPolicy.ScreenObservation,
        isWindowStateChanged: Boolean,
        nowMs: Long,
    ): CapturedSearch? {
        val engine = AppSearchPolicy.wireEngineFor(target) ?: return null
        val dedupeScope = AppSearchPolicy.dedupeScopeFor(target, packageId) ?: return null
        val conservative = (target as? AppSearchPolicy.Target.MonitoredApp)?.config?.conservativeChatApp == true
        val draftSource = when (target) {
            AppSearchPolicy.Target.GoogleApp -> SearchCaptureDiagPolicy.CaptureSource.GOOGLE_APP_DRAFT
            is AppSearchPolicy.Target.MonitoredApp -> SearchCaptureDiagPolicy.CaptureSource.MONITORED_APP
            AppSearchPolicy.Target.GenericInApp -> SearchCaptureDiagPolicy.CaptureSource.GENERIC_IN_APP
            else -> return null
        }
        val isGeneric = target is AppSearchPolicy.Target.GenericInApp

        lastWasDeduped = false
        // Expire stale drafts before inspecting the new screen.
        activeDraft?.let { existing ->
            if (existing.packageId != packageId || isExpired(existing.updatedAtMs, nowMs, draftTtlMs)) {
                activeDraft = null
            }
        }

        // Case 1: A search input field is currently focused -> child is typing (or cleared the field).
        if (observation.focusedSearchField != null) {
            val q = observation.focusedSearchQuery
            if (q == null) {
                activeDraft = null
            } else {
                val visibleTitlesNow = observation.resultsTitleCandidates
                    .mapNotNull(AppSearchPolicy::normalizeResultsTitleCandidate) +
                    listOfNotNull(observation.googleDirectTitle)
                val visibleEchoesNow = observation.unfocusedSearchEchoes.map { it.lowercase() }
                val existing = activeDraft
                if (existing != null && existing.packageId == packageId) {
                    val queryChanged = existing.query != q
                    val fieldChanged = existing.viewId != observation.focusedSearchField.viewId
                    existing.query = q
                    existing.viewId = observation.focusedSearchField.viewId
                    existing.updatedAtMs = nowMs
                    existing.visibleResultsTitlesWhileFocused.addAll(visibleTitlesNow)
                    existing.visibleEchoesWhileFocused.addAll(visibleEchoesNow)
                    // Only clear a pending submit/suggestion click when the query or field actually changed;
                    // an identical focused redraw before blur preserves the click and its original expiry.
                    if (queryChanged || fieldChanged) {
                        existing.submitClickAtMs = null
                        existing.clickedQuery = null
                    }
                } else {
                    activeDraft = Draft(
                        packageId = packageId,
                        engine = engine,
                        dedupeScope = dedupeScope,
                        conservativeChatApp = conservative,
                        isGenericInApp = isGeneric,
                        source = draftSource,
                        query = q,
                        viewId = observation.focusedSearchField.viewId,
                        updatedAtMs = nowMs,
                        visibleResultsTitlesWhileFocused = visibleTitlesNow.toMutableSet(),
                        visibleEchoesWhileFocused = visibleEchoesNow.toMutableSet(),
                    )
                }
            }
            return null
        }

        // Case 2: No search field is focused, and we hold a draft -> evaluate commit vs abandoned blur.
        val draft = activeDraft
        if (draft != null && draft.packageId == packageId) {
            val hadSubmitClick = draft.submitClickAtMs?.let { !isExpired(it, nowMs, clickTtlMs) } == true
            val echoes = observation.unfocusedSearchEchoes
                .filter { it.startsWith(draft.query, ignoreCase = true) }
            val expandedEcho = echoes.filter { it.length > draft.query.length }.minByOrNull { it.length }
            val newExpandedEcho = echoes
                .filter { it.length > draft.query.length && it.lowercase() !in draft.visibleEchoesWhileFocused }
                .minByOrNull { it.length }
            val exactEcho = echoes.any { it.length == draft.query.length }
            val queryCorrelatedResults = AppSearchPolicy.hasQueryCorrelatedResults(
                draftQuery = draft.query,
                resultsTitleCandidates = observation.resultsTitleCandidates,
                previouslyVisibleTitles = draft.visibleResultsTitlesWhileFocused,
            )
            val freshGoogleDirect = observation.googleDirectQuery?.takeIf {
                observation.googleDirectTitle == null ||
                    observation.googleDirectTitle !in draft.visibleResultsTitlesWhileFocused
            }

            val confirmedQuery: String? = when {
                // Independent explicit submit or suggestion click.
                hadSubmitClick -> {
                    draft.clickedQuery
                        ?: newExpandedEcho
                        ?: expandedEcho
                        ?: if (exactEcho) draft.query else draft.query
                }
                // Exact same editable search field remained visible unfocused:
                // NEVER emit from pre-existing suggestion previews or unrelated/pre-existing WebViews/tabs;
                // require a NEW recognized results-title format matching the exact normalized query
                // (or a fresh corroborated Google app results title).
                observation.sameEditableStillPresent -> {
                    when {
                        exactEcho && queryCorrelatedResults -> draft.query
                        newExpandedEcho != null && AppSearchPolicy.hasQueryCorrelatedResults(
                            draftQuery = newExpandedEcho,
                            resultsTitleCandidates = observation.resultsTitleCandidates,
                            previouslyVisibleTitles = draft.visibleResultsTitlesWhileFocused,
                        ) -> newExpandedEcho
                        freshGoogleDirect != null && freshGoogleDirect.equals(draft.query, ignoreCase = true) ->
                            freshGoogleDirect
                        else -> null
                    }
                }
                // Search EditText was replaced by a non-editable results screen echoing a NEW expanded suggestion.
                newExpandedEcho != null -> {
                    if (!draft.conservativeChatApp || isWindowStateChanged || queryCorrelatedResults) {
                        newExpandedEcho
                    } else {
                        null
                    }
                }
                // Search EditText was replaced by a non-editable results bar/header echoing the draft.
                exactEcho -> {
                    // Google app: a results bar that already showed this query during the edit is the old
                    // page coming back after an abandoned edit, not a submit (#1866 review).
                    val staleGoogleEcho = target is AppSearchPolicy.Target.GoogleApp &&
                        draft.query.lowercase() in draft.visibleEchoesWhileFocused &&
                        freshGoogleDirect == null
                    if (staleGoogleEcho) {
                        null
                    } else if (!draft.conservativeChatApp || isWindowStateChanged || queryCorrelatedResults) {
                        draft.query
                    } else {
                        null
                    }
                }
                // Google app corroborated direct results screen immediately after draft field closed.
                freshGoogleDirect != null -> freshGoogleDirect
                else -> null
            }

            if (confirmedQuery != null) {
                activeDraft = null
                if (target is AppSearchPolicy.Target.GoogleApp) {
                    rememberGoogleResults(confirmedQuery, nowMs)
                    observation.googleDirectQuery?.let { rememberGoogleResults(it, nowMs) }
                }
                val finalSource = if (target is AppSearchPolicy.Target.GoogleApp && !hadSubmitClick && freshGoogleDirect != null && !exactEcho && newExpandedEcho == null) {
                    SearchCaptureDiagPolicy.CaptureSource.GOOGLE_APP_RESULTS
                } else {
                    draft.source
                }
                if (confirmedQuery.length >= MIN_QUERY_CHARS) {
                    if (accept(draft.dedupeScope, confirmedQuery, nowMs)) {
                        return CapturedSearch(engine = draft.engine, query = confirmedQuery, source = finalSource)
                    }
                    lastWasDeduped = true
                }
                return null
            }

            // Google app: a results page that was already on screen during the edit is the old page, not a new
            // search. Remember it so its next redraw cannot emit through the no-draft path below (#1866 review).
            if (target is AppSearchPolicy.Target.GoogleApp && observation.googleDirectQuery != null && freshGoogleDirect == null) {
                rememberGoogleResults(observation.googleDirectQuery, nowMs)
            }

            // If the exact same EditText merely lost focus with unchanged text and NO results/submit signal,
            // drop the draft on window-state change or keep it bounded until TTL / clear / package switch
            // without ever emitting on unfocused blur.
            if (!observation.sameEditableStillPresent && isWindowStateChanged) {
                activeDraft = null
            }
            return null
        }

        // Case 3: Google app Path B — child landed directly on a loaded Google results screen
        // (e.g. from the home-screen Google search bar widget or Discover quick search).
        if (target is AppSearchPolicy.Target.GoogleApp && observation.googleDirectQuery != null) {
            val query = observation.googleDirectQuery
            // The same unchanged results page redrawn or returned to: already accounted for, stay silent.
            if (googleResultsAlreadySeen(query, nowMs)) {
                rememberGoogleResults(query, nowMs)
                return null
            }
            if (query.length >= MIN_QUERY_CHARS) {
                rememberGoogleResults(query, nowMs)
                if (accept(dedupeScope, query, nowMs)) {
                    return CapturedSearch(
                        engine = AppSearchPolicy.GOOGLE_APP_ENGINE,
                        query = query,
                        source = SearchCaptureDiagPolicy.CaptureSource.GOOGLE_APP_RESULTS,
                    )
                }
                lastWasDeduped = true
            }
        }

        return null
    }

    /**
     * Records and checks 60-second dedupe for `(dedupeScope, query)`.
     * Shared with browser Google searches via `dedupeScope = "google"` so a Google app -> Chrome Custom Tab
     * handoff within 60 seconds produces only one search event.
     */
    @Synchronized
    fun accept(dedupeScope: String, query: String, nowMs: Long): Boolean {
        val key = "${dedupeScope.trim().lowercase()}:${query.trim().lowercase()}"
        recent.entries.removeAll { nowMs - it.value >= dedupeWindowMs || nowMs < it.value }
        if (recent.containsKey(key)) return false
        recent[key] = nowMs
        while (recent.size > MAX_RECENT) recent.remove(recent.keys.first())
        return true
    }

    private fun pruneGoogleResults(nowMs: Long) {
        googleResultsSeen.entries.removeAll { nowMs - it.value >= GOOGLE_RESULTS_MEMORY_MS || nowMs < it.value }
    }

    private fun googleResultsAlreadySeen(query: String, nowMs: Long): Boolean {
        pruneGoogleResults(nowMs)
        return googleResultsSeen.containsKey(query.trim().lowercase())
    }

    private fun rememberGoogleResults(query: String, nowMs: Long) {
        pruneGoogleResults(nowMs)
        val key = query.trim().lowercase()
        googleResultsSeen.remove(key)
        googleResultsSeen[key] = nowMs
        while (googleResultsSeen.size > MAX_GOOGLE_RESULTS) googleResultsSeen.remove(googleResultsSeen.keys.first())
    }

    private fun isExpired(sinceMs: Long, nowMs: Long, ttlMs: Long): Boolean =
        nowMs < sinceMs || nowMs - sinceMs >= ttlMs

    companion object {
        const val DEDUPE_WINDOW_MS: Long = 60_000L
        const val DRAFT_TTL_MS: Long = 15_000L
        const val CLICK_TTL_MS: Long = 3_000L
        const val MIN_QUERY_CHARS: Int = 2
        private const val MAX_RECENT = 128
        /** Dedupe keys of generic in-app searches start with this ([AppSearchPolicy.dedupeScopeFor]). */
        private const val IN_APP_SCOPE_PREFIX = "${AppSearchPolicy.IN_APP_ENGINE}:"

        /** How long an unchanged Google results page stays "already reported" after it was last seen. */
        const val GOOGLE_RESULTS_MEMORY_MS: Long = 30 * 60_000L
        private const val MAX_GOOGLE_RESULTS = 32
    }
}
