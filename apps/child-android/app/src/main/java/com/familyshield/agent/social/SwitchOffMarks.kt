package com.familyshield.agent.social

import android.content.Context
import android.content.SharedPreferences
import com.familyshield.agent.data.RuleRepository
import com.familyshield.agent.data.WaitingClock
import dagger.hilt.android.qualifiers.ApplicationContext
import javax.inject.Inject
import javax.inject.Singleton

/**
 * ADR-0094 §5: when a parent switches an app or a kind of search off, what waits of it is deleted, and switching it on again a moment later
 * must not save it. So every "off" leaves a mark that is stored before the new rules are used and that stays until the
 * deletion is stored, also over a restart. Lines read up to the mark never go out; every later one is behind it.
 *
 * The order is what counts, not the time: [readMoment] gives a line read after the mark a later value than the mark, also
 * within the same millisecond, and [rulesArrived] puts the mark behind every value given before. Values are on the
 * [WaitingClock].
 *
 * What is still to be deleted is also in the same write as the new rules, and the next start of the app takes it back from
 * there ([takeBack]). So the mark is on the phone even when its own storage failed. Rules that can't be stored are not used.
 */
@Singleton
class SwitchOffMarks internal constructor(
    private val store: SharedPreferences?,
    private val clock: () -> Long,
) {
    @Inject
    constructor(@ApplicationContext context: Context) : this(
        context.getSharedPreferences("scan_switched_off", Context.MODE_PRIVATE),
        { WaitingClock.get(context).now() },
    )

    /** The marks whose lines may still be on the phone. */
    private val waiting: MutableMap<String, Long> =
        store?.all.orEmpty().mapNotNull { (app, upTo) -> (upTo as? Long)?.let { app to it } }.toMap(HashMap())

    /** Every mark of this process, also after its lines are gone: a line read before it may still be on its way here. */
    private val marks = HashMap(waiting)

    /** The latest value that a line of an app has. */
    private val newest = HashMap<String, Long>()

    /** Apps that were off the last time and are cleaned up: hearing the same again changes nothing. */
    private val off = HashSet<String>()

    /** The rules came from the server while protection runs. Rules that arrive during a pause say nothing about a parent's choice. */
    @Synchronized
    fun rulesArrived(flags: Map<String, Boolean>?) {
        val nowOff = (APPS + SEARCHES).filterNot { RuleRepository.socialMonitoringEnabled(flags, it.removePrefix(SEARCH)) }
        off.retainAll(nowOff.toSet())
        val now = clock()
        val changed = nowOff.filter { it !in off || (newest[it] ?: Long.MIN_VALUE) > (marks[it] ?: Long.MIN_VALUE) }
        if (changed.isEmpty()) return
        for (app in changed) {
            val upTo = maxOf(now, newest[app] ?: now, marks[app] ?: now)
            marks[app] = upTo
            waiting[app] = upTo
        }
        off += changed
        save(changed)
    }

    /** The value for a line of [app] that is being read now. */
    @Synchronized
    fun readMoment(app: String, now: Long): Long {
        val value = maxOf(now, marks[app]?.plus(1) ?: now)
        stored(app, value)
        return value
    }

    /** A line of [app] with this value waits on the phone. After a lost date it can be ahead of the clock. */
    @Synchronized
    fun stored(app: String, readAt: Long) {
        newest[app] = maxOf(readAt, newest[app] ?: readAt)
    }

    /** Test seam: the lines that waited before the app started are read in the background. */
    @Synchronized
    internal fun knows(app: String): Boolean = app in newest

    /** True for a line that was read before its app was last switched off. */
    @Synchronized
    fun isBeforeOff(app: String, readAt: Long): Boolean = marks[app]?.let { readAt <= it } == true

    /** What still has to be deleted of the messages: per app everything up to the value. */
    @Synchronized
    fun toDelete(): Map<String, Long> = waiting.filterKeys { !it.startsWith(SEARCH) }

    /** Of both; this is what goes into the write with the rules. */
    @Synchronized
    fun allToDelete(): Map<String, Long> = HashMap(waiting)

    /** The same for the searches, per [searchesOf]. */
    @Synchronized
    fun searchesToDelete(): Map<String, Long> = waiting.filterKeys { it.startsWith(SEARCH) }

    /** The lines of [deleted] are gone. A mark that was set again meanwhile stays. */
    @Synchronized
    fun deleted(deleted: Map<String, Long>) {
        val done = deleted.filter { (app, upTo) -> waiting[app] == upTo }.keys
        if (done.isEmpty()) return
        waiting -= done
        save(done)
    }

    /** The marks that were stored with the rules. One that is done with already only deletes nothing again. */
    @Synchronized
    fun takeBack(kept: Map<String, Long>) {
        for ((app, upTo) in kept) {
            marks[app] = maxOf(upTo, marks[app] ?: upTo)
            waiting[app] = maxOf(upTo, waiting[app] ?: upTo)
        }
    }

    // NOTE: commit, not apply: the rules that follow must not be on the phone before the mark is.
    @Suppress("ApplySharedPref")
    private fun save(apps: Collection<String>) {
        val edit = store?.edit() ?: return
        for (app in apps) waiting[app]?.let { edit.putLong(app, it) } ?: edit.remove(app)
        runCatching { edit.commit() }
    }

    companion object {
        /** Every name that a waiting line can carry. */
        private val APPS = MonitoredApps.APP_KEYS + "sms"

        /** YouTube has one switch for its comments and its searches, and each is deleted by itself, so the names differ. */
        private const val SEARCH = "search:"
        private val SEARCHES = listOf("youtube", "web_search", RuleRepository.IN_APP_SEARCH_KEY).map(::searchesOf)

        /** The name in here for the searches that the parent's switch [key] governs. */
        fun searchesOf(key: String): String = SEARCH + key
    }
}
