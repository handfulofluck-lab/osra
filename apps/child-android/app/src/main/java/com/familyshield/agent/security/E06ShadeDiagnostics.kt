package com.familyshield.agent.security

import java.util.Locale
import java.util.zip.CRC32

/**
 * #741 AL01 E06 / osra-security#161: strictly closed-vocabulary, test-only diagnostic model.
 *
 * Design invariants:
 * - Zero free-form `String` fields in [ShadeTraceRecord] or [E06FailureSummary], preventing raw
 *   notification text, window titles, package names, or exception messages from reaching CI logs.
 * - All action-presence and focus fields are explicitly labeled as **post-call** observations.
 * - Ambiguous post-call states (e.g., `dismissReturned == false` with `postCallHasDismissAction15 == false`)
 *   classify as [PostCallTimelineClass.UNKNOWN] because a post-call read cannot distinguish an action
 *   absent throughout from one that disappeared during the call interval.
 * - A `dismissReturned == true` observation classifies as
 *   [PostCallTimelineClass.DISMISS_ACCEPTED_UNCONFIRMED_FOCUS] and never claims sustained focus restoration.
 * - Under instrumentation, post-call IPC reads add work between callbacks; this module does NOT claim
 *   timing neutrality while test tracing is enabled. Release builds keep tracing disabled via `BuildConfig.DEBUG`.
 */
object E06ShadeDiagnostics {

    const val DEFAULT_HEAD_CAPACITY = 8
    const val DEFAULT_TAIL_CAPACITY = 16
    const val MAX_PANEL_ACTION_IDS = ShadePolicy.MAX_TRACE_ACTION_IDS
    const val DEFAULT_LOCK_ACTIVITY_CLASS = "com.familyshield.agent.commands.LockActivity"
    const val FRAME_PROTOCOL_VERSION = 1
    const val MAX_FRAME_LINE_BYTES = 512
    const val ARG_E06_RUN_NONCE = "e06Run"
    const val RUN_NONCE_NONE = "none"

    private val VALID_RUN_NONCE_REGEX = Regex("^[0-9a-f]{32}$")

    fun normalizeRunNonce(raw: String?): String =
        if (raw != null && VALID_RUN_NONCE_REGEX.matches(raw)) raw else RUN_NONCE_NONE

    /**
     * IEEE 802.3 CRC32 over the ASCII record payloads starting at `role=` (including role and
     * index) in part order, joined by single LF (`\n`) with no trailing LF.
     * Returns `"00000000"` when there are no records. Consistency check only.
     */
    fun computeFrameCrc32Hex(rolePrefixedRecords: List<String>): String {
        if (rolePrefixedRecords.isEmpty()) return "00000000"
        val crc = CRC32()
        crc.update(rolePrefixedRecords.joinToString("\n").toByteArray(Charsets.US_ASCII))
        return String.format(Locale.US, "%08x", crc.value)
    }

    /**
     * Separate parameterized line-length guard so tests can verify both the 512-byte ceiling
     * and that reducing [maxBytes] by 1 rejects a line at the exact boundary.
     */
    fun allLinesWithinByteLimit(
        lines: List<String>,
        maxBytes: Int = MAX_FRAME_LINE_BYTES,
    ): Boolean = maxBytes >= 0 && lines.all { it.toByteArray(Charsets.UTF_8).size <= maxBytes }

    enum class TraceSlot {
        LOCK_FOCUS_LOST,
        TRIGGER_WINDOW_STATE,
        TRIGGER_RING_END,
        PULSE_STATE,
        PULSE_CONTENT,
        PULSE_LATE,
        PULSE_TAIL,
        PULSE_FINAL,
        FOLLOWUP,
        RESYNC_EXPAND,
        RESYNC_DISMISS,
        PANEL_COLLAPSE,
        HOME_FALLBACK,
        POST_HOME_LOCK_RAISE,
        POST_HOME_RECHECK_OK,
        POST_HOME_RECHECK_RAISE,
        LAUNCHER_SEEN,
        LOCK_FOCUS_REGAINED,
    }

    enum class FocusClass {
        OWN_APP,
        SYSTEMUI_SYSTEM,
        OTHER_APP,
        OTHER_SYSTEM,
        NONE,
        UNREADABLE,
    }

    enum class PanelCheckResult {
        NOT_RUN,
        NO_WINDOW,
        NO_ROOT,
        NOT_SHADE,
        NO_MARKER,
        NOT_TARGET,
        COLLAPSED,
        REFUSED,
    }

    enum class PostCallTimelineClass {
        UNKNOWN,
        DISMISS_ACCEPTED_UNCONFIRMED_FOCUS,
        DISMISS_REFUSED_POST_PRESENT,
    }

    enum class TraceState {
        SERVICE_UNBOUND,
        NO_SERVICE_EVENT,
        EVENTS,
    }

    enum class PostPackageBucket {
        OWN_APP,
        SYSTEMUI,
        OTHER,
        UNKNOWN,
    }

    enum class WindowFocusBucket {
        LOCK_ACTIVITY,
        SYSTEMUI_SHADE,
        SYSTEMUI_OTHER,
        OTHER_APP,
        UNKNOWN,
    }

    enum class E06Outcome {
        PASS,
        FAIL,
    }

    data class ShadeTraceRecord(
        val elapsedMs: Long,
        val seq: Int,
        val slot: TraceSlot,
        val locked: Boolean,
        val ringing: Boolean,
        val dismissReturned: Boolean? = null,
        val postCallHasDismissAction15: Boolean? = null,
        val expandReturned: Boolean? = null,
        val homeReturned: Boolean? = null,
        val postCallFocusClass: FocusClass = FocusClass.NONE,
        val panelResult: PanelCheckResult = PanelCheckResult.NOT_RUN,
        val panelOffersCollapse: Boolean? = null,
        val panelAreaPct: Int? = null,
        val panelScannedNodes: Int? = null,
        val panelActionIds: List<Int> = emptyList(),
    ) {
        fun format(): String {
            val parts = ArrayList<String>(12)
            parts.add("t=${elapsedMs.coerceAtLeast(0L)}")
            parts.add("seq=$seq")
            parts.add("slot=${slot.name}")
            parts.add("locked=$locked")
            parts.add("ringing=$ringing")
            dismissReturned?.let { parts.add("dismissReturned=$it") }
            postCallHasDismissAction15?.let { parts.add("postCallHasAction15=$it") }
            expandReturned?.let { parts.add("expandReturned=$it") }
            homeReturned?.let { parts.add("homeReturned=$it") }
            if (postCallFocusClass != FocusClass.NONE) {
                parts.add("postCallFocus=${postCallFocusClass.name}")
            }
            if (panelResult != PanelCheckResult.NOT_RUN) {
                parts.add("panel=${panelResult.name}")
                panelOffersCollapse?.let { parts.add("offers=$it") }
                panelAreaPct?.let { parts.add("areaPct=${it.coerceIn(0, 100)}") }
                panelScannedNodes?.let { parts.add("scanned=${it.coerceIn(0, ShadePolicy.MAX_COLLAPSE_SCAN_NODES)}") }
                val ids = normalizeActionIds(panelActionIds)
                parts.add("ids=${if (ids.isEmpty()) "0" else ids.joinToString("+")}")
            }
            return parts.joinToString(" ")
        }
    }

    data class TraceSnapshot(
        val head: List<ShadeTraceRecord>,
        val droppedMiddle: Int,
        val tail: List<ShadeTraceRecord>,
        val totalRecorded: Int,
        val timelineClass: PostCallTimelineClass,
    ) {
        fun format(): String {
            val headStr = head.joinToString(" | ") { it.format() }
            val tailStr = tail.joinToString(" | ") { it.format() }
            return "timeline=${timelineClass.name} total=$totalRecorded headCount=${head.size} " +
                "droppedMiddle=$droppedMiddle tailCount=${tail.size} " +
                "head=[$headStr] tail=[$tailStr]"
        }
    }

    data class E06FailureSummary(
        val openRequested: Boolean,
        val elapsedMs: Long,
        val traceState: TraceState,
        val timelineClass: PostCallTimelineClass,
        val postPkgBucket: PostPackageBucket,
        val focusBucket: WindowFocusBucket,
        val focusedAppIsLock: Boolean?,
        val shadeVisibleInWm: Boolean?,
        val lockIsShowing: Boolean,
        val lockStateActive: Boolean,
        val serviceRunning: Boolean,
        val keyguardLocked: Boolean?,
        val headCount: Int,
        val droppedMiddle: Int,
        val tailCount: Int,
    ) {
        fun format(): String =
            "openRequested=$openRequested elapsedMs=${elapsedMs.coerceAtLeast(0L)} " +
                "traceState=${traceState.name} timeline=${timelineClass.name} " +
                "postPkg=${postPkgBucket.name} focus=${focusBucket.name} " +
                "focusedAppIsLock=$focusedAppIsLock shadeVisibleInWm=$shadeVisibleInWm " +
                "lockIsShowing=$lockIsShowing lockStateActive=$lockStateActive " +
                "serviceRunning=$serviceRunning keyguardLocked=$keyguardLocked " +
                "headCount=$headCount droppedMiddle=$droppedMiddle tailCount=$tailCount"
    }

    fun normalizeActionIds(ids: List<Int>?): List<Int> =
        ids?.distinct()?.sorted()?.take(MAX_PANEL_ACTION_IDS) ?: emptyList()

    /**
     * Classifies post-call dismiss observations conservatively:
     * - Any accepted dismiss (`dismissReturned == true`) -> [PostCallTimelineClass.DISMISS_ACCEPTED_UNCONFIRMED_FOCUS]
     *   (never claims a sustained focus change).
     * - Refused dismisses where EVERY post-call action check explicitly saw id 15 present ->
     *   [PostCallTimelineClass.DISMISS_REFUSED_POST_PRESENT].
     * - Everything else — including `dismissReturned == false` with `postCallHasDismissAction15 == false`,
     *   unreadable (`null`) post-call reads, mixed sequences, or zero dismiss attempts — classifies as
     *   [PostCallTimelineClass.UNKNOWN].
     */
    fun classifyPostCallTimeline(records: List<ShadeTraceRecord>): PostCallTimelineClass {
        val dismissRecords = records.filter { it.dismissReturned != null }
        if (dismissRecords.isEmpty()) return PostCallTimelineClass.UNKNOWN
        if (dismissRecords.any { it.dismissReturned == true }) {
            return PostCallTimelineClass.DISMISS_ACCEPTED_UNCONFIRMED_FOCUS
        }
        val allRefusedWithPostPresent = dismissRecords.all {
            it.dismissReturned == false && it.postCallHasDismissAction15 == true
        }
        return if (allRefusedWithPostPresent) {
            PostCallTimelineClass.DISMISS_REFUSED_POST_PRESENT
        } else {
            PostCallTimelineClass.UNKNOWN
        }
    }

    fun classifyFocusClass(
        windowPresent: Boolean,
        isSystemWindow: Boolean?,
        rootPackage: String?,
        ownPackage: String,
    ): FocusClass = when {
        !windowPresent -> FocusClass.NONE
        isSystemWindow == null || rootPackage == null -> FocusClass.UNREADABLE
        rootPackage == ownPackage -> FocusClass.OWN_APP
        isSystemWindow && rootPackage == ShadePolicy.SHADE_PACKAGE -> FocusClass.SYSTEMUI_SYSTEM
        isSystemWindow -> FocusClass.OTHER_SYSTEM
        else -> FocusClass.OTHER_APP
    }

    /**
     * Bounded head+tail trace buffer that pins the first [maxHead] records (capturing the opening
     * transition without drops) and retains the last [maxTail] records (capturing resync/collapse tail).
     */
    class HeadTailTraceBuffer(
        private val maxHead: Int = DEFAULT_HEAD_CAPACITY,
        private val maxTail: Int = DEFAULT_TAIL_CAPACITY,
    ) {
        /** `0L` while disabled; monotonic positive session id while enabled. */
        @Volatile private var activeGeneration = 0L
        private var nextGeneration = 0L
        @Volatile private var startElapsedMs = 0L
        private val head = ArrayList<ShadeTraceRecord>(maxHead.coerceAtLeast(0))
        private val tail = ArrayDeque<ShadeTraceRecord>()
        private var droppedMiddle = 0
        private var totalRecorded = 0
        private var sawDismissAttempt = false
        private var sawAcceptedDismiss = false
        private var sawRefusedWithoutConfirmedPostPresent = false

        fun isEnabled(): Boolean = activeGeneration != 0L

        /** Returns `0L` when disabled or the active session generation token when enabled. */
        fun currentGeneration(): Long = activeGeneration

        @Synchronized
        fun enableAndReset(nowElapsedMs: Long): Long {
            clearLocked()
            nextGeneration += 1L
            startElapsedMs = nowElapsedMs
            activeGeneration = nextGeneration
            return activeGeneration
        }

        @Synchronized
        fun disableAndReset() {
            activeGeneration = 0L
            startElapsedMs = 0L
            clearLocked()
        }

        /**
         * Generation-bound append: callers capture [currentGeneration] BEFORE any extra IPC reads
         * (without holding this lock across IPC) and pass it as [expectedGeneration]. Even if a
         * stale callback delivers with an equal or later clock after disable + re-enable, its
         * stale generation cannot match [activeGeneration] and is rejected under the lock.
         */
        @Synchronized
        fun recordIfGenerationMatches(
            expectedGeneration: Long,
            nowElapsedMs: Long,
            slot: TraceSlot,
            locked: Boolean,
            ringing: Boolean,
            dismissReturned: Boolean? = null,
            postCallHasDismissAction15: Boolean? = null,
            expandReturned: Boolean? = null,
            homeReturned: Boolean? = null,
            postCallFocusClass: FocusClass = FocusClass.NONE,
            panelResult: PanelCheckResult = PanelCheckResult.NOT_RUN,
            panelOffersCollapse: Boolean? = null,
            panelAreaPct: Int? = null,
            panelScannedNodes: Int? = null,
            panelActionIds: List<Int> = emptyList(),
        ): ShadeTraceRecord? {
            if (expectedGeneration == 0L || expectedGeneration != activeGeneration) return null
            return record(
                elapsedMs = (nowElapsedMs - startElapsedMs).coerceAtLeast(0L),
                slot = slot,
                locked = locked,
                ringing = ringing,
                dismissReturned = dismissReturned,
                postCallHasDismissAction15 = postCallHasDismissAction15,
                expandReturned = expandReturned,
                homeReturned = homeReturned,
                postCallFocusClass = postCallFocusClass,
                panelResult = panelResult,
                panelOffersCollapse = panelOffersCollapse,
                panelAreaPct = panelAreaPct,
                panelScannedNodes = panelScannedNodes,
                panelActionIds = panelActionIds,
            )
        }

        @Synchronized
        fun record(
            elapsedMs: Long,
            slot: TraceSlot,
            locked: Boolean,
            ringing: Boolean,
            dismissReturned: Boolean? = null,
            postCallHasDismissAction15: Boolean? = null,
            expandReturned: Boolean? = null,
            homeReturned: Boolean? = null,
            postCallFocusClass: FocusClass = FocusClass.NONE,
            panelResult: PanelCheckResult = PanelCheckResult.NOT_RUN,
            panelOffersCollapse: Boolean? = null,
            panelAreaPct: Int? = null,
            panelScannedNodes: Int? = null,
            panelActionIds: List<Int> = emptyList(),
        ): ShadeTraceRecord {
            totalRecorded += 1
            if (dismissReturned != null) {
                sawDismissAttempt = true
                if (dismissReturned) {
                    sawAcceptedDismiss = true
                } else if (postCallHasDismissAction15 != true) {
                    sawRefusedWithoutConfirmedPostPresent = true
                }
            }
            val entry = ShadeTraceRecord(
                elapsedMs = elapsedMs.coerceAtLeast(0L),
                seq = totalRecorded,
                slot = slot,
                locked = locked,
                ringing = ringing,
                dismissReturned = dismissReturned,
                postCallHasDismissAction15 = postCallHasDismissAction15,
                expandReturned = expandReturned,
                homeReturned = homeReturned,
                postCallFocusClass = postCallFocusClass,
                panelResult = panelResult,
                panelOffersCollapse = panelOffersCollapse,
                panelAreaPct = panelAreaPct?.coerceIn(0, 100),
                panelScannedNodes = panelScannedNodes?.coerceIn(0, ShadePolicy.MAX_COLLAPSE_SCAN_NODES),
                panelActionIds = normalizeActionIds(panelActionIds),
            )
            if (head.size < maxHead) {
                head.add(entry)
            } else if (maxTail > 0) {
                while (tail.size >= maxTail) {
                    tail.removeFirst()
                    droppedMiddle += 1
                }
                tail.addLast(entry)
            } else {
                droppedMiddle += 1
            }
            return entry
        }

        @Synchronized
        fun reset() {
            clearLocked()
        }

        private fun clearLocked() {
            head.clear()
            tail.clear()
            droppedMiddle = 0
            totalRecorded = 0
            sawDismissAttempt = false
            sawAcceptedDismiss = false
            sawRefusedWithoutConfirmedPostPresent = false
        }

        @Synchronized
        fun snapshot(): TraceSnapshot {
            val headCopy = head.toList()
            val tailCopy = tail.toList()
            val timeline = when {
                !sawDismissAttempt -> PostCallTimelineClass.UNKNOWN
                sawAcceptedDismiss -> PostCallTimelineClass.DISMISS_ACCEPTED_UNCONFIRMED_FOCUS
                !sawRefusedWithoutConfirmedPostPresent -> PostCallTimelineClass.DISMISS_REFUSED_POST_PRESENT
                else -> PostCallTimelineClass.UNKNOWN
            }
            return TraceSnapshot(
                head = headCopy,
                droppedMiddle = droppedMiddle,
                tail = tailCopy,
                totalRecorded = totalRecorded,
                timelineClass = timeline,
            )
        }
    }

    object E06FailureClassifier {
        private val WINDOW_TOKEN_REGEX = Regex("""Window\{[^}]*\bu\d+\s+([^\s}]+)""")
        private val ACTIVITY_TOKEN_REGEX = Regex("""ActivityRecord\{[^}]*\bu\d+\s+([^\s}]+)""")

        fun classifyPostPackage(rawPkg: String?, ownPackage: String): PostPackageBucket = when {
            rawPkg.isNullOrBlank() -> PostPackageBucket.UNKNOWN
            rawPkg == ownPackage -> PostPackageBucket.OWN_APP
            rawPkg == ShadePolicy.SHADE_PACKAGE -> PostPackageBucket.SYSTEMUI
            else -> PostPackageBucket.OTHER
        }

        internal fun isExactComponentMatch(
            componentToken: String,
            ownPackage: String,
            lockActivityClass: String,
        ): Boolean {
            if (ownPackage.isBlank() || lockActivityClass.isBlank()) return false
            val fullComponent = "$ownPackage/$lockActivityClass"
            if (componentToken == fullComponent) return true
            val prefix = "$ownPackage."
            if (lockActivityClass.startsWith(prefix)) {
                val shortComponent = "$ownPackage/.${lockActivityClass.removePrefix(prefix)}"
                if (componentToken == shortComponent) return true
            }
            return false
        }

        private fun isNotificationShadeToken(token: String): Boolean {
            if (token.equals("NotificationShade", ignoreCase = true)) return true
            val slash = token.indexOf('/')
            if (slash <= 0) return false
            val pkg = token.substring(0, slash)
            val cls = token.substring(slash + 1)
            return pkg == ShadePolicy.SHADE_PACKAGE &&
                (cls.equals("NotificationShade", ignoreCase = true) ||
                    cls.endsWith(".NotificationShade", ignoreCase = true) ||
                    cls.endsWith(".NotificationShadeWindowView", ignoreCase = true))
        }

        private fun isSystemUiWindowToken(token: String): Boolean =
            token == ShadePolicy.SHADE_PACKAGE || token.startsWith("${ShadePolicy.SHADE_PACKAGE}/")

        fun classifyFocusFromWindowDump(
            rawFocusDump: String?,
            ownPackage: String,
            lockActivityClass: String = DEFAULT_LOCK_ACTIVITY_CLASS,
        ): WindowFocusBucket {
            if (rawFocusDump.isNullOrBlank()) return WindowFocusBucket.UNKNOWN
            val focusLine = rawFocusDump.lineSequence()
                .map { it.trim() }
                .firstOrNull { it.contains("mCurrentFocus=") }
                ?: return WindowFocusBucket.UNKNOWN
            val token = WINDOW_TOKEN_REGEX.find(focusLine)?.groupValues?.getOrNull(1)
                ?: return WindowFocusBucket.UNKNOWN
            return when {
                isNotificationShadeToken(token) -> WindowFocusBucket.SYSTEMUI_SHADE
                isExactComponentMatch(token, ownPackage, lockActivityClass) -> WindowFocusBucket.LOCK_ACTIVITY
                isSystemUiWindowToken(token) -> WindowFocusBucket.SYSTEMUI_OTHER
                else -> WindowFocusBucket.OTHER_APP
            }
        }

        fun classifyFocusedAppIsLock(
            rawFocusDump: String?,
            ownPackage: String,
            lockActivityClass: String = DEFAULT_LOCK_ACTIVITY_CLASS,
        ): Boolean? {
            if (rawFocusDump.isNullOrBlank()) return null
            val appLine = rawFocusDump.lineSequence()
                .map { it.trim() }
                .firstOrNull { it.contains("mFocusedApp=") }
                ?: return null
            val token = ACTIVITY_TOKEN_REGEX.find(appLine)?.groupValues?.getOrNull(1)
                ?: return null
            return isExactComponentMatch(token, ownPackage, lockActivityClass)
        }

        fun classifyShadeVisible(rawVisibleDump: String?): Boolean? {
            if (rawVisibleDump.isNullOrBlank()) return null
            val windowLines = rawVisibleDump.lineSequence()
                .map { it.trim() }
                .filter { it.startsWith("Window #") }
                .toList()
            if (windowLines.isEmpty()) return null
            return windowLines.any { line ->
                val token = WINDOW_TOKEN_REGEX.find(line)?.groupValues?.getOrNull(1) ?: return@any false
                isNotificationShadeToken(token)
            }
        }

        /**
         * Exception-safe classification boundary: all raw suppliers execute inside [runCatching]
         * and map errors strictly to `UNKNOWN` / `null`. No raw strings or exception messages can
         * propagate into the returned [E06FailureSummary].
         */
        fun classifySafe(
            ownPackage: String,
            openRequested: Boolean,
            elapsedMs: Long,
            serviceBound: Boolean,
            traceSnapshot: TraceSnapshot?,
            currentPackageSupplier: () -> String?,
            focusDumpSupplier: () -> String?,
            visibleDumpSupplier: () -> String?,
            lockIsShowing: Boolean,
            lockStateActive: Boolean,
            serviceRunning: Boolean,
            keyguardLockedSupplier: () -> Boolean?,
            lockActivityClass: String = DEFAULT_LOCK_ACTIVITY_CLASS,
        ): E06FailureSummary {
            val rawPkg = runCatching { currentPackageSupplier() }.getOrNull()
            val rawFocus = runCatching { focusDumpSupplier() }.getOrNull()
            val rawVisible = runCatching { visibleDumpSupplier() }.getOrNull()
            val keyguardLocked = runCatching { keyguardLockedSupplier() }.getOrNull()

            val traceState = when {
                !serviceBound || traceSnapshot == null -> TraceState.SERVICE_UNBOUND
                traceSnapshot.totalRecorded == 0 -> TraceState.NO_SERVICE_EVENT
                else -> TraceState.EVENTS
            }

            return E06FailureSummary(
                openRequested = openRequested,
                elapsedMs = elapsedMs.coerceAtLeast(0L),
                traceState = traceState,
                timelineClass = traceSnapshot?.timelineClass ?: PostCallTimelineClass.UNKNOWN,
                postPkgBucket = classifyPostPackage(rawPkg, ownPackage),
                focusBucket = classifyFocusFromWindowDump(rawFocus, ownPackage, lockActivityClass),
                focusedAppIsLock = classifyFocusedAppIsLock(rawFocus, ownPackage, lockActivityClass),
                shadeVisibleInWm = classifyShadeVisible(rawVisible),
                lockIsShowing = lockIsShowing,
                lockStateActive = lockStateActive,
                serviceRunning = serviceRunning,
                keyguardLocked = keyguardLocked,
                headCount = traceSnapshot?.head?.size ?: 0,
                droppedMiddle = traceSnapshot?.droppedMiddle ?: 0,
                tailCount = traceSnapshot?.tail?.size ?: 0,
            )
        }

        fun formatDiagnosticLine(
            outcome: E06Outcome,
            summary: E06FailureSummary,
            trace: TraceSnapshot?,
        ): String {
            val tracePart = trace?.format() ?: "timeline=UNKNOWN total=0 headCount=0 droppedMiddle=0 tailCount=0 head=[] tail=[]"
            return "AL01_E06_DIAG outcome=${outcome.name} ${summary.format()} $tracePart"
        }

        /**
         * Formats one complete multi-line `OsraE06Trace` frame (`part=0/<n>` header plus
         * `part=1/<n>..part=<n-1>/<n>` records) tied to [runNonce] (128-bit lowercase hex from
         * CI instrumentation args, or `"none"` for local runs) with an IEEE CRC32 over the
         * `role=` record payloads. Every line stays well within [MAX_FRAME_LINE_BYTES] (512 B).
         */
        fun formatDiagnosticFrame(
            outcome: E06Outcome,
            summary: E06FailureSummary,
            trace: TraceSnapshot?,
            runNonce: String?,
        ): List<String> {
            val normalizedNonce = normalizeRunNonce(runNonce)
            val head = trace?.head ?: emptyList()
            val tail = trace?.tail ?: emptyList()
            val totalRecorded = trace?.totalRecorded ?: 0
            val totalParts = 1 + head.size + tail.size

            val roleRecords = ArrayList<String>(head.size + tail.size)
            for (index in head.indices) {
                roleRecords.add("role=H${index + 1} ${head[index].format()}")
            }
            for (index in tail.indices) {
                roleRecords.add("role=T${index + 1} ${tail[index].format()}")
            }

            val crcHex = computeFrameCrc32Hex(roleRecords)
            val lines = ArrayList<String>(totalParts)
            lines.add(
                "AL01_E06_DIAG v=$FRAME_PROTOCOL_VERSION run=$normalizedNonce " +
                    "part=0/$totalParts outcome=${outcome.name} ${summary.format()} " +
                    "total=$totalRecorded crc=$crcHex",
            )
            for (index in roleRecords.indices) {
                lines.add(
                    "AL01_E06_DIAG v=$FRAME_PROTOCOL_VERSION run=$normalizedNonce " +
                        "part=${index + 1}/$totalParts ${roleRecords[index]}",
                )
            }
            return lines
        }
    }
}
