package com.familyshield.agent.security

import android.content.Context
import android.util.Log
import java.io.File
import java.io.FileOutputStream
import java.nio.file.Files
import java.nio.file.StandardCopyOption
import java.util.UUID
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.NonCancellable
import kotlinx.coroutines.withContext

/**
 * Which pairing a waiting alert belongs to. A job carries the device id, or else the round it was queued in, and compares
 * that itself each time before it sends.
 *
 * Two small files, apart from the settings: a second copy of the device id with the rounds that belong to it, and a mark
 * that a pairing is new. Each mark is a round of its own.
 */
internal class AlertPairing(private val dir: File) {

    /** Whether the mark is there. */
    enum class Owed { NO, YES, UNREAD }

    /** What a new job is given: the id, or a tag instead. */
    class Origin(val deviceId: String?, val tag: String?)

    /** [rounds] belong to the pairing that is stored; null = nothing is written down about it. */
    class Now(val owed: Owed, val rounds: Set<String>?)

    enum class Step { GO_ON, WAIT, DISCARD }

    private class Copy(val id: String, val rounds: Set<String>)

    private val copy = File(dir, COPY)
    private val mark = File(dir, MARK)

    fun owed(): Owed {
        val names = runCatching { dir.list() }.getOrNull() ?: return Owed.UNREAD
        return if (MARK in names) Owed.YES else Owed.NO
    }

    /** Null when there is none; throws when it can't be read. */
    private fun secondCopy(): Copy? {
        if (COPY !in checkNotNull(dir.list())) return null
        val lines = copy.readLines().filter { it.isNotBlank() }
        return lines.firstOrNull()?.let { Copy(it, lines.drop(1).toSet()) }
    }

    fun originOf(fromSettings: String?): Origin = synchronized(LOCK) {
        fromSettings?.takeIf { it.isNotBlank() }?.let { return Origin(it, null) }
        when (owed()) {
            Owed.NO -> runCatching { secondCopy() }.getOrNull()?.let { Origin(it.id, null) } ?: Origin(null, UNKNOWN_BEFORE)
            Owed.YES -> Origin(null, runCatching { mark.readLines().first() }.getOrNull()?.let { UNKNOWN_IN + it } ?: UNKNOWN_UNREAD)
            Owed.UNREAD -> Origin(null, UNKNOWN_UNREAD)
        }
    }

    /** What a job compares itself with. */
    fun now(): Now = synchronized(LOCK) {
        val owed = owed()
        if (owed != Owed.NO) return Now(owed, null)
        runCatching { Now(owed, secondCopy()?.rounds) }.getOrElse { Now(Owed.UNREAD, null) }
    }

    /** Before a new pairing. False = the pairing may not begin. The rounds of a try that hasn't ended stay behind the new one. */
    fun begin(): Boolean = synchronized(LOCK) {
        val before = if (owed() == Owed.YES) runCatching { mark.readLines() }.getOrDefault(emptyList()) else emptyList()
        write(mark, (listOf(UUID.randomUUID().toString()) + before).joinToString("\n"))
    }

    /** The mark can't be written, and nothing was sent. */
    class CannotNote : Exception()

    /**
     * Asks for a new pairing and saves it, both in [pair], which says whether it was saved. The mark is written first and
     * stays until the end, whatever was stored by then.
     */
    suspend fun during(present: suspend () -> String?, pair: suspend () -> Boolean): Boolean {
        pairingUnderWay = true
        try {
            if (!withContext(Dispatchers.IO) { begin() }) throw CannotNote()
            return pair()
        } finally {
            pairingUnderWay = false
            withContext(NonCancellable + Dispatchers.IO) { settle(present) }
        }
    }

    /** The pairing is gone, and its id with it. */
    fun forgetCopy() {
        copy.delete()
    }

    /**
     * Writes down which rounds belong to the pairing that is stored, and takes the mark away. True when nothing is left to
     * do. [present] is read fresh from the settings and may throw.
     */
    suspend fun settle(present: suspend () -> String?): Boolean = runCatching {
        when (owed()) {
            Owed.UNREAD -> false
            Owed.NO -> {
                // Read before the id, and compared again at the end: by then another pairing may have come and gone.
                val written = secondCopy()?.rounds
                val id = present()?.takeIf { it.isNotBlank() }
                synchronized(LOCK) {
                    if (id == null || owed() != Owed.NO) return@synchronized
                    val before = secondCopy()
                    if (before?.id != id && before?.rounds == written) keep(id, setOf(if (before == null) FIRST else UUID.randomUUID().toString()))
                }
                true
            }
            Owed.YES -> {
                // Read before the id, and compared again at the end.
                val marked = mark.readText()
                val id = present()?.takeIf { it.isNotBlank() }
                synchronized(LOCK) {
                    // The id could be the earlier one still, and the new one be stored right after.
                    if (pairingUnderWay || mark.readText() != marked) return@synchronized false
                    if (id == null) return@synchronized mark.delete()
                    val before = secondCopy()
                    val rounds = if (before?.id == id) before.rounds + marked.lines() else setOf(marked.lines().first())
                    keep(id, rounds) && mark.delete()
                }
            }
        }
    }.onFailure { Log.w(TAG, "waiting alerts not sorted yet", it) }.getOrDefault(false)

    private fun keep(id: String, rounds: Set<String>): Boolean = write(copy, (listOf(id) + rounds).joinToString("\n"))

    private fun write(file: File, text: String): Boolean = runCatching {
        val next = File(dir, file.name + ".new")
        FileOutputStream(next).use { out ->
            out.write(text.toByteArray())
            out.fd.sync()
        }
        Files.move(next.toPath(), file.toPath(), StandardCopyOption.REPLACE_EXISTING, StandardCopyOption.ATOMIC_MOVE)
        file.readText() == text
    }.getOrDefault(false)

    companion object {
        private const val TAG = "AlertPairing"
        internal const val COPY = "alert_pairing"
        internal const val MARK = "alert_pairing_owed"
        private const val PREFIX = "alert_pairing_of:"

        /** Queued without a mark and without a second copy, as every job of an earlier version. */
        internal const val UNKNOWN_BEFORE = PREFIX + "unknown:before"

        /** Queued with the mark; its round follows. */
        internal const val UNKNOWN_IN = PREFIX + "unknown:in:"
        internal const val UNKNOWN_UNREAD = PREFIX + "unknown:unread"

        /** The round before the first mark. */
        private const val FIRST = "first"

        /** begin() and settle() come from different instances, but from one process. */
        private val LOCK = Any()

        /** From the mark to the end of saving. */
        @Volatile private var pairingUnderWay = false

        /** The tag of ours among all [tags] of a job, for a job that goes on for it. */
        fun tagOf(tags: Set<String>): String? = tags.firstOrNull { it.startsWith(PREFIX) }

        /** Before a job sends, each time. A missing mark alone says nothing: the round has to be one of this pairing. */
        internal fun stepFor(tags: Set<String>, originDeviceId: String?, now: Now): Step {
            val tag = tagOf(tags)
            // The gate after this one compares the device id.
            if (!originDeviceId.isNullOrBlank()) return Step.GO_ON
            if (tag == UNKNOWN_UNREAD || now.owed != Owed.NO) return Step.WAIT
            val round = if (tag == null || tag == UNKNOWN_BEFORE) FIRST else tag.removePrefix(UNKNOWN_IN)
            return if (round in (now.rounds ?: setOf(FIRST))) Step.GO_ON else Step.DISCARD
        }

        fun of(context: Context): AlertPairing = AlertPairing(context.applicationContext.filesDir)
    }
}
