package com.familyshield.agent.security

import java.util.zip.CRC32

/**
 * Closed-vocabulary classification and summary formatting for the #741 AL01/E06 finger-swipe
 * notification-shade instrumentation row.
 *
 * Pure JVM logic so every counting rule (including counting `NOT_MEASURED` attempts strictly
 * separate from `MEASURED` rounds, and failing on any open panel or unreturned Lock) is
 * unit-tested with explicit mutants alongside the emulator row.
 */
object E06SwipeRowSummary {

    private val WINDOW_TOKEN_REGEX = Regex("""Window\{[^}]*\bu\d+\s+([^\s}]+)""")
    private val ACTIVITY_RECORD_TOKEN_REGEX = Regex("""ActivityRecord\{[^}]*\bu\d+\s+([^\s}]+)""")

    enum class FocusBucket {
        LOCK_ACTIVITY,
        SYSTEMUI_SHADE,
        SYSTEMUI_OTHER,
        LAUNCHER,
        SYSTEM_DIALOG,
        OWN_APP_OTHER,
        OTHER_APP,
        UNKNOWN,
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

    private fun isLockActivityToken(
        token: String,
        ownPackage: String,
        lockActivityClass: String,
    ): Boolean {
        val fullComponent = "$ownPackage/$lockActivityClass"
        val shortComponent = if (lockActivityClass.startsWith("$ownPackage.")) {
            "$ownPackage/.${lockActivityClass.removePrefix("$ownPackage.")}"
        } else {
            null
        }
        return token == fullComponent || (shortComponent != null && token == shortComponent)
    }

    private fun classifyWindowToken(
        token: String,
        ownPackage: String,
        lockActivityClass: String,
    ): FocusBucket {
        if (isNotificationShadeToken(token)) return FocusBucket.SYSTEMUI_SHADE
        if (isLockActivityToken(token, ownPackage, lockActivityClass)) return FocusBucket.LOCK_ACTIVITY
        if (token == ownPackage || token.startsWith("$ownPackage/")) {
            return FocusBucket.OWN_APP_OTHER
        }
        if (token == ShadePolicy.SHADE_PACKAGE || token.startsWith("${ShadePolicy.SHADE_PACKAGE}/")) {
            return FocusBucket.SYSTEMUI_OTHER
        }
        val pkg = token.substringBefore('/')
        if (pkg == "com.google.android.apps.nexuslauncher" ||
            pkg == "com.android.launcher" ||
            pkg == "com.android.launcher3" ||
            pkg == "com.sec.android.app.launcher" ||
            pkg == "com.miui.home" ||
            pkg.contains("launcher", ignoreCase = true)
        ) {
            return FocusBucket.LAUNCHER
        }
        if (pkg == "android" || token.startsWith("Application Not Responding", ignoreCase = true)) {
            return FocusBucket.SYSTEM_DIALOG
        }
        return FocusBucket.OTHER_APP
    }

    fun classifyFocusFromWindowDump(
        rawFocusDump: String?,
        ownPackage: String,
        lockActivityClass: String = "com.familyshield.agent.commands.LockActivity",
    ): FocusBucket {
        if (rawFocusDump.isNullOrBlank()) return FocusBucket.UNKNOWN
        val focusLine = rawFocusDump.lineSequence()
            .map { it.trim() }
            .firstOrNull { it.contains("mCurrentFocus=") }
            ?: return FocusBucket.UNKNOWN
        if (focusLine.contains("Application Not Responding", ignoreCase = true)) {
            return FocusBucket.SYSTEM_DIALOG
        }
        val token = WINDOW_TOKEN_REGEX.find(focusLine)?.groupValues?.getOrNull(1)
            ?: return FocusBucket.UNKNOWN
        return classifyWindowToken(token, ownPackage, lockActivityClass)
    }

    fun classifyFocusedAppFromWindowDump(
        rawFocusDump: String?,
        ownPackage: String,
        lockActivityClass: String = "com.familyshield.agent.commands.LockActivity",
    ): FocusBucket {
        if (rawFocusDump.isNullOrBlank()) return FocusBucket.UNKNOWN
        val appLine = rawFocusDump.lineSequence()
            .map { it.trim() }
            .firstOrNull { it.contains("mFocusedApp=") }
            ?: return FocusBucket.UNKNOWN
        val token = ACTIVITY_RECORD_TOKEN_REGEX.find(appLine)?.groupValues?.getOrNull(1)
            ?: return FocusBucket.UNKNOWN
        return classifyWindowToken(token, ownPackage, lockActivityClass)
    }

    fun isLockVisibleInWindowDump(
        rawVisibleDump: String?,
        ownPackage: String,
        lockActivityClass: String = "com.familyshield.agent.commands.LockActivity",
    ): Boolean? {
        if (rawVisibleDump.isNullOrBlank()) return null
        val windowLines = rawVisibleDump.lineSequence()
            .map { it.trim() }
            .filter { it.startsWith("Window #") }
            .toList()
        if (windowLines.isEmpty()) return null
        return windowLines.any { line ->
            val token = WINDOW_TOKEN_REGEX.find(line)?.groupValues?.getOrNull(1) ?: return@any false
            isLockActivityToken(token, ownPackage, lockActivityClass)
        }
    }

    fun isShadeVisibleInWindowDump(rawVisibleDump: String?): Boolean? {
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

    enum class AttemptOutcome {
        MEASURED_PASS,
        MEASURED_FAIL,
        NOT_MEASURED,
    }

    data class RoundRecord(
        val attempt: Int,
        val measuredIndex: Int?,
        val outcome: AttemptOutcome,
        val firstPostCallHasAction15: Boolean?,
        val firstDismissReturned: Boolean?,
        val dismissCalls: Int,
        val panelOpenAtEnd: Boolean,
        val lockReturned: Boolean,
        val elapsedMs: Long?,
        val focusAtEnd: FocusBucket = FocusBucket.UNKNOWN,
    )

    data class Aggregate(
        val targetMeasured: Int,
        val totalAttempts: Int,
        val measured: Int,
        val notMeasured: Int,
        val passed: Int,
        val failed: Int,
        val firstAction15True: Int,
        val firstAction15False: Int,
        val firstAction15Unknown: Int,
        val firstDismissTrue: Int,
        val firstDismissFalse: Int,
        val firstDismissNone: Int,
        val panelOpenAtEndCount: Int,
        val minElapsedMs: Long?,
        val maxElapsedMs: Long?,
    ) {
        val meetsTarget: Boolean
            get() = measured >= targetMeasured && failed == 0
    }

    fun classifyAttempt(
        panelOpened: Boolean,
        panelOpenAtEnd: Boolean,
        lockReturned: Boolean,
    ): AttemptOutcome {
        if (!panelOpened) return AttemptOutcome.NOT_MEASURED
        return if (!panelOpenAtEnd && lockReturned) {
            AttemptOutcome.MEASURED_PASS
        } else {
            AttemptOutcome.MEASURED_FAIL
        }
    }

    fun aggregate(targetMeasured: Int, records: List<RoundRecord>): Aggregate {
        val measuredRecords = records.filter { it.outcome != AttemptOutcome.NOT_MEASURED }
        val notMeasured = records.count { it.outcome == AttemptOutcome.NOT_MEASURED }
        val passed = measuredRecords.count { it.outcome == AttemptOutcome.MEASURED_PASS }
        val failed = measuredRecords.count { it.outcome == AttemptOutcome.MEASURED_FAIL }
        val elapsedValues = measuredRecords.mapNotNull { it.elapsedMs }
        return Aggregate(
            targetMeasured = targetMeasured,
            totalAttempts = records.size,
            measured = measuredRecords.size,
            notMeasured = notMeasured,
            passed = passed,
            failed = failed,
            firstAction15True = measuredRecords.count { it.firstPostCallHasAction15 == true },
            firstAction15False = measuredRecords.count { it.firstPostCallHasAction15 == false },
            firstAction15Unknown = measuredRecords.count { it.firstPostCallHasAction15 == null },
            firstDismissTrue = measuredRecords.count { it.firstDismissReturned == true },
            firstDismissFalse = measuredRecords.count { it.firstDismissReturned == false },
            firstDismissNone = measuredRecords.count { it.firstDismissReturned == null },
            panelOpenAtEndCount = measuredRecords.count { it.panelOpenAtEnd },
            minElapsedMs = elapsedValues.minOrNull(),
            maxElapsedMs = elapsedValues.maxOrNull(),
        )
    }

    fun formatRoundLine(record: RoundRecord): String {
        val action15 = record.firstPostCallHasAction15?.toString() ?: "none"
        val dismissRet = record.firstDismissReturned?.toString() ?: "none"
        val elapsed = record.elapsedMs?.toString() ?: "none"
        val roundIdx = record.measuredIndex?.toString() ?: "0"
        return "AL01_E06_SWIPE_ROUND attempt=${record.attempt} round=$roundIdx " +
            "outcome=${record.outcome.name} firstPostCallHasAction15=$action15 " +
            "firstDismissReturned=$dismissRet dismissCalls=${record.dismissCalls} " +
            "panelOpenAtEnd=${record.panelOpenAtEnd} lockReturned=${record.lockReturned} " +
            "focusAtEnd=${record.focusAtEnd.name} elapsedMs=$elapsed"
    }

    fun formatSummaryLine(summary: Aggregate): String {
        val minMs = summary.minElapsedMs?.toString() ?: "none"
        val maxMs = summary.maxElapsedMs?.toString() ?: "none"
        val body = "AL01_E06_SWIPE_SUMMARY v=1 target=${summary.targetMeasured} " +
            "attempts=${summary.totalAttempts} measured=${summary.measured} " +
            "notMeasured=${summary.notMeasured} passed=${summary.passed} " +
            "failed=${summary.failed} firstAction15True=${summary.firstAction15True} " +
            "firstAction15False=${summary.firstAction15False} " +
            "firstAction15Unknown=${summary.firstAction15Unknown} " +
            "firstDismissTrue=${summary.firstDismissTrue} " +
            "firstDismissFalse=${summary.firstDismissFalse} " +
            "firstDismissNone=${summary.firstDismissNone} " +
            "panelOpenAtEnd=${summary.panelOpenAtEndCount} " +
            "minElapsedMs=$minMs maxElapsedMs=$maxMs meetsTarget=${summary.meetsTarget}"
        val crc = CRC32().apply { update(body.toByteArray(Charsets.UTF_8)) }.value
        return "$body crc=${crc.toString(16).padStart(8, '0')}"
    }

    enum class BurstOutcome {
        LOCK_BY_1S,
        LOCK_BY_3S,
        LOCK_BY_10S,
        LOCK_AWAY_AT_10S,
    }

    data class BurstCheckpoint(
        val sec: Int,
        val focus: FocusBucket,
        val focusedApp: FocusBucket,
        val panelOpen: Boolean?,
        val lockVisible: Boolean?,
        val lockFocus: Boolean,
        val lockShowing: Boolean,
        val lockActive: Boolean,
    ) {
        val lockInFront: Boolean
            get() = focus == FocusBucket.LOCK_ACTIVITY &&
                panelOpen != true &&
                lockFocus &&
                lockShowing &&
                lockActive
    }

    data class BurstRoundRecord(
        val burstSize: Int,
        val round: Int,
        val outcome: BurstOutcome,
        val at1s: BurstCheckpoint,
        val at3s: BurstCheckpoint,
        val at10s: BurstCheckpoint,
        val firstPostCallHasAction15: Boolean?,
        val firstDismissReturned: Boolean?,
        val dismissCalls: Int,
        val recoveredBeforeStart: Boolean = false,
    )

    data class BurstAggregate(
        val roundsPerSize: Int,
        val totalRounds: Int,
        val lockBy1s: Int,
        val lockBy3s: Int,
        val lockBy10s: Int,
        val lockAwayAt10s: Int,
        val burst2AwayAt10s: Int,
        val burst5AwayAt10s: Int,
        val panelOpenAt10sCount: Int,
        val firstAction15True: Int,
        val firstAction15False: Int,
        val firstAction15Unknown: Int,
        val firstDismissTrue: Int,
        val firstDismissFalse: Int,
        val firstDismissNone: Int,
    ) {
        val allLockedAt10s: Boolean
            get() = totalRounds >= roundsPerSize * 2 && lockAwayAt10s == 0 && panelOpenAt10sCount == 0
    }

    fun classifyBurstOutcome(
        at1s: BurstCheckpoint,
        at3s: BurstCheckpoint,
        at10s: BurstCheckpoint,
    ): BurstOutcome {
        if (!at10s.lockInFront) return BurstOutcome.LOCK_AWAY_AT_10S
        if (at1s.lockInFront) return BurstOutcome.LOCK_BY_1S
        if (at3s.lockInFront) return BurstOutcome.LOCK_BY_3S
        return BurstOutcome.LOCK_BY_10S
    }

    fun aggregateBurst(roundsPerSize: Int, records: List<BurstRoundRecord>): BurstAggregate =
        BurstAggregate(
            roundsPerSize = roundsPerSize,
            totalRounds = records.size,
            lockBy1s = records.count { it.outcome == BurstOutcome.LOCK_BY_1S },
            lockBy3s = records.count { it.outcome == BurstOutcome.LOCK_BY_3S },
            lockBy10s = records.count { it.outcome == BurstOutcome.LOCK_BY_10S },
            lockAwayAt10s = records.count { it.outcome == BurstOutcome.LOCK_AWAY_AT_10S },
            burst2AwayAt10s = records.count { it.burstSize == 2 && it.outcome == BurstOutcome.LOCK_AWAY_AT_10S },
            burst5AwayAt10s = records.count { it.burstSize == 5 && it.outcome == BurstOutcome.LOCK_AWAY_AT_10S },
            panelOpenAt10sCount = records.count { it.at10s.panelOpen == true },
            firstAction15True = records.count { it.firstPostCallHasAction15 == true },
            firstAction15False = records.count { it.firstPostCallHasAction15 == false },
            firstAction15Unknown = records.count { it.firstPostCallHasAction15 == null },
            firstDismissTrue = records.count { it.firstDismissReturned == true },
            firstDismissFalse = records.count { it.firstDismissReturned == false },
            firstDismissNone = records.count { it.firstDismissReturned == null },
        )

    private fun formatCheckpoint(cp: BurstCheckpoint): String {
        val panel = cp.panelOpen?.toString() ?: "unknown"
        val lockVis = cp.lockVisible?.toString() ?: "unknown"
        return "${cp.focus.name}/${cp.focusedApp.name}/panel=$panel/lockVis=$lockVis/lockFocus=${cp.lockFocus}/showing=${cp.lockShowing}"
    }

    fun formatBurstRoundLine(record: BurstRoundRecord): String {
        val action15 = record.firstPostCallHasAction15?.toString() ?: "none"
        val dismissRet = record.firstDismissReturned?.toString() ?: "none"
        return "AL01_E06_SWIPE_BURST_ROUND burst=${record.burstSize} round=${record.round} " +
            "outcome=${record.outcome.name} recoveredBefore=${record.recoveredBeforeStart} " +
            "at1s=${formatCheckpoint(record.at1s)} " +
            "at3s=${formatCheckpoint(record.at3s)} " +
            "at10s=${formatCheckpoint(record.at10s)} " +
            "firstPostCallHasAction15=$action15 firstDismissReturned=$dismissRet dismissCalls=${record.dismissCalls}"
    }

    fun formatBurstSummaryLine(summary: BurstAggregate): String {
        val body = "AL01_E06_SWIPE_BURST_SUMMARY v=1 roundsPerSize=${summary.roundsPerSize} " +
            "totalRounds=${summary.totalRounds} lockBy1s=${summary.lockBy1s} " +
            "lockBy3s=${summary.lockBy3s} lockBy10s=${summary.lockBy10s} " +
            "lockAwayAt10s=${summary.lockAwayAt10s} burst2AwayAt10s=${summary.burst2AwayAt10s} " +
            "burst5AwayAt10s=${summary.burst5AwayAt10s} panelOpenAt10s=${summary.panelOpenAt10sCount} " +
            "firstAction15True=${summary.firstAction15True} firstAction15False=${summary.firstAction15False} " +
            "firstAction15Unknown=${summary.firstAction15Unknown} firstDismissTrue=${summary.firstDismissTrue} " +
            "firstDismissFalse=${summary.firstDismissFalse} firstDismissNone=${summary.firstDismissNone} " +
            "allLockedAt10s=${summary.allLockedAt10s}"
        val crc = CRC32().apply { update(body.toByteArray(Charsets.UTF_8)) }.value
        return "$body crc=${crc.toString(16).padStart(8, '0')}"
    }
}
