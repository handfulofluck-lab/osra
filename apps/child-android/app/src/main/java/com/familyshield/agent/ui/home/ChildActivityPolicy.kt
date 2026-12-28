package com.familyshield.agent.ui.home

import com.familyshield.agent.enforcement.EssentialPackages
import com.familyshield.agent.telemetry.AppLabelPolicy

/** One line of "My activity". */
sealed interface ChildActivityLine {
    val minutes: Int

    /** Time spent in OSRA Kids itself. */
    data class OwnApp(override val minutes: Int) : ChildActivityLine

    data class App(val label: String, override val minutes: Int) : ChildActivityLine

    /** Everything without a line of its own, added up. */
    data class OtherApps(override val minutes: Int) : ChildActivityLine
}

/**
 * The lines of "My activity" on the child's home page (#1179).
 *
 * - A child never reads a package id. [EssentialPackages.SCREEN_ON_HOME_BUCKET] is a counter, not an installed app, so
 *   it has no label to look up; it is the time in OSRA Kids.
 * - Android answers "not found" both for a removed app and for one hidden from us by package visibility (ADR-0021).
 *   The two can't be told apart, so neither is called removed: their minutes go to [ChildActivityLine.OtherApps].
 * - The lines add up to "Used … today" ([EssentialPackages.sumDailyBudgetMinutes]).
 */
object ChildActivityPolicy {

    /** Lines with a name of their own; the rest is added up. */
    const val MAX_NAMED_LINES: Int = 10

    fun lines(minutesUsedToday: Map<String, Int>, labelOf: (String) -> String?): List<ChildActivityLine> {
        val used = minutesUsedToday.filterValues { it > 0 }
        val (own, others) = used.entries.partition {
            it.key == EssentialPackages.SCREEN_ON_HOME_BUCKET || it.key == EssentialPackages.OWN_PACKAGE
        }
        val ownMinutes = own.sumOf { it.value }
        val named = buildList {
            if (ownMinutes > 0) add(ChildActivityLine.OwnApp(ownMinutes))
            others.forEach { (packageId, minutes) ->
                AppLabelPolicy.labelOrNull(labelOf(packageId), packageId)?.let { add(ChildActivityLine.App(it, minutes)) }
            }
        }.sortedByDescending { it.minutes }.take(MAX_NAMED_LINES)
        val rest = used.values.sum() - named.sumOf { it.minutes }
        return if (rest > 0) named + ChildActivityLine.OtherApps(rest) else named
    }
}
