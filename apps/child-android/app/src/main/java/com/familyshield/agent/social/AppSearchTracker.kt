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
 *    drops any active draft.
 *
 * Not thread-safe; owned by the accessibility thread like [YouTubeSearchTracker].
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
    private var lastWasDeduped = false

    /** True once after [onScreenObserved] confirmed a search that the 60-second dedupe then dropped. */
    fun consumeDeduped(): Boolean {
        val deduped = lastWasDeduped
        lastWasDeduped = false
        return deduped
    }

    fun hasDraft(): Boolean = activeDraft != null

    fun hasDraftFor(packageId: String): Boolean = activeDraft?.packageId == packageId

    fun activeDraftQueryFor(packageId: String): String? =
        activeDraft?.takeIf { it.packageId == packageId }?.query

    fun activeDraftViewIdFor(packageId: String): String? =
        activeDraft?.takeIf { it.packageId == packageId }?.viewId

    fun clearDraft() {
        activeDraft = null
    }

    fun onPackageChanged(nextPackage: String) {
        if (activeDraft != null && activeDraft?.packageId != nextPackage) {
            activeDraft = null
        }
    }

    /**
     * Records an explicit submit button or suggestion item click for [packageId] while a draft is active.
     */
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
            else -> return null
        }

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
            if (query.length >= MIN_QUERY_CHARS) {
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
    fun accept(dedupeScope: String, query: String, nowMs: Long): Boolean {
        val key = "${dedupeScope.trim().lowercase()}:${query.trim().lowercase()}"
        recent.entries.removeAll { nowMs - it.value >= dedupeWindowMs || nowMs < it.value }
        if (recent.containsKey(key)) return false
        recent[key] = nowMs
        while (recent.size > MAX_RECENT) recent.remove(recent.keys.first())
        return true
    }

    private fun isExpired(sinceMs: Long, nowMs: Long, ttlMs: Long): Boolean =
        nowMs < sinceMs || nowMs - sinceMs >= ttlMs

    companion object {
        const val DEDUPE_WINDOW_MS: Long = 60_000L
        const val DRAFT_TTL_MS: Long = 15_000L
        const val CLICK_TTL_MS: Long = 3_000L
        const val MIN_QUERY_CHARS: Int = 2
        private const val MAX_RECENT = 128
    }
}
