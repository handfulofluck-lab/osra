package com.familyshield.agent.social

/**
 * #1815: Pure-JVM policy for Android search capture across:
 * 1. The Google app (`com.google.android.googlequicksearchbox`, including home-screen Google search bar widget
 *    searches that launch `SearchActivity`).
 * 2. The 12 supported monitored apps in [MonitoredApps.APP_KEYS] (YouTube stays on its dedicated tracker/switch;
 *    Roblox and Facebook Lite fail closed as [Target.Unsupported], tracked in #1849).
 * 3. Scoped generic third-party apps (`in_app` wire engine — never exposing raw package names on wire or logs),
 *    strictly excluding OSRA's own packages, system/OEM surfaces, launchers, IMEs, dialers, contacts, SMS, email,
 *    password managers, authenticators, installers, and keychains.
 *
 * Pure and JVM-tested: zero Android framework dependencies live here so every exclusion, field classifier,
 * direct-results rule, and abandoned-blur check is unit-tested directly.
 */
object AppSearchPolicy {

    const val GOOGLE_APP_PACKAGE = "com.google.android.googlequicksearchbox"
    const val YOUTUBE_KIDS_PACKAGE = "com.google.android.apps.youtube.kids"
    const val GOOGLE_APP_ENGINE = "google_app"
    const val GENERIC_IN_APP_ENGINE = "in_app"
    const val GOOGLE_CROSS_SURFACE_DEDUPE_SCOPE = "google"

    // Standard android.text.InputType bitmask constants (redeclared here to keep this file pure JVM).
    private const val TYPE_MASK_CLASS = 0x0000000f
    private const val TYPE_MASK_VARIATION = 0x00000ff0
    private const val TYPE_CLASS_TEXT = 0x00000001
    private const val TYPE_CLASS_NUMBER = 0x00000002
    private const val TYPE_TEXT_VARIATION_PASSWORD = 0x00000080
    private const val TYPE_TEXT_VARIATION_VISIBLE_PASSWORD = 0x00000090
    private const val TYPE_TEXT_VARIATION_WEB_PASSWORD = 0x000000e0
    private const val TYPE_NUMBER_VARIATION_PASSWORD = 0x00000010
    private const val TYPE_TEXT_FLAG_MULTI_LINE = 0x00020000
    private const val TYPE_TEXT_FLAG_IME_MULTI_LINE = 0x00040000

    data class NodeSnapshot(
        val viewId: String? = null,
        val className: String? = null,
        val text: String? = null,
        val hintText: String? = null,
        val contentDescription: String? = null,
        val roleDescription: String? = null,
        val isEditable: Boolean = false,
        val isFocused: Boolean = false,
        val isPassword: Boolean = false,
        val isVisibleToUser: Boolean = true,
        val isMultiLine: Boolean = false,
        val inputType: Int = 0,
        val isClickable: Boolean = false,
    )

    data class MonitoredAppConfig(
        val engine: String,
        val conservativeChatApp: Boolean,
        val knownSearchFieldIds: Set<String>,
    )

    sealed interface Target {
        data object YoutubeApp : Target
        data object Browser : Target
        data object GoogleApp : Target
        data class MonitoredApp(val config: MonitoredAppConfig) : Target
        data class Unsupported(val appKey: String) : Target
        data object GenericInApp : Target
        data object Excluded : Target
    }

    sealed interface ClickSignal {
        data object None : ClickSignal
        data object ClearOrCancel : ClickSignal
        data object Submit : ClickSignal
        data class Suggestion(val expandedQuery: String) : ClickSignal
    }

    data class ScreenObservation(
        val focusedSearchField: NodeSnapshot?,
        val focusedSearchQuery: String?,
        val unfocusedSearchEchoes: List<String>,
        val sameEditableStillPresent: Boolean,
        val hasResultsIndicator: Boolean,
        val resultsTitleCandidates: List<String> = emptyList(),
        val googleDirectQuery: String?,
    )

    private val googleAppSearchBoxIds = setOf(
        "googleapp_search_box",
        "open_search_bar_text_view",
        "search_box",
        "search_plate",
        "search_edit_text",
        "search_src_text",
        "search_bar_text",
        "query_text",
        "text_container",
    )

    private val monitoredConfigsByPackage: Map<String, MonitoredAppConfig> = mapOf(
        "com.whatsapp" to MonitoredAppConfig(
            engine = "whatsapp",
            conservativeChatApp = true,
            knownSearchFieldIds = setOf("search_src_text", "search_input", "search_bar_text", "search_text"),
        ),
        "com.whatsapp.w4b" to MonitoredAppConfig(
            engine = "whatsapp",
            conservativeChatApp = true,
            knownSearchFieldIds = setOf("search_src_text", "search_input", "search_bar_text", "search_text"),
        ),
        "com.instagram.android" to MonitoredAppConfig(
            engine = "instagram",
            conservativeChatApp = false,
            knownSearchFieldIds = setOf("action_bar_search_edit_text", "search_edit_text", "search_bar"),
        ),
        "com.zhiliaoapp.musically" to MonitoredAppConfig(
            engine = "tiktok",
            conservativeChatApp = false,
            knownSearchFieldIds = setOf("et_search_kw", "search_edit_text", "search_input"),
        ),
        "com.ss.android.ugc.trill" to MonitoredAppConfig(
            engine = "tiktok",
            conservativeChatApp = false,
            knownSearchFieldIds = setOf("et_search_kw", "search_edit_text", "search_input"),
        ),
        "com.snapchat.android" to MonitoredAppConfig(
            engine = "snapchat",
            conservativeChatApp = true,
            knownSearchFieldIds = setOf("search_box_text", "search_input", "search_edit_text"),
        ),
        "com.twitter.android" to MonitoredAppConfig(
            engine = "twitter",
            conservativeChatApp = false,
            knownSearchFieldIds = setOf("query_view", "search_query", "search_edit_text"),
        ),
        "com.x.android" to MonitoredAppConfig(
            engine = "twitter",
            conservativeChatApp = false,
            knownSearchFieldIds = setOf("query_view", "search_query", "search_edit_text"),
        ),
        "com.discord" to MonitoredAppConfig(
            engine = "discord",
            conservativeChatApp = true,
            knownSearchFieldIds = setOf("search_input", "search_bar_input", "search_edit_text"),
        ),
        "jp.naver.line.android" to MonitoredAppConfig(
            engine = "line",
            conservativeChatApp = true,
            knownSearchFieldIds = setOf("search_edit_text", "search_input", "search_bar_input"),
        ),
        "org.telegram.messenger" to MonitoredAppConfig(
            engine = "telegram",
            conservativeChatApp = true,
            knownSearchFieldIds = setOf("search_src_text", "search_edit_text", "search_field"),
        ),
        "org.telegram.plus" to MonitoredAppConfig(
            engine = "telegram",
            conservativeChatApp = true,
            knownSearchFieldIds = setOf("search_src_text", "search_edit_text", "search_field"),
        ),
        "com.reddit.frontpage" to MonitoredAppConfig(
            engine = "reddit",
            conservativeChatApp = false,
            knownSearchFieldIds = setOf("search_view", "search", "search_edit_text", "search_input"),
        ),
        "com.facebook.orca" to MonitoredAppConfig(
            engine = "messenger",
            conservativeChatApp = true,
            knownSearchFieldIds = setOf("search_edit_text", "search_input", "search_bar"),
        ),
        "com.facebook.katana" to MonitoredAppConfig(
            engine = "facebook",
            conservativeChatApp = false,
            knownSearchFieldIds = setOf("search_edit_text", "search_input", "search_bar"),
        ),
    )

    private val unsupportedMonitoredPackages: Map<String, String> = mapOf(
        "com.roblox.client" to "roblox",
        "com.facebook.lite" to "facebook_lite",
    )

    private val excludedGenericExactPackages = setOf(
        "android",
        "com.google.android.gms",
        "com.google.android.gsf",
        "com.google.android.dialer",
        "com.google.android.contacts",
        "com.google.android.apps.messaging",
        "com.google.android.gm",
        "com.google.android.apps.nexuslauncher",
        "com.google.android.apps.wellbeing",
        "com.google.android.apps.safetyhub",
        "com.google.android.apps.authenticator2",
        "com.google.android.apps.walletnfcrel",
        "com.google.android.permissioncontroller",
        "com.google.android.packageinstaller",
        "com.google.android.setupwizard",
        "com.google.android.webview",
        "com.google.android.captiveportallogin",
        "com.google.android.networkstack",
        "com.google.android.cellbroadcastreceiver",
        "com.sec.android.app.launcher",
        "com.miui.home",
        "com.mi.android.globallauncher",
        "com.huawei.android.launcher",
        "com.oppo.launcher",
        "com.oneplus.launcher",
        "com.nothing.launcher",
        "com.teslacoilsw.launcher",
        "com.microsoft.launcher",
        "ch.deletescape.lawnchair",
        "app.lawnchair",
        "com.touchtype.swiftkey",
        "com.microsoft.swiftkey",
        "com.baidu.input",
        "com.sohu.inputmethod",
        "com.jb.gokeyboard",
        "org.dslul.openboard",
        "helium314.keyboard",
        "rkr.simplekeyboard.inputmethod",
        "com.anysoftkeyboard",
        "com.grammarly.android.keyboard",
        "com.facemoji.lite",
        "com.emoji.keyboard",
        "com.agilebits.onepassword",
        "com.onepassword.android",
        "com.x8bit.bitwarden",
        "com.dashlane",
        "com.lastpass.lpandroid",
        "keepass2android.keepass2android",
        "com.kunzisoft.keepass.free",
        "com.kunzisoft.keepass.libre",
        "org.mozilla.firefox.lockwise",
        "com.nordpass.android.app.password.manager",
        "me.proton.android.pass",
        "com.authy.authy",
        "com.azure.authenticator",
        "com.duosecurity.duomobile",
        "com.microsoft.office.outlook",
        "com.yahoo.mobile.client.android.mail",
        "ch.protonmail.android",
        "me.proton.android.mail",
        "com.fsck.k9",
        "net.thunderbird.android",
        "com.readdle.spark",
        "org.thoughtcrime.securesms",
        "com.simplemobiletools.smsmessenger",
        "com.textra",
        "com.jb.gosms",
        "com.truecaller",
    )

    private val excludedGenericPrefixes = listOf(
        "com.familyshield.",
        "com.android.",
        "com.google.android.inputmethod.",
        "com.google.android.ext.",
        "com.sec.android.",
        "com.samsung.android.",
        "com.miui.",
        "com.xiaomi.",
        "com.coloros.",
        "com.oplus.",
        "com.vivo.",
        "com.huawei.systemmanager",
    )

    private val excludedGenericSegments = setOf(
        "launcher",
        "inputmethod",
        "keyboard",
        "ime",
        "dialer",
        "telecom",
        "telephony",
        "contacts",
        "keychain",
        "packageinstaller",
        "permissioncontroller",
        "systemui",
        "settings",
        "autofill",
        "password",
        "authenticator",
        "setupwizard",
        "wallet",
        "mms",
        "sms",
        "mail",
        "email",
    )

    private val negativeFieldIdTokens = setOf(
        "message",
        "chat",
        "comment",
        "reply",
        "composer",
        "caption",
        "bio",
        "note",
        "notes",
        "password",
        "passcode",
        "pin",
        "otp",
        "verification",
        "email",
        "phone",
        "mobile",
        "username",
        "login",
        "signin",
        "card",
        "cvv",
        "iban",
        "entry",
    )

    private val negativeFieldLabelPhrases = listOf(
        "type a message",
        "write a message",
        "send a message",
        "message",
        "add a comment",
        "write a comment",
        "comment",
        "reply",
        "password",
        "passcode",
        "verification code",
        "one-time",
        "otp",
        "email",
        "e-mail",
        "phone number",
        "username",
        "credit card",
        "card number",
        "cvv",
        "اكتب رسالة",
        "رسالة",
        "تعليق",
        "كلمة المرور",
        "رمز التحقق",
        "écrire un message",
        "mesaj yaz",
        "tulis pesan",
        "taip mesej",
        "پیغام لکھیں",
    )

    private val appSearchPlaceholders = setOf(
        "search",
        "search...",
        "search…",
        "search google",
        "search or type url",
        "search or type web address",
        "ask meta ai or search",
        "search instagram",
        "search whatsapp",
        "search tiktok",
        "search snapchat",
        "search x",
        "search twitter",
        "search discord",
        "search telegram",
        "search reddit",
        "search messenger",
        "search facebook",
        "search line",
        "search apps",
        "search here",
        "google",
        "google search",
        "google images",
        "بحث",
        "بحث...",
        "ابحث",
        "ابحث في google",
        "rechercher",
        "rechercher...",
        "ara",
        "ara...",
        "cari",
        "cari...",
        "telusuri",
        "telusuri...",
        "تلاش",
        "تلاش کریں",
    )

    private val clearOrCancelMarkers = setOf(
        "clear",
        "close",
        "cancel",
        "back",
        "dismiss",
        "navigate up",
        "delete",
        "voice",
        "lens",
        "camera",
        "mic",
        "microphone",
        "مسح",
        "إغلاق",
        "إلغاء",
        "رجوع",
    )

    private val submitButtonIdMarkers = listOf(
        "search_go_btn",
        "search_submit",
        "btn_search",
        "search_button",
        "action_search",
        "submit_search",
        "iv_search",
        "search_icon",
    )

    private val submitButtonLabels = setOf(
        "search",
        "go",
        "submit",
        "done",
        "بحث",
        "ابحث",
        "rechercher",
        "ara",
        "cari",
        "telusuri",
        "تلاش",
    )

    private val resultsContainerIdMarkers = listOf(
        "search_results",
        "search_result",
        "results_list",
        "result_list",
        "result_tabs",
        "search_tabs",
        "tab_layout",
        "tabs",
        "filter_tabs",
        "results_container",
        "search_pager",
    )

    private val wordSplitRegex = Regex("[^\\p{L}\\p{N}]+")

    fun classifyPackage(packageId: String, ownPackage: String? = null): Target {
        val pkg = packageId.trim()
        if (pkg.isEmpty()) return Target.Excluded
        if (ownPackage != null && pkg == ownPackage) return Target.Excluded
        if (pkg.startsWith("com.familyshield.")) return Target.Excluded
        if (SearchQueryPolicy.isYoutubeApp(pkg)) return Target.YoutubeApp
        if (pkg == YOUTUBE_KIDS_PACKAGE) return Target.Excluded
        if (SearchQueryPolicy.isBrowser(pkg)) return Target.Browser
        if (pkg == GOOGLE_APP_PACKAGE) return Target.GoogleApp
        unsupportedMonitoredPackages[pkg]?.let { return Target.Unsupported(it) }
        monitoredConfigsByPackage[pkg]?.let { return Target.MonitoredApp(it) }
        if (isExcludedGenericPackage(pkg)) return Target.Excluded
        return Target.GenericInApp
    }

    fun wireEngineFor(target: Target): String? = when (target) {
        Target.GoogleApp -> GOOGLE_APP_ENGINE
        is Target.MonitoredApp -> target.config.engine
        Target.GenericInApp -> GENERIC_IN_APP_ENGINE
        else -> null
    }

    /**
     * RAM-only dedupe scope before collapsing generic apps to wire `in_app`:
     * - Google app shares `"google"` with browser Google searches (60 s cross-surface dedupe).
     * - Named monitored apps dedupe per app engine (`instagram`, `whatsapp`, ...).
     * - Generic third-party apps dedupe per `"in_app:<packageId>"` so identical queries in two
     *   different apps remain distinct while wire payloads and logs emit only `"in_app"`.
     */
    fun dedupeScopeFor(target: Target, packageId: String): String? = when (target) {
        Target.GoogleApp -> GOOGLE_CROSS_SURFACE_DEDUPE_SCOPE
        is Target.MonitoredApp -> target.config.engine
        Target.GenericInApp -> "$GENERIC_IN_APP_ENGINE:${packageId.trim().lowercase()}"
        else -> null
    }

    fun isExcludedGenericPackage(packageId: String): Boolean {
        val lower = packageId.trim().lowercase()
        if (lower.isEmpty()) return true
        if (lower in excludedGenericExactPackages) return true
        if (excludedGenericPrefixes.any { lower.startsWith(it) }) return true
        val segments = lower.split('.')
        return segments.any { it in excludedGenericSegments }
    }

    fun isPasswordInputType(inputType: Int): Boolean {
        if (inputType == 0) return false
        val cls = inputType and TYPE_MASK_CLASS
        val variation = inputType and TYPE_MASK_VARIATION
        return when (cls) {
            TYPE_CLASS_TEXT -> variation == TYPE_TEXT_VARIATION_PASSWORD ||
                variation == TYPE_TEXT_VARIATION_VISIBLE_PASSWORD ||
                variation == TYPE_TEXT_VARIATION_WEB_PASSWORD
            TYPE_CLASS_NUMBER -> variation == TYPE_NUMBER_VARIATION_PASSWORD
            else -> false
        }
    }

    fun isMultiLineInputType(inputType: Int): Boolean =
        (inputType and (TYPE_TEXT_FLAG_MULTI_LINE or TYPE_TEXT_FLAG_IME_MULTI_LINE)) != 0

    /**
     * Universal hard exclusions: invisible, password/PIN, multi-line, or chat/composer/auth fields
     * are NEVER read as search fields on any app.
     */
    fun isHardExcludedField(node: NodeSnapshot): Boolean {
        if (!node.isVisibleToUser) return true
        if (node.isPassword) return true
        if (isPasswordInputType(node.inputType)) return true
        if (node.isMultiLine || isMultiLineInputType(node.inputType)) return true

        val localId = localViewId(node.viewId)
        if (localId.isNotEmpty()) {
            val idTokens = localId.split(wordSplitRegex).filter { it.isNotEmpty() }
            if (idTokens.any { it in negativeFieldIdTokens }) return true
        }

        for (label in listOfNotNull(node.hintText, node.contentDescription, node.roleDescription)) {
            val clean = label.trim().lowercase()
            if (clean.isEmpty()) continue
            if (negativeFieldLabelPhrases.any { phrase ->
                    clean == phrase ||
                        clean.startsWith("$phrase ") ||
                        clean.endsWith(" $phrase") ||
                        " $phrase " in clean ||
                        clean.startsWith("$phrase…") ||
                        clean.startsWith("$phrase...")
                }
            ) {
                return true
            }
        }
        return false
    }

    fun isEditableNode(node: NodeSnapshot): Boolean {
        if (node.isEditable) return true
        val cls = node.className.orEmpty()
        return cls.endsWith("EditText") || cls.endsWith("SearchAutoComplete")
    }

    /**
     * Positive identification of an explicit search input field. Never accepts a bare `EditText`
     * without a search class, known search viewId, search-token viewId, or explicit search label/role.
     */
    fun isSearchInputField(node: NodeSnapshot, target: Target): Boolean {
        if (!isEditableNode(node)) return false
        if (isHardExcludedField(node)) return false

        val cls = node.className.orEmpty()
        if (cls.endsWith("SearchAutoComplete")) return true

        val localId = localViewId(node.viewId)
        if (target is Target.GoogleApp && localId in googleAppSearchBoxIds) return true
        if (target is Target.MonitoredApp && localId in target.config.knownSearchFieldIds) return true

        if (localId.isNotEmpty()) {
            val tokens = localId.split(wordSplitRegex).filter { it.isNotEmpty() }
            if ("search" in tokens || "query" in tokens || "searchbox" in tokens) return true
        }

        return SearchQueryPolicy.isWebSearchBoxRole(
            viewId = node.viewId,
            roleDescription = node.roleDescription,
            hint = node.hintText,
            contentDescription = node.contentDescription,
        )
    }

    fun extractFieldQuery(node: NodeSnapshot, target: Target): String? {
        if (!isSearchInputField(node, target)) return null
        return validAppQuery(node.text, node.hintText)
    }

    fun validAppQuery(rawText: String?, hintText: String? = null): String? {
        val raw = rawText?.trim().orEmpty()
        if (raw.isEmpty()) return null
        val lower = raw.lowercase()
        if (lower in appSearchPlaceholders) return null
        if (hintText != null && raw.equals(hintText.trim(), ignoreCase = true)) return null
        val normalized = SearchQueryPolicy.normalise(raw) ?: return null
        if (normalized.lowercase() in appSearchPlaceholders) return null
        if (normalized.length < AppSearchTracker.MIN_QUERY_CHARS) return null
        return normalized
    }

    fun isSearchControlEchoNode(node: NodeSnapshot, target: Target): Boolean {
        if (!node.isVisibleToUser || node.isPassword || isPasswordInputType(node.inputType)) return false
        if (node.isMultiLine || isMultiLineInputType(node.inputType)) return false
        val localId = localViewId(node.viewId)
        if (target is Target.GoogleApp && localId in googleAppSearchBoxIds) return true
        if (target is Target.MonitoredApp && localId in target.config.knownSearchFieldIds) return true
        if ("search" in localId || "query" in localId) {
            val idTokens = localId.split(wordSplitRegex).filter { it.isNotEmpty() }
            if (idTokens.none { it in negativeFieldIdTokens }) return true
        }
        return SearchQueryPolicy.isWebSearchBoxRole(
            viewId = node.viewId,
            roleDescription = node.roleDescription,
            hint = node.hintText,
            contentDescription = node.contentDescription,
        )
    }

    /**
     * Path B for the Google app (`com.google.android.googlequicksearchbox`):
     * When the child is viewing loaded Google results directly inside the Google app (no focused search input),
     * read either a corroborated Google results `WebView` title or an unfocused Google search pill paired with
     * a loaded `WebView` results view. Never fires on the Discover home feed or bare Google homepage.
     */
    fun googleAppDirectSearch(nodes: List<NodeSnapshot>): String? {
        var hasVisibleWebView = false
        for (node in nodes) {
            if (!node.isVisibleToUser) continue
            val cls = node.className.orEmpty()
            if (cls == "android.webkit.WebView" || cls.endsWith(".WebView")) {
                hasVisibleWebView = true
                for (title in listOfNotNull(node.text, node.contentDescription)) {
                    SearchQueryPolicy.resultsTitleSearch(title, expectedEngine = "google")?.let { return it.query }
                }
            }
        }
        if (!hasVisibleWebView) return null

        for (node in nodes) {
            if (!node.isVisibleToUser || node.isFocused || node.isPassword || isPasswordInputType(node.inputType)) continue
            val localId = localViewId(node.viewId)
            val isGooglePill = localId in googleAppSearchBoxIds ||
                SearchQueryPolicy.isWebSearchBoxRole(
                    viewId = node.viewId,
                    roleDescription = node.roleDescription,
                    hint = node.hintText,
                    contentDescription = node.contentDescription,
                )
            if (!isGooglePill) continue
            val raw = node.text?.trim().orEmpty()
            if (raw.isEmpty() || "://" in raw) continue
            validAppQuery(raw, node.hintText)?.let { return it }
        }
        return null
    }

    fun isResultsIndicatorNode(node: NodeSnapshot): Boolean {
        if (!node.isVisibleToUser) return false
        val cls = node.className.orEmpty()
        if (cls == "android.webkit.WebView" || cls.endsWith(".WebView")) return true
        if (cls.endsWith("TabLayout") || cls.endsWith("TabWidget")) return true
        val localId = localViewId(node.viewId)
        if (localId.isNotEmpty() && resultsContainerIdMarkers.any { it in localId }) return true
        return false
    }

    private val resultsTitlePrefixes = listOf(
        "search results for ",
        "showing results for ",
        "results for ",
        "search: ",
        "نتائج البحث عن ",
        "نتائج البحث لـ ",
        "نتائج ",
        "résultats de recherche pour ",
        "résultats pour ",
        "hasil penelusuran untuk ",
        "hasil pencarian untuk ",
        "hasil untuk ",
        "keputusan carian untuk ",
        "keputusan untuk ",
        "arama sonuçları: ",
    )

    private val resultsTitleSuffixes = listOf(
        " - search results",
        " – search results",
        " — search results",
        " | search results",
        " - results",
        " | results",
        " için arama sonuçları",
        " için sonuçlar",
    )

    fun normalizeResultsTitleCandidate(raw: String): String? =
        SearchQueryPolicy.normalise(raw)?.lowercase()

    /**
     * True ONLY when [resultsTitleCandidates] contains a NEW title/description (not present in
     * [previouslyVisibleTitles] while typing) that matches a recognized search-results title format
     * for the exact normalized [draftQuery]. Never matches bare substrings or ordinary catalog panels.
     */
    fun hasQueryCorrelatedResults(
        draftQuery: String,
        resultsTitleCandidates: List<String>,
        previouslyVisibleTitles: Set<String> = emptySet(),
    ): Boolean {
        val normalizedDraft = SearchQueryPolicy.normalise(draftQuery)?.lowercase() ?: return false
        if (normalizedDraft.length < AppSearchTracker.MIN_QUERY_CHARS) return false
        for (raw in resultsTitleCandidates) {
            val normalizedFull = normalizeResultsTitleCandidate(raw) ?: continue
            if (normalizedFull in previouslyVisibleTitles) continue
            SearchQueryPolicy.resultsTitleSearch(raw)?.let { parsed ->
                if (parsed.query.equals(normalizedDraft, ignoreCase = true)) return true
            }
            for (prefix in resultsTitlePrefixes) {
                if (normalizedFull.startsWith(prefix)) {
                    val extracted = SearchQueryPolicy.normalise(
                        normalizedFull.removePrefix(prefix).trim(' ', '"', '\'', '“', '”', '«', '»', ':', '.'),
                    )
                    if (extracted != null && extracted.equals(normalizedDraft, ignoreCase = true)) return true
                }
            }
            for (suffix in resultsTitleSuffixes) {
                if (normalizedFull.endsWith(suffix)) {
                    val extracted = SearchQueryPolicy.normalise(
                        normalizedFull.removeSuffix(suffix).trim(' ', '"', '\'', '“', '”', '«', '»', ':', '.'),
                    )
                    if (extracted != null && extracted.equals(normalizedDraft, ignoreCase = true)) return true
                }
            }
        }
        return false
    }

    /**
     * Classifies a `TYPE_VIEW_CLICKED` target while a search draft is active:
     * - Clear/cancel/back/voice clicks cancel the draft.
     * - Explicit submit buttons mark an independent submit signal.
     * - Clicking a suggestion row whose text extends or equals the draft records the expanded query.
     * - Clicking an editable field itself (e.g. moving the cursor) is ignored.
     */
    fun classifyClick(node: NodeSnapshot?, draftQuery: String): ClickSignal {
        if (node == null || !node.isVisibleToUser || node.isPassword || isPasswordInputType(node.inputType)) {
            return ClickSignal.None
        }
        if (isEditableNode(node)) return ClickSignal.None

        val localId = localViewId(node.viewId)
        val labels = listOfNotNull(node.contentDescription, node.text)
            .map { it.trim().lowercase() }
            .filter { it.isNotEmpty() }

        if (clearOrCancelMarkers.any { marker ->
                marker in localId || labels.any { it == marker || it.startsWith("$marker ") }
            }
        ) {
            return ClickSignal.ClearOrCancel
        }

        if (submitButtonIdMarkers.any { it in localId } || labels.any { it in submitButtonLabels }) {
            return ClickSignal.Submit
        }

        val normalizedDraft = SearchQueryPolicy.normalise(draftQuery) ?: return ClickSignal.None
        for (raw in listOfNotNull(node.text, node.contentDescription)) {
            val candidate = validAppQuery(raw) ?: continue
            if (candidate.startsWith(normalizedDraft, ignoreCase = true) && candidate.length >= normalizedDraft.length) {
                return ClickSignal.Suggestion(candidate)
            }
        }
        return ClickSignal.None
    }

    /**
     * Summarizes a bounded list of visible nodes from one accessibility window snapshot into the exact
     * signals [AppSearchTracker] needs (focused search field, unfocused echoes, whether the same editable
     * field remained on screen, independent results indicators, and Google direct-results fallback).
     */
    fun observeScreen(
        target: Target,
        nodes: List<NodeSnapshot>,
        activeDraftViewId: String?,
    ): ScreenObservation {
        var focusedField: NodeSnapshot? = null
        var focusedQuery: String? = null
        val echoes = ArrayList<String>()
        val resultsTitles = ArrayList<String>()
        var sameEditableStillPresent = false
        var hasResultsIndicator = false

        for (node in nodes) {
            if (!node.isVisibleToUser) continue
            val isIndicator = isResultsIndicatorNode(node)
            if (isIndicator) {
                hasResultsIndicator = true
                if (!isEditableNode(node) && !node.isPassword && !isPasswordInputType(node.inputType)) {
                    node.text?.trim()?.takeIf { it.isNotEmpty() }?.let(resultsTitles::add)
                    node.contentDescription?.trim()?.takeIf { it.isNotEmpty() }?.let(resultsTitles::add)
                }
            }
            if (node.isFocused && isSearchInputField(node, target)) {
                if (focusedField == null) {
                    focusedField = node
                    focusedQuery = extractFieldQuery(node, target)
                }
                continue
            }
            if (!node.isFocused && isSearchControlEchoNode(node, target)) {
                val isSameEditable = isEditableNode(node) && (
                    (activeDraftViewId != null && node.viewId == activeDraftViewId) ||
                        isSearchInputField(node, target)
                    )
                if (isSameEditable) {
                    sameEditableStillPresent = true
                }
                validAppQuery(node.text, node.hintText)?.let(echoes::add)
            }
        }

        val googleDirect = if (target is Target.GoogleApp && focusedField == null) {
            googleAppDirectSearch(nodes)
        } else {
            null
        }

        return ScreenObservation(
            focusedSearchField = focusedField,
            focusedSearchQuery = focusedQuery,
            unfocusedSearchEchoes = echoes,
            sameEditableStillPresent = sameEditableStillPresent,
            hasResultsIndicator = hasResultsIndicator,
            resultsTitleCandidates = resultsTitles,
            googleDirectQuery = googleDirect,
        )
    }

    private fun localViewId(viewId: String?): String =
        viewId?.substringAfter(":id/", viewId)?.trim()?.lowercase().orEmpty()
}
