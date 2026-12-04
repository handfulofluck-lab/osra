package com.familyshield.agent.social

import android.util.Log
import android.view.accessibility.AccessibilityEvent
import android.view.accessibility.AccessibilityNodeInfo
import com.familyshield.agent.data.AgentSettings
import com.familyshield.agent.data.ConsentState
import com.familyshield.agent.data.RuleRepository
import com.familyshield.agent.network.ApiService
import com.familyshield.agent.network.dto.SearchEventDto
import javax.inject.Inject
import javax.inject.Singleton
import kotlinx.coroutines.CancellationException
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
 * The decisions live in [SearchQueryPolicy] and [YouTubeSearchTracker] (JVM-tested); this class only reads nodes
 * and sends. Called from the accessibility thread for the window in front.
 */
@Singleton
class SearchCapture @Inject constructor(
    private val api: ApiService,
    private val settings: AgentSettings,
    private val rules: RuleRepository,
    private val consent: ConsentState,
) {
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private val tracker = YouTubeSearchTracker()
    private var lastPackage: String? = null
    private var lastBrowserReadAt = 0L

    init {
        consent.addListener { paused -> if (paused) tracker.clear() }
    }

    fun onAccessibilityEvent(
        event: AccessibilityEvent,
        root: () -> AccessibilityNodeInfo?,
        nowMs: Long = System.currentTimeMillis(),
    ) {
        val pkg = event.packageName?.toString() ?: return
        if (consent.isPaused()) {
            tracker.clear()
            lastPackage = pkg
            return
        }
        val youtubeOn = rules.socialMonitoringEnabled(YOUTUBE_APP_KEY)
        if (!youtubeOn) tracker.clear()
        if (pkg != lastPackage) {
            // Leaving YouTube with a draft still in the field: it was never submitted, so it is dropped (osra#1331).
            if (lastPackage?.let(SearchQueryPolicy::isYoutubeApp) == true) tracker.clear()
            lastPackage = pkg
        }
        try {
            when {
                SearchQueryPolicy.isYoutubeApp(pkg) -> if (youtubeOn) onYoutube(event, root, nowMs)
                SearchQueryPolicy.isBrowser(pkg) -> onBrowser(pkg, root, nowMs)
            }
        } catch (e: RuntimeException) {
            // A node can go stale between the event and the read; a missed search is better than a crash here.
            Log.w(TAG, "search read skipped", e)
        }
    }

    private fun onYoutube(event: AccessibilityEvent, root: () -> AccessibilityNodeInfo?, nowMs: Long) {
        val source = event.source
        if (source != null && source.viewIdResourceName == SearchQueryPolicy.YOUTUBE_SEARCH_FIELD_ID) {
            if (source.isFocused || !tracker.hasDraft()) {
                tracker.onFieldText(fieldQuery(source))
                return
            }
        }
        if (!tracker.hasDraft()) return
        val r = root() ?: return
        val field = r.findAccessibilityNodeInfosByViewId(SearchQueryPolicy.YOUTUBE_SEARCH_FIELD_ID)
            .firstOrNull { it.isVisibleToUser && it.isFocused }
        if (field != null) {
            // Still typing: refresh the draft, which also catches a keystroke whose own event was coalesced.
            tracker.onFieldText(fieldQuery(field))
            return
        }
        val visible = ArrayList<String>()
        collectSearchTexts(r, visible, depth = 0)
        send(tracker.onFieldGone(nowMs, visible))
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

    private fun onBrowser(pkg: String, root: () -> AccessibilityNodeInfo?, nowMs: Long) {
        if (nowMs - lastBrowserReadAt < BROWSER_READ_INTERVAL_MS && nowMs >= lastBrowserReadAt) return
        lastBrowserReadAt = nowMs
        val r = root() ?: return
        var sawListedBar = false
        for (id in SearchQueryPolicy.BROWSER_ADDRESS_BAR_IDS[pkg].orEmpty()) {
            for (node in r.findAccessibilityNodeInfosByViewId(id)) {
                sawListedBar = true
                // A focused address bar is being edited; its text is a draft, not the page the child is on.
                if (node.isFocused) continue
                val search = SearchQueryPolicy.browserSearch(pkg, node.viewIdResourceName, node.text?.toString())
                    ?: continue
                sendBrowserSearch(search, nowMs)
                return
            }
        }
        if (sawListedBar) return
        // #1436: none of this browser's listed address-bar ids is on screen (a renamed id after a browser update, or
        // a browser whose id we have not seen on a handset). Read a control whose id looks like an address bar.
        val candidates = ArrayList<AccessibilityNodeInfo>()
        collectAddressBarLike(r, candidates, depth = 0)
        for (node in candidates) {
            val search = SearchQueryPolicy.browserSearch(pkg, node.viewIdResourceName, node.text?.toString(), allowLookalike = true)
                ?: continue
            sendBrowserSearch(search, nowMs)
            return
        }
    }

    private fun collectAddressBarLike(node: AccessibilityNodeInfo, out: MutableList<AccessibilityNodeInfo>, depth: Int) {
        // The toolbar sits near the top of the tree; the page's own nodes below it can run to thousands, so the walk
        // stops at a shallow depth rather than reading the page every 750 ms.
        if (depth > MAX_TOOLBAR_DEPTH || out.size >= MAX_CANDIDATES) return
        if (node.isVisibleToUser && !node.isFocused && SearchQueryPolicy.isAddressBarLikeId(node.viewIdResourceName)) {
            out.add(node)
        }
        for (i in 0 until node.childCount) {
            val child = node.getChild(i) ?: continue
            collectAddressBarLike(child, out, depth + 1)
        }
    }

    /**
     * A YouTube results page stays under the parent's YouTube switch; a web engine's results page goes under the
     * web-search switch (#1436, absent means on, like every social switch). Same dedupe for both.
     */
    private fun sendBrowserSearch(search: SearchQueryPolicy.BrowserSearch, nowMs: Long) {
        val key = switchKey(search.engine)
        if (!rules.socialMonitoringEnabled(key)) return
        // YouTube keeps the bare query as its dedupe key, so the app field and a browser results page share it.
        val dedupeKey = if (search.engine == YOUTUBE_ENGINE) search.query else "${search.engine}:${search.query}"
        if (tracker.accept(dedupeKey, nowMs)) send(search.query, search.engine)
    }

    private fun send(query: String?, engine: String = YOUTUBE_ENGINE) {
        query ?: return
        scope.launch {
            val childId = settings.childId() ?: return@launch
            val deviceId = settings.deviceId() ?: return@launch
            val dto = SearchEventDto(childId = childId, deviceId = deviceId, engine = engine, query = query)
            for ((attempt, wait) in RETRY_DELAYS_MS.withIndex()) {
                if (wait > 0) delay(wait)
                // osra-security#105: a retry can run minutes later. Consent paused or the parent's YouTube switch
                // turned off in the meantime means the query is discarded, never sent.
                if (!collectionAllowed(engine)) return@launch
                try {
                    api.postSearchEvent(dto).close()
                    return@launch
                } catch (e: CancellationException) {
                    throw e
                } catch (e: retrofit2.HttpException) {
                    if (e.code() in 400..499 && e.code() != 429) {
                        Log.w(TAG, "search event refused (${e.code()})")
                        return@launch
                    }
                    Log.w(TAG, "search event attempt ${attempt + 1} failed (${e.code()})")
                } catch (e: Exception) {
                    Log.w(TAG, "search event attempt ${attempt + 1} failed", e)
                }
            }
        }
    }

    private fun collectionAllowed(engine: String): Boolean =
        !consent.isPaused() && rules.socialMonitoringEnabled(switchKey(engine))

    private fun switchKey(engine: String): String = if (engine == YOUTUBE_ENGINE) YOUTUBE_APP_KEY else WEB_SEARCH_KEY

    private companion object {
        const val TAG = "SearchCapture"
        const val YOUTUBE_ENGINE = "youtube"
        const val YOUTUBE_APP_KEY = "youtube"
        /** #1436: the parent's switch for web search engines (Google, Bing, …); absent means on. */
        const val WEB_SEARCH_KEY = "web_search"
        const val BROWSER_READ_INTERVAL_MS = 750L
        const val MAX_DEPTH = 30
        const val MAX_TOOLBAR_DEPTH = 12
        const val MAX_CANDIDATES = 40
        val RETRY_DELAYS_MS = longArrayOf(0L, 5_000L, 30_000L, 120_000L)
    }
}
