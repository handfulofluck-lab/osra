package com.familyshield.agent.social

import android.content.Context
import android.os.Build
import android.util.Log
import android.view.accessibility.AccessibilityEvent
import android.view.accessibility.AccessibilityNodeInfo
import com.familyshield.agent.data.AgentSettings
import com.familyshield.agent.data.ConsentState
import com.familyshield.agent.data.RuleRepository
import com.familyshield.agent.network.ApiService
import com.familyshield.agent.network.dto.SearchEventDto
import dagger.hilt.android.qualifiers.ApplicationContext
import javax.inject.Inject
import javax.inject.Singleton
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch

/**
 * #1436: searches on Google, Bing, DuckDuckGo, Yahoo, Yandex, Brave, Ecosia, Startpage and Baidu, read from the
 * results address in every listed browser (normal and private tabs), go the same way with their engine's id and
 * the parent's `web_search` switch instead of the YouTube one.
 *
 * #1305 item 4: YouTube searches, from the YouTube app's own search field and from `youtube.com/results` in a
 * browser's address bar, sent to `POST /v1/content/search-event` (engine `youtube`). The server scores each one,
 * stores it for the parent's Social tab ("Searched: …") and raises the existing search alert on a concerning one.
 *
 * Gated exactly like YouTube comments: consent paused or the parent's YouTube switch off means nothing is read
 * and any draft is dropped; a send waiting on a retry re-checks both before every attempt, and the server
 * re-checks the switch at ingestion (osra-security#105). Text is redacted by [SearchQueryPolicy] before it leaves the phone.
 *
 * The decisions live in [SearchQueryPolicy], [SearchCaptureDiagPolicy] and [YouTubeSearchTracker] (JVM-tested);
 * this class only reads nodes and sends. Called from the accessibility thread for the window in front.
 */
@Singleton
class SearchCapture internal constructor(
    private val api: ApiService,
    private val settings: AgentSettings,
    private val rules: RuleRepository,
    private val consent: ConsentState,
    ioDispatcher: CoroutineDispatcher = Dispatchers.IO,
    private val packageCategoryResolver: (String) -> Int? = { null },
    private val retryDelaysMs: LongArray = RETRY_DELAYS_MS,
) {
    @Inject constructor(
        @ApplicationContext context: Context,
        api: ApiService,
        settings: AgentSettings,
        rules: RuleRepository,
        consent: ConsentState,
    ) : this(
        api = api,
        settings = settings,
        rules = rules,
        consent = consent,
        ioDispatcher = Dispatchers.IO,
        packageCategoryResolver = { pkg -> resolveAppCategory(context, pkg) },
    )

    private val scope = CoroutineScope(SupervisorJob() + ioDispatcher)
    private val tracker = YouTubeSearchTracker()
    private val appTracker = AppSearchTracker()
    private val skipLogThrottle = SearchCaptureDiagPolicy.SkipLogThrottle()
    private var lastPackage: String? = null

    /**
     * #1866 (Codex osra-security#157): the consent pause epoch read at the start of the event being processed.
     * A withdrawal during the scan moves it even if consent is granted again before the scan ends, so the
     * scan and its queued upload are dropped. Accessibility thread only.
     */
    private var scanEpoch: Long = 0L
    private var lastBrowserReadAt = 0L

    /**
     * Flip4, 11 Dec: the page address each read finds in a browser's unfocused address bar, offered before the
     * search check. Returning true means the page was blocked ([com.familyshield.agent.vpn.UrlCategoryGuard]) and
     * this read stops there. Set by the accessibility service; null in tests and before it binds.
     */
    @Volatile var onAddressRead: ((pkg: String, address: String?) -> Boolean)? = null

    /** Only a listed, visible foreground browser control can supply a visit for #1817. */
    @Volatile var onForegroundPageRead: ((address: String?) -> Unit)? = null

    /**
     * #1866: true (after clearing every remembered search text) when consent is paused, was withdrawn at any point
     * since this event started (epoch moved, even if granted again), or `web_search` is off.
     * Called after a scan wrote to [appTracker], so a pause that landed mid-scan leaves no text behind.
     */
    /**
     * Consent withdrawn (or withdrawn and re-granted) while a scan ran: forget every search text and drop the result.
     * The scan's own switch turned off meanwhile (`web_search` for web targets, `in_app_search` for generic in-app,
     * #1863): forget that switch's texts and drop the result; the other switch is not involved.
     */
    private fun dropIfMonitoringStopped(switch: String = WEB_SEARCH_KEY): Boolean {
        if (consent.pauseEpoch() != scanEpoch || consent.isPaused()) {
            appTracker.clearAll()
            return true
        }
        if (rules.socialMonitoringEnabled(switch)) return false
        if (switch == IN_APP_SEARCH_KEY) appTracker.clearGenericInAppDraft() else appTracker.clearWebSearchDraft()
        return true
    }

    init {
        consent.addListener { paused ->
            if (paused) {
                tracker.clear()
                appTracker.clearAll()
            }
        }
    }

    /**
     * #1815: lightweight click signal for submit buttons and search suggestion taps while an in-app
     * or Google-app search draft is active. Zero tree walk; immediate no-op when no draft is held.
     */
    fun onViewClicked(
        event: AccessibilityEvent,
        nowMs: Long = System.currentTimeMillis(),
        foregroundPackage: String? = null,
    ) {
        if (consent.isPaused()) {
            appTracker.clearAll()
            return
        }
        if (!appTracker.hasDraft()) return
        val pkg = foregroundPackage ?: event.packageName?.toString() ?: return
        val draftEngine = appTracker.activeDraftEngineFor(pkg) ?: return
        if (!rules.socialMonitoringEnabled(switchKey(draftEngine))) {
            if (draftEngine == AppSearchPolicy.IN_APP_ENGINE) {
                appTracker.clearGenericInAppDraft()
            } else {
                appTracker.clearWebSearchDraft()
            }
            return
        }
        val draftQuery = appTracker.activeDraftQueryFor(pkg) ?: return
        val source = event.source ?: return
        try {
            val signal = AppSearchPolicy.classifyClick(snapshotNode(source), draftQuery)
            appTracker.onClickSignal(pkg, signal, nowMs)
        } catch (_: RuntimeException) {
            // Stale node; never interrupt foreground UI.
        } finally {
            runCatching { source.recycle() }
        }
    }

    fun onAccessibilityEvent(
        event: AccessibilityEvent,
        root: () -> AccessibilityNodeInfo?,
        nowMs: Long = System.currentTimeMillis(),
        foregroundPackage: String? = null,
    ) {
        if (event.eventType == AccessibilityEvent.TYPE_VIEW_CLICKED) {
            onViewClicked(event, nowMs = nowMs, foregroundPackage = foregroundPackage)
            return
        }
        // Read before the pause check, so a withdrawal after this point is seen by the post-scan check.
        scanEpoch = consent.pauseEpoch()
        val pkg = foregroundPackage ?: event.packageName?.toString() ?: return
        val target = AppSearchPolicy.classifyPackage(
            packageId = pkg,
            appCategory = packageCategoryResolver(pkg),
        )
        val logPkg = if (target is AppSearchPolicy.Target.GenericInApp) IN_APP_LOG_LABEL else pkg
        if (consent.isPaused()) {
            tracker.clear()
            appTracker.clearAll()
            lastPackage = pkg
            if (target is AppSearchPolicy.Target.Browser ||
                target is AppSearchPolicy.Target.YoutubeApp ||
                target is AppSearchPolicy.Target.GoogleApp ||
                target is AppSearchPolicy.Target.MonitoredApp ||
                target is AppSearchPolicy.Target.GenericInApp
            ) {
                logSkipped(logPkg, SearchCaptureDiagPolicy.SkipReason.CONSENT_PAUSED, nowMs)
            }
            return
        }
        val youtubeOn = rules.socialMonitoringEnabled(YOUTUBE_APP_KEY)
        val webSearchOn = rules.socialMonitoringEnabled(WEB_SEARCH_KEY)
        val inAppSearchOn = rules.socialMonitoringEnabled(IN_APP_SEARCH_KEY)
        if (!youtubeOn) tracker.clear()
        if (!webSearchOn) appTracker.clearWebSearchDraft()
        if (!inAppSearchOn) appTracker.clearGenericInAppDraft()
        if (pkg != lastPackage) {
            // Leaving YouTube or an app with an uncommitted draft: it was never submitted, so it is dropped (osra#1331).
            if (lastPackage?.let(SearchQueryPolicy::isYoutubeApp) == true) tracker.clear()
            appTracker.onPackageChanged(pkg)
            lastPackage = pkg
        }
        if (target is AppSearchPolicy.Target.Excluded || target is AppSearchPolicy.Target.Unsupported) return
        if (target is AppSearchPolicy.Target.YoutubeApp && !youtubeOn) {
            logSkipped(pkg, SearchCaptureDiagPolicy.SkipReason.SWITCH_OFF, nowMs)
            return
        }
        if ((target is AppSearchPolicy.Target.GoogleApp ||
                target is AppSearchPolicy.Target.MonitoredApp) && !webSearchOn
        ) {
            logSkipped(pkg, SearchCaptureDiagPolicy.SkipReason.SWITCH_OFF, nowMs)
            return
        }
        if (target is AppSearchPolicy.Target.GenericInApp && !inAppSearchOn) {
            logSkipped(IN_APP_LOG_LABEL, SearchCaptureDiagPolicy.SkipReason.SWITCH_OFF, nowMs)
            return
        }
        val fgOverride = foregroundPackage != null && foregroundPackage != event.packageName?.toString()
        var rootTier = AccessibilityRootHelper.RootTier.NONE
        val (resolvedRoot, cleanup) = AccessibilityRootHelper.rootProviderWithCleanup(
            event = event,
            pkg = pkg,
            activeProvider = root,
            onTier = { rootTier = it },
        )
        try {
            when (target) {
                AppSearchPolicy.Target.YoutubeApp -> onYoutube(event, pkg, resolvedRoot, { rootTier }, fgOverride, nowMs)
                AppSearchPolicy.Target.Browser -> onBrowser(pkg, resolvedRoot, { rootTier }, fgOverride, nowMs)
                AppSearchPolicy.Target.GoogleApp,
                is AppSearchPolicy.Target.MonitoredApp,
                AppSearchPolicy.Target.GenericInApp,
                -> onAppSearch(event, pkg, target, resolvedRoot, { rootTier }, fgOverride, nowMs)
                is AppSearchPolicy.Target.Unsupported,
                AppSearchPolicy.Target.Excluded,
                -> Unit
            }
        } catch (e: RuntimeException) {
            // A node can go stale between the event and the read; rate-limit and log only fixed exception class name.
            val errType = e.javaClass.simpleName
            val decision = skipLogThrottle.evaluate("$logPkg:read_error:$errType", nowMs)
            if (decision.emit) {
                Log.w(TAG, SearchCaptureDiagPolicy.formatReadError(errType))
            }
        } finally {
            cleanup()
        }
    }

    private fun onYoutube(
        event: AccessibilityEvent,
        pkg: String,
        root: () -> AccessibilityNodeInfo?,
        rootTier: () -> AccessibilityRootHelper.RootTier,
        fgOverride: Boolean,
        nowMs: Long,
    ) {
        val source = event.source
        if (source != null) {
            try {
                if (source.viewIdResourceName == SearchQueryPolicy.YOUTUBE_SEARCH_FIELD_ID) {
                    if (source.isFocused || !tracker.hasDraft()) {
                        tracker.onFieldText(fieldQuery(source))
                        return
                    }
                }
            } finally {
                runCatching { source.recycle() }
            }
        }
        val r = root() ?: run {
            if (tracker.hasDraft()) {
                logSkipped(pkg, SearchCaptureDiagPolicy.SkipReason.ROOT_NULL, nowMs)
            } else {
                logSkipped(pkg, SearchCaptureDiagPolicy.SkipReason.NO_DRAFT, nowMs)
            }
            return
        }
        try {
            if (!SearchCaptureDiagPolicy.isMatchingRootPackage(pkg, r.packageName?.toString())) {
                logSkipped(pkg, SearchCaptureDiagPolicy.SkipReason.ROOT_FOREIGN, nowMs, foreignPkg = r.packageName?.toString())
                return
            }
            val field = r.findAccessibilityNodeInfosByViewId(SearchQueryPolicy.YOUTUBE_SEARCH_FIELD_ID)
                .firstOrNull { it.isVisibleToUser && it.isFocused }
            if (field != null) {
                // Still typing (or seeding a draft when event.source was null after rebind — #1580).
                tracker.onFieldText(fieldQuery(field))
                return
            }
            if (!tracker.hasDraft()) {
                logSkipped(pkg, SearchCaptureDiagPolicy.SkipReason.NO_DRAFT, nowMs)
                return
            }
            val visible = ArrayList<String>()
            collectSearchTexts(r, visible, depth = 0)
            val query = tracker.onFieldGone(nowMs, visible)
            if (query == null) {
                logSkipped(pkg, SearchCaptureDiagPolicy.SkipReason.NOT_CONFIRMED, nowMs)
                return
            }
            Log.i(
                TAG,
                SearchCaptureDiagPolicy.formatCaptured(
                    engine = YOUTUBE_ENGINE,
                    source = SearchCaptureDiagPolicy.CaptureSource.YOUTUBE_APP,
                    rootTier = rootTier().wire,
                    fgOverride = fgOverride,
                ),
            )
            send(query, YOUTUBE_ENGINE)
        } finally {
            runCatching { r.recycle() }
        }
    }

    private fun fieldQuery(node: AccessibilityNodeInfo): String? = SearchQueryPolicy.appQuery(
        packageId = node.packageName?.toString().orEmpty(),
        isEditableField = node.isEditable || node.className?.toString()?.endsWith("EditText") == true,
        text = node.text?.toString(),
        hint = node.hintText?.toString(),
    )

    /** Texts in search/query controls on the screen that replaced the field (a tapped suggestion's full query). */
    private fun collectSearchTexts(node: AccessibilityNodeInfo, out: MutableList<String>, depth: Int) {
        if (depth > MAX_DEPTH || out.size >= MAX_CANDIDATES) return
        val id = node.viewIdResourceName.orEmpty().lowercase()
        if (node.isVisibleToUser && ("search" in id || "query" in id)) {
            node.text?.toString()?.takeIf { it.isNotBlank() }?.let(out::add)
        }
        for (i in 0 until node.childCount) {
            val child = node.getChild(i) ?: continue
            collectSearchTexts(child, out, depth + 1)
        }
    }

    private fun onBrowser(
        pkg: String,
        root: () -> AccessibilityNodeInfo?,
        rootTier: () -> AccessibilityRootHelper.RootTier,
        fgOverride: Boolean,
        nowMs: Long,
    ) {
        if (SearchCaptureDiagPolicy.shouldThrottleBrowserRead(lastBrowserReadAt, nowMs, BROWSER_READ_INTERVAL_MS)) {
            logSkipped(pkg, SearchCaptureDiagPolicy.SkipReason.THROTTLED, nowMs)
            return
        }
        val r = root()
        if (r == null) {
            // #1580: do not burn the 750 ms throttle slot when no root is available yet.
            logSkipped(pkg, SearchCaptureDiagPolicy.SkipReason.ROOT_NULL, nowMs)
            return
        }
        try {
            val rootPkg = r.packageName?.toString()
            if (!SearchCaptureDiagPolicy.isMatchingRootPackage(pkg, rootPkg)) {
                logSkipped(pkg, SearchCaptureDiagPolicy.SkipReason.ROOT_FOREIGN, nowMs, foreignPkg = rootPkg)
                return
            }
            lastBrowserReadAt = nowMs
            var sawListedBar = false
            var sawFocusedListedBar = false
            var sawUnfocusedListedBar = false
            val unfocusedListedBars = ArrayList<AddressBarReading>()
            for (id in SearchQueryPolicy.BROWSER_ADDRESS_BAR_IDS[pkg].orEmpty()) {
                for (node in r.findAccessibilityNodeInfosByViewId(id)) {
                    sawListedBar = true
                    // A focused address bar is being edited; its text is a draft, not the page the child is on.
                    if (node.isFocused) {
                        sawFocusedListedBar = true
                        continue
                    }
                    // #1819 (Codex review): never read text from hidden or password-flagged controls.
                    if (!node.isVisibleToUser || node.isPassword) continue
                    sawUnfocusedListedBar = true
                    val address = node.text?.toString()
                    if (onAddressRead?.invoke(pkg, address) == true) return
                    onForegroundPageRead?.invoke(address)
                    val search = SearchQueryPolicy.browserSearch(pkg, node.viewIdResourceName, address)
                    if (search != null) {
                        sendBrowserSearch(pkg, search, SearchCaptureDiagPolicy.CaptureSource.BROWSER_LISTED, rootTier().wire, fgOverride, nowMs)
                        return
                    }
                    unfocusedListedBars.add(
                        AddressBarReading(
                            viewId = node.viewIdResourceName,
                            text = address,
                            hint = node.hintText?.toString(),
                        ),
                    )
                }
            }
            if (sawListedBar) {
                if (sawUnfocusedListedBar && tryResolveElidedBrowserSearch(pkg, r, unfocusedListedBars, allowLookalike = false, rootTier().wire, fgOverride, nowMs)) {
                    return
                }
                val reason = if (!sawUnfocusedListedBar && sawFocusedListedBar) {
                    SearchCaptureDiagPolicy.SkipReason.BAR_FOCUSED
                } else {
                    SearchCaptureDiagPolicy.SkipReason.NO_QUERY
                }
                logSkipped(pkg, reason, nowMs)
                return
            }
            // #1436: none of this browser's listed address-bar ids is on screen (a renamed id after a browser update, or
            // a browser whose id we have not seen on a handset). Read a control whose id looks like an address bar.
            val candidates = ArrayList<AccessibilityNodeInfo>()
            collectAddressBarLike(r, candidates, depth = 0)
            if (candidates.isEmpty()) {
                logSkipped(pkg, SearchCaptureDiagPolicy.SkipReason.BAR_MISSING, nowMs)
                return
            }
            val unfocusedLookalikes = ArrayList<AddressBarReading>()
            for (node in candidates) {
                val address = node.text?.toString()
                if (onAddressRead?.invoke(pkg, address) == true) return
                val search = SearchQueryPolicy.browserSearch(pkg, node.viewIdResourceName, address, allowLookalike = true)
                if (search != null) {
                    sendBrowserSearch(pkg, search, SearchCaptureDiagPolicy.CaptureSource.BROWSER_LOOKALIKE, rootTier().wire, fgOverride, nowMs)
                    return
                }
                unfocusedLookalikes.add(
                    AddressBarReading(
                        viewId = node.viewIdResourceName,
                        text = address,
                        hint = node.hintText?.toString(),
                    ),
                )
            }
            if (tryResolveElidedBrowserSearch(pkg, r, unfocusedLookalikes, allowLookalike = true, rootTier().wire, fgOverride, nowMs)) {
                return
            }
            logSkipped(pkg, SearchCaptureDiagPolicy.SkipReason.NO_QUERY, nowMs)
        } finally {
            runCatching { r.recycle() }
        }
    }

    private data class AddressBarReading(
        val viewId: String?,
        val text: String?,
        val hint: String?,
    )

    /**
     * #1819: fallback when an unfocused browser address bar does not expose a full `?q=` URL —
     * either Shape 1 (host-only Custom Tab / elided bar on a search engine host) or Shape 2
     * (committed search terms in the omnibox). Walks bounded page signals ONLY when an unfocused bar
     * qualifies as one of those two shapes (never on regular non-search hosts like `scribd.com`).
     */
    private fun tryResolveElidedBrowserSearch(
        pkg: String,
        root: AccessibilityNodeInfo,
        bars: List<AddressBarReading>,
        allowLookalike: Boolean,
        rootTier: String,
        fgOverride: Boolean,
        nowMs: Long,
    ): Boolean {
        val hasHostOnly = bars.any { bar -> SearchQueryPolicy.searchEngineHost(bar.text) != null }
        val hasOmnibox = bars.any { bar ->
            SearchQueryPolicy.isOmniboxTermsBarId(bar.viewId) &&
                SearchQueryPolicy.isOmniboxTermsCandidate(bar.text, bar.hint)
        }
        val shape = when {
            hasHostOnly -> SearchCaptureDiagPolicy.ElidedShape.HOST_ONLY
            hasOmnibox -> SearchCaptureDiagPolicy.ElidedShape.OMNIBOX
            else -> SearchCaptureDiagPolicy.ElidedShape.NONE
        }
        if (shape == SearchCaptureDiagPolicy.ElidedShape.NONE) {
            logElidedProbe(pkg, shape, titles = 0, fields = 0, nowMs = nowMs)
            return false
        }

        val signals = collectBrowserPageSignals(pkg, root)
        logElidedProbe(pkg, shape, titles = signals.pageTitles.size, fields = signals.inPageFields.size, nowMs = nowMs)
        if (signals.pageTitles.isEmpty() && signals.inPageFields.isEmpty()) return false

        for (bar in bars) {
            val hostOnly = SearchQueryPolicy.hostOnlyBrowserSearch(
                packageId = pkg,
                viewId = bar.viewId,
                addressBarText = bar.text,
                signals = signals,
                allowLookalike = allowLookalike,
            )
            if (hostOnly != null) {
                sendBrowserSearch(pkg, hostOnly, SearchCaptureDiagPolicy.CaptureSource.BROWSER_HOST_ONLY, rootTier, fgOverride, nowMs)
                return true
            }
        }
        for (bar in bars) {
            val omniboxTerms = SearchQueryPolicy.omniboxTermsBrowserSearch(
                packageId = pkg,
                viewId = bar.viewId,
                addressBarText = bar.text,
                addressBarHint = bar.hint,
                signals = signals,
                allowLookalike = allowLookalike,
            )
            if (omniboxTerms != null) {
                sendBrowserSearch(pkg, omniboxTerms, SearchCaptureDiagPolicy.CaptureSource.BROWSER_OMNIBOX_TERMS, rootTier, fgOverride, nowMs)
                return true
            }
        }
        return false
    }

    private fun collectBrowserPageSignals(pkg: String, root: AccessibilityNodeInfo): SearchQueryPolicy.BrowserPageSignals {
        val titles = LinkedHashSet<String>()
        val inPageFields = ArrayList<SearchQueryPolicy.InPageField>()
        for (titleId in listOf("$pkg:id/title_bar", "$pkg:id/custom_tab_title")) {
            for (node in root.findAccessibilityNodeInfosByViewId(titleId).orEmpty()) {
                if (titles.size >= MAX_PAGE_TITLES) break
                if (!node.isVisibleToUser) continue
                node.text?.toString()?.trim()?.takeIf { it.isNotEmpty() }?.let(titles::add)
            }
        }
        val visited = intArrayOf(0)
        walkBrowserPage(root, titles, inPageFields, insideWebView = false, depth = 0, visited = visited)
        return SearchQueryPolicy.BrowserPageSignals(
            pageTitles = titles.toList(),
            inPageFields = inPageFields,
        )
    }

    private fun walkBrowserPage(
        node: AccessibilityNodeInfo,
        titles: MutableSet<String>,
        inPageFields: MutableList<SearchQueryPolicy.InPageField>,
        insideWebView: Boolean,
        depth: Int,
        visited: IntArray,
    ) {
        if (depth > MAX_PAGE_DEPTH || visited[0] >= MAX_PAGE_NODES) return
        if (titles.size >= MAX_PAGE_TITLES && inPageFields.size >= MAX_IN_PAGE_FIELDS) return
        visited[0] += 1
        if (!node.isVisibleToUser) return

        val cls = node.className?.toString().orEmpty()
        val isWebView = cls == "android.webkit.WebView" || cls.endsWith(".WebView")
        if (isWebView && titles.size < MAX_PAGE_TITLES) {
            node.text?.toString()?.trim()?.takeIf { it.isNotEmpty() }?.let(titles::add)
            node.contentDescription?.toString()?.trim()?.takeIf { it.isNotEmpty() }?.let(titles::add)
        }
        val nowInWebView = insideWebView || isWebView
        if (nowInWebView && inPageFields.size < MAX_IN_PAGE_FIELDS && !node.isFocused && !node.isPassword) {
            val isEditable = node.isEditable || cls.endsWith("EditText")
            if (isEditable) {
                val raw = node.text?.toString()?.trim().orEmpty()
                val hint = node.hintText?.toString()?.trim()
                if (raw.isNotEmpty() && (hint == null || !raw.equals(hint, ignoreCase = true))) {
                    val roleDesc = runCatching {
                        node.extras?.getCharSequence(ROLE_DESCRIPTION_KEY)?.toString()
                    }.getOrNull()
                    val hasSearchRole = SearchQueryPolicy.isWebSearchBoxRole(
                        viewId = node.viewIdResourceName,
                        roleDescription = roleDesc,
                        hint = hint,
                        contentDescription = node.contentDescription?.toString(),
                    )
                    inPageFields.add(SearchQueryPolicy.InPageField(text = raw, hasSearchBoxRole = hasSearchRole))
                }
            }
        }
        for (i in 0 until node.childCount) {
            if (visited[0] >= MAX_PAGE_NODES) return
            val child = node.getChild(i) ?: continue
            walkBrowserPage(child, titles, inPageFields, nowInWebView, depth + 1, visited)
        }
    }

    private fun collectAddressBarLike(node: AccessibilityNodeInfo, out: MutableList<AccessibilityNodeInfo>, depth: Int) {
        // The toolbar sits near the top of the tree; the page's own nodes below it can run to thousands, so the walk
        // stops at a shallow depth rather than reading the page every 750 ms.
        if (depth > MAX_TOOLBAR_DEPTH || out.size >= MAX_CANDIDATES) return
        if (node.isVisibleToUser && !node.isFocused && !node.isPassword && SearchQueryPolicy.isAddressBarLikeId(node.viewIdResourceName)) {
            out.add(node)
        }
        for (i in 0 until node.childCount) {
            val child = node.getChild(i) ?: continue
            collectAddressBarLike(child, out, depth + 1)
        }
    }

    /**
     * #1815: committed search capture for the Google app, supported monitored apps, and scoped generic
     * third-party apps. Never emits raw keystrokes, never exposes generic package names on wire or logs.
     */
    private fun onAppSearch(
        event: AccessibilityEvent,
        pkg: String,
        target: AppSearchPolicy.Target,
        root: () -> AccessibilityNodeInfo?,
        rootTier: () -> AccessibilityRootHelper.RootTier,
        fgOverride: Boolean,
        nowMs: Long,
    ) {
        val isStateChange = event.eventType == AccessibilityEvent.TYPE_WINDOW_STATE_CHANGED
        val logPkg = if (target is AppSearchPolicy.Target.GenericInApp) IN_APP_LOG_LABEL else pkg

        val sourceSnap = event.source?.let { src ->
            try {
                snapshotNode(src)
            } finally {
                runCatching { src.recycle() }
            }
        }
        val sourceIsFocusedSearch = sourceSnap != null &&
            sourceSnap.isFocused &&
            AppSearchPolicy.isSearchInputField(sourceSnap, target)

        val r = root()
        if (r == null) {
            if (sourceIsFocusedSearch && sourceSnap != null) {
                // Fallback when root is transiently null while typing: fail closed by marking
                // hasResultsIndicator = true so a pre-existing tab/WebView is never mistaken for a transition.
                val obs = AppSearchPolicy.ScreenObservation(
                    focusedSearchField = sourceSnap,
                    focusedSearchQuery = AppSearchPolicy.extractFieldQuery(sourceSnap, target),
                    unfocusedSearchEchoes = emptyList(),
                    sameEditableStillPresent = false,
                    hasResultsIndicator = true,
                    resultsTitleCandidates = emptyList(),
                    googleDirectQuery = null,
                )
                appTracker.onScreenObserved(pkg, target, obs, isStateChange, nowMs)
                dropIfMonitoringStopped(scanSwitch(target))
                return
            }
            if (appTracker.hasDraftFor(pkg) || target is AppSearchPolicy.Target.GoogleApp) {
                logSkipped(logPkg, SearchCaptureDiagPolicy.SkipReason.ROOT_NULL, nowMs)
            }
            return
        }
        try {
            val rootPkg = r.packageName?.toString()
            if (!SearchCaptureDiagPolicy.isMatchingRootPackage(pkg, rootPkg)) {
                if (appTracker.hasDraftFor(pkg) || target is AppSearchPolicy.Target.GoogleApp) {
                    // #1856: never log raw foreground or foreign package on the generic in-app path.
                    logSkipped(logPkg, SearchCaptureDiagPolicy.SkipReason.ROOT_FOREIGN, nowMs)
                }
                return
            }
            val snapshots = ArrayList<AppSearchPolicy.NodeSnapshot>(32)
            val isGoogleApp = target is AppSearchPolicy.Target.GoogleApp
            collectAppSnapshots(
                node = r,
                out = snapshots,
                depth = 0,
                visited = intArrayOf(0),
                pruneWebViewChildren = isGoogleApp,
            )
            if (isGoogleApp) {
                appendGoogleAppDirectMatches(r, snapshots)
            }
            val rawObservation = AppSearchPolicy.observeScreen(
                target = target,
                nodes = snapshots,
                activeDraftViewId = appTracker.activeDraftViewIdFor(pkg),
            )
            val observation = if (rawObservation.focusedSearchField == null && sourceIsFocusedSearch && sourceSnap != null) {
                rawObservation.copy(
                    focusedSearchField = sourceSnap,
                    focusedSearchQuery = AppSearchPolicy.extractFieldQuery(sourceSnap, target),
                )
            } else {
                rawObservation
            }
            val hadDraft = appTracker.hasDraftFor(pkg)
            val captured = appTracker.onScreenObserved(
                packageId = pkg,
                target = target,
                observation = observation,
                isWindowStateChanged = isStateChange,
                nowMs = nowMs,
            )
            // Consent withdrawn or web_search turned off while this scan ran: the listener's reset may have run
            // before the scan wrote to the tracker, so clear again and drop the result (#1866 review).
            if (dropIfMonitoringStopped(scanSwitch(target))) return
            if (captured == null) {
                // A draft that disappears without a capture means the results screen wasn't
                // recognised: log it (rate-limited, no query text) so a miss is visible on device.
                if (appTracker.consumeDeduped()) {
                    logSkipped(logPkg, SearchCaptureDiagPolicy.SkipReason.DEDUPED, nowMs)
                } else if (hadDraft && !appTracker.hasDraftFor(pkg)) {
                    logSkipped(logPkg, SearchCaptureDiagPolicy.SkipReason.NOT_CONFIRMED, nowMs)
                }
                return
            }
            Log.i(
                TAG,
                SearchCaptureDiagPolicy.formatCaptured(
                    engine = captured.engine,
                    source = captured.source,
                    rootTier = rootTier().wire,
                    fgOverride = fgOverride,
                ),
            )
            send(captured.query, captured.engine)
        } finally {
            runCatching { r.recycle() }
        }
    }

    private fun collectAppSnapshots(
        node: AccessibilityNodeInfo,
        out: MutableList<AppSearchPolicy.NodeSnapshot>,
        depth: Int,
        visited: IntArray,
        pruneWebViewChildren: Boolean,
    ) {
        if (depth > MAX_APP_DEPTH || visited[0] >= MAX_APP_NODES) return
        visited[0] += 1
        if (!node.isVisibleToUser) return
        val snap = snapshotNode(node)
        out.add(snap)
        // On the Google app, keep the WebView node itself (for title/surface checks) without
        // descending into its hundreds of inner web DOM children, which could exhaust MAX_APP_NODES
        // before native SRP siblings. Non-Google apps keep their existing traversal unchanged.
        if (pruneWebViewChildren) {
            val cls = snap.className.orEmpty()
            if (cls == "android.webkit.WebView" || cls.endsWith(".WebView")) return
        }
        for (i in 0 until node.childCount) {
            if (visited[0] >= MAX_APP_NODES) return
            val child = node.getChild(i) ?: continue
            collectAppSnapshots(child, out, depth + 1, visited, pruneWebViewChildren)
        }
    }

    /**
     * Supplements bounded DFS for the Google app with direct platform `findAccessibilityNodeInfosByViewId`
     * lookups so input or SRP controls nested beyond [MAX_APP_DEPTH] remain reachable.
     *
     * Bounds total newly appended snapshots to [MAX_GOOGLE_DIRECT_SNAPSHOTS] and recycles every
     * returned node handle (even when skipped or past the cap).
     */
    private fun appendGoogleAppDirectMatches(
        root: AccessibilityNodeInfo,
        out: MutableList<AppSearchPolicy.NodeSnapshot>,
    ) {
        val seen = HashSet<AppSearchPolicy.NodeSnapshot>(out)
        var added = 0
        for (viewId in AppSearchPolicy.googleAppDirectLookupViewIds) {
            if (added >= MAX_GOOGLE_DIRECT_SNAPSHOTS) break
            val matches = runCatching { root.findAccessibilityNodeInfosByViewId(viewId) }.getOrNull().orEmpty()
            for (match in matches) {
                try {
                    if (added >= MAX_GOOGLE_DIRECT_SNAPSHOTS || !match.isVisibleToUser) continue
                    val snap = snapshotNode(match)
                    if (seen.add(snap)) {
                        out.add(snap)
                        added += 1
                    }
                } finally {
                    if (match !== root) runCatching { match.recycle() }
                }
            }
        }
    }

    private fun snapshotNode(node: AccessibilityNodeInfo): AppSearchPolicy.NodeSnapshot {
        val roleDesc = runCatching {
            node.extras?.getCharSequence(ROLE_DESCRIPTION_KEY)?.toString()
        }.getOrNull()
        val multiLine = runCatching { node.isMultiLine }.getOrDefault(false)
        val inputType = runCatching { node.inputType }.getOrDefault(0)
        return AppSearchPolicy.NodeSnapshot(
            viewId = node.viewIdResourceName,
            className = node.className?.toString(),
            text = node.text?.toString(),
            hintText = node.hintText?.toString(),
            contentDescription = node.contentDescription?.toString(),
            roleDescription = roleDesc,
            isEditable = node.isEditable,
            isFocused = node.isFocused,
            isPassword = node.isPassword,
            isVisibleToUser = node.isVisibleToUser,
            isMultiLine = multiLine,
            inputType = inputType,
            isClickable = node.isClickable,
        )
    }

    /**
     * A YouTube results page stays under the parent's YouTube switch; a web engine's results page goes under the
     * web-search switch (#1436, absent means on, like every social switch). Same dedupe for both.
     */
    private fun sendBrowserSearch(
        pkg: String,
        search: SearchQueryPolicy.BrowserSearch,
        source: SearchCaptureDiagPolicy.CaptureSource,
        rootTier: String,
        fgOverride: Boolean,
        nowMs: Long,
    ) {
        val key = switchKey(search.engine)
        if (!rules.socialMonitoringEnabled(key)) {
            logSkipped(pkg, SearchCaptureDiagPolicy.SkipReason.SWITCH_OFF, nowMs)
            return
        }
        // YouTube keeps the bare query as its dedupe key, so the app field and a browser results page share it.
        // #1815: browser Google searches also share a 60 s cross-surface dedupe scope with the Google app.
        val dedupeKey = if (search.engine == YOUTUBE_ENGINE) search.query else "${search.engine}:${search.query}"
        val accepted = if (search.engine == GOOGLE_ENGINE) {
            appTracker.accept(AppSearchPolicy.GOOGLE_CROSS_SURFACE_DEDUPE_SCOPE, search.query, nowMs) &&
                tracker.accept(dedupeKey, nowMs)
        } else {
            tracker.accept(dedupeKey, nowMs)
        }
        if (search.engine == GOOGLE_ENGINE && dropIfMonitoringStopped()) return
        if (accepted) {
            Log.i(TAG, SearchCaptureDiagPolicy.formatCaptured(search.engine, source, rootTier, fgOverride))
            send(search.query, search.engine)
        } else {
            logSkipped(pkg, SearchCaptureDiagPolicy.SkipReason.DEDUPED, nowMs)
        }
    }

    private fun send(query: String?, engine: String = YOUTUBE_ENGINE, consentEpoch: Long = scanEpoch) {
        query ?: return
        scope.launch {
            if (!settings.isSignAndUploadAllowed()) return@launch
            val childId = settings.childId()
            val deviceId = settings.deviceId()
            if (childId == null || deviceId == null) {
                Log.w(TAG, SearchCaptureDiagPolicy.formatSkipped("upload", SearchCaptureDiagPolicy.SkipReason.MISSING_IDS))
                return@launch
            }
            val dto = SearchEventDto(childId = childId, deviceId = deviceId, engine = engine, query = query)
            for ((attempt, wait) in retryDelaysMs.withIndex()) {
                if (wait > 0) delay(wait)
                // osra-security#105: a retry can run minutes later. Consent paused or the parent's YouTube switch
                // turned off in the meantime means the query is discarded, never sent.
                if (!collectionAllowed(engine) || consent.pauseEpoch() != consentEpoch) {
                    val reason = if (consent.isPaused() || consent.pauseEpoch() != consentEpoch) {
                        SearchCaptureDiagPolicy.SkipReason.CONSENT_PAUSED
                    } else {
                        SearchCaptureDiagPolicy.SkipReason.SWITCH_OFF
                    }
                    logSkipped("upload", reason, System.currentTimeMillis())
                    return@launch
                }
                try {
                    val response = api.postSearchEvent(dto)
                    val code = response.code()
                    if (response.isSuccessful) {
                        val bodyText = runCatching { response.body()?.use { it.string() } }.getOrNull()
                        val disposition = SearchCaptureDiagPolicy.classifyUploadDisposition(code, bodyText)
                        Log.i(TAG, SearchCaptureDiagPolicy.formatUploaded(engine, attempt + 1, code, disposition))
                        return@launch
                    }
                    runCatching { response.errorBody()?.close() }
                    if (code in 400..499 && code != 429) {
                        Log.w(TAG, SearchCaptureDiagPolicy.formatUploadRefused(engine, code))
                        return@launch
                    }
                    Log.w(TAG, SearchCaptureDiagPolicy.formatUploadFailed(engine, attempt + 1, code))
                } catch (e: CancellationException) {
                    throw e
                } catch (e: retrofit2.HttpException) {
                    if (e.code() in 400..499 && e.code() != 429) {
                        Log.w(TAG, SearchCaptureDiagPolicy.formatUploadRefused(engine, e.code()))
                        return@launch
                    }
                    Log.w(TAG, SearchCaptureDiagPolicy.formatUploadFailed(engine, attempt + 1, e.code()))
                } catch (e: Exception) {
                    Log.w(TAG, SearchCaptureDiagPolicy.formatUploadFailed(engine, attempt + 1, errorType = e.javaClass.simpleName))
                }
            }
            Log.w(TAG, SearchCaptureDiagPolicy.formatUploadExhausted(engine, retryDelaysMs.size))
        }
    }

    private fun logElidedProbe(
        pkg: String,
        shape: SearchCaptureDiagPolicy.ElidedShape,
        titles: Int,
        fields: Int,
        nowMs: Long,
    ) {
        val key = "$pkg:elided_probe:${shape.wire}:$titles:$fields"
        val decision = skipLogThrottle.evaluate(key, nowMs)
        if (decision.emit) {
            Log.i(TAG, SearchCaptureDiagPolicy.formatElidedProbe(pkg, shape, titles, fields))
        }
    }

    private fun logSkipped(
        pkg: String,
        reason: SearchCaptureDiagPolicy.SkipReason,
        nowMs: Long,
        foreignPkg: String? = null,
    ) {
        val key = "$pkg:${reason.wire}"
        val decision = skipLogThrottle.evaluate(key, nowMs)
        if (decision.emit) {
            Log.i(
                TAG,
                SearchCaptureDiagPolicy.formatSkipped(
                    pkg = pkg,
                    reason = reason,
                    suppressed = decision.suppressedSinceLast,
                    foreignPkg = foreignPkg,
                ),
            )
        }
    }

    private fun collectionAllowed(engine: String): Boolean =
        !consent.isPaused() && rules.socialMonitoringEnabled(switchKey(engine))

    /** The switch that governs an app scan's target: `in_app_search` for generic in-app, else `web_search`. */
    private fun scanSwitch(target: AppSearchPolicy.Target): String =
        if (target is AppSearchPolicy.Target.GenericInApp) IN_APP_SEARCH_KEY else WEB_SEARCH_KEY

    private fun switchKey(engine: String): String = when (engine) {
        YOUTUBE_ENGINE -> YOUTUBE_APP_KEY
        AppSearchPolicy.IN_APP_ENGINE -> IN_APP_SEARCH_KEY
        else -> WEB_SEARCH_KEY
    }

    private companion object {
        const val TAG = "SearchCapture"
        const val YOUTUBE_ENGINE = "youtube"
        const val GOOGLE_ENGINE = "google"
        const val YOUTUBE_APP_KEY = "youtube"
        /** #1436: the parent's switch for web search engines (Google, Bing, …); absent means on. */
        const val WEB_SEARCH_KEY = "web_search"
        /** #1856: dedicated parent switch for curated generic in-app search capture. */
        const val IN_APP_SEARCH_KEY = RuleRepository.IN_APP_SEARCH_KEY
        /** #1856: fixed log label for generic in-app diagnostics; never logs raw package names. */
        const val IN_APP_LOG_LABEL = AppSearchPolicy.IN_APP_ENGINE
        const val BROWSER_READ_INTERVAL_MS = 750L

        private fun resolveAppCategory(context: Context, packageId: String): Int? {
            if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return null
            return runCatching {
                context.packageManager.getApplicationInfo(packageId, 0).category
            }.getOrNull()
        }
        const val MAX_DEPTH = 30
        const val MAX_TOOLBAR_DEPTH = 12
        /**
         * Google app 2026 results page (Redmi, osra-security#78 7677967955) puts the native query bar
         * `googleapp_srp_search_box_text` at depth 19 and the results WebView at 22, so 18 cut both off
         * and every Google app search was dropped silently. Node count stays bounded by [MAX_APP_NODES].
         */
        const val MAX_APP_DEPTH = 32
        const val MAX_APP_NODES = 160
        const val MAX_GOOGLE_DIRECT_SNAPSHOTS = 16
        const val MAX_CANDIDATES = 40
        const val MAX_PAGE_DEPTH = 20
        const val MAX_PAGE_NODES = 250
        const val MAX_PAGE_TITLES = 8
        const val MAX_IN_PAGE_FIELDS = 8
        const val ROLE_DESCRIPTION_KEY = "AccessibilityNodeInfo.roleDescription"
        val RETRY_DELAYS_MS = longArrayOf(0L, 5_000L, 30_000L, 120_000L)
    }
}
