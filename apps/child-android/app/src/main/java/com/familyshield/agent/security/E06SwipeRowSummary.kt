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

    fun isShadeVisibleInWindowDump(rawVisibleDump: String?): Boolean? {
        if (rawVisibleDump.isNullOrBlank()) return null
        val windowLines = rawVisibleDump.lineSequence()
            .map { it.trim() }
            .filter { it.startsWith("Window #") }
            .toList()
        if (windowLines.isEmpty()) return null
        return windowLines.any { line ->
            val token = WINDOW_TOKEN_REGEX.find(line)?.groupValues?.getOrNull(1) ?: return@any false
            if (token.equals("NotificationShade", ignoreCase = true)) return@any true
            val slash = token.indexOf('/')
            if (slash <= 0) return@any false
            val pkg = token.substring(0, slash)
            val cls = token.substring(slash + 1)
            pkg == ShadePolicy.SHADE_PACKAGE &&
                (cls.equals("NotificationShade", ignoreCase = true) ||
                    cls.endsWith(".NotificationShade", ignoreCase = true) ||
                    cls.endsWith(".NotificationShadeWindowView", ignoreCase = true))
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
            "elapsedMs=$elapsed"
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
}
