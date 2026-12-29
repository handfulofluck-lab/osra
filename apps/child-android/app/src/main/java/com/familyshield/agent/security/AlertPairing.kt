package com.familyshield.agent.security

import android.content.Context
import android.util.Log
import androidx.work.WorkManager
import java.io.File
import java.io.FileOutputStream
import java.nio.file.Files
import java.nio.file.StandardCopyOption
import java.util.UUID
import java.util.concurrent.TimeUnit
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.NonCancellable
import kotlinx.coroutines.withContext

/**
 * Which pairing a waiting alert belongs to. The device id is the sign a job carries.
 *
 * Two small files, apart from the settings: a second copy of the device id, and a mark that a pairing is new.
 */
internal class AlertPairing(private val dir: File, private val jobs: Jobs) {

    /** The jobs of [TamperAlertWorker] only. */
    interface Jobs {
        suspend fun waiting(): List<Job>
        suspend fun cancel(ids: List<UUID>)
    }

    class Job(val id: UUID, val tags: Set<String>)

    /** Whether the mark is there. */
    enum class Owed { NO, YES, UNREAD }

    /** What a new job is given. */
    class Origin(val deviceId: String?, val tag: String)

    enum class Step { GO_ON, WAIT }

    private val copy = File(dir, COPY)
    private val mark = File(dir, MARK)

    fun owed(): Owed {
        val names = runCatching { dir.list() }.getOrNull() ?: return Owed.UNREAD
        return if (MARK in names) Owed.YES else Owed.NO
    }

    private fun secondCopy(): String? =
        if (owed() == Owed.NO) runCatching { copy.readText().trim() }.getOrNull()?.takeIf { it.isNotBlank() } else null

    fun originOf(fromSettings: String?): Origin {
        val id = fromSettings?.takeIf { it.isNotBlank() } ?: secondCopy()
        if (id != null) return Origin(id, PAIRING + id)
        val tag = when (owed()) {
            Owed.NO -> UNKNOWN_BEFORE
            Owed.YES -> runCatching { mark.readText() }.getOrNull()?.let { UNKNOWN_IN + it } ?: UNKNOWN_UNREAD
            Owed.UNREAD -> UNKNOWN_UNREAD
        }
        return Origin(null, tag)
    }

    /** Before a new pairing. False = the pairing may not begin. */
    fun begin(): Boolean = synchronized(LOCK) { write(mark, UUID.randomUUID().toString()) }

    /** The mark can't be written, and nothing was sent. */
    class CannotNote : Exception()

    /**
     * Asks for a new pairing and saves it, both in [pair], which says whether it was saved. The mark is written first, and
     * taken back if nothing was saved.
     */
    suspend fun during(present: suspend () -> String?, pair: suspend () -> Boolean): Boolean {
        pairingUnderWay = true
        var saved = false
        try {
            if (!withContext(Dispatchers.IO) { begin() }) throw CannotNote()
            saved = pair()
            return saved
        } finally {
            pairingUnderWay = false
            if (!saved) withContext(NonCancellable + Dispatchers.IO) { settle(present) }
        }
    }

    /** The pairing is gone, and its id with it. */
    fun forgetCopy() {
        copy.delete()
    }

    /**
     * Compares the waiting jobs with the pairing that is stored, and keeps the second copy up to date. True when nothing is
     * left to do. [present] is read fresh from the settings and may throw.
     */
    suspend fun settle(present: suspend () -> String?): Boolean = runCatching {
        when (owed()) {
            Owed.UNREAD -> false
            Owed.NO -> {
                val id = present()?.takeIf { it.isNotBlank() }
                if (id != null && secondCopy() != id) {
                    synchronized(LOCK) { if (owed() == Owed.NO) write(copy, id) }
                }
                true
            }
            Owed.YES -> {
                // Read before the id, and compared again at the end.
                val round = mark.readText()
                val id = present()?.takeIf { it.isNotBlank() }
                if (id == null || runCatching { copy.readText() }.getOrNull() == id) {
                    return@runCatching synchronized(LOCK) { !(id == null && pairingUnderWay) && mark.readText() == round && mark.delete() }
                }
                val earlier = jobs.waiting().filterNot { mayStay(it.tags, id, round) }
                if (mark.readText() != round) return@runCatching false
                if (earlier.isNotEmpty()) jobs.cancel(earlier.map { it.id })
                synchronized(LOCK) { mark.readText() == round && write(copy, id) && mark.delete() }
            }
        }
    }.onFailure { Log.w(TAG, "waiting alerts not sorted yet", it) }.getOrDefault(false)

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
        internal const val PAIRING = PREFIX + "id:"

        /** Queued without the mark. */
        internal const val UNKNOWN_BEFORE = PREFIX + "unknown:before"

        /** Queued with the mark; its text follows. */
        internal const val UNKNOWN_IN = PREFIX + "unknown:in:"
        internal const val UNKNOWN_UNREAD = PREFIX + "unknown:unread"
        private const val WAIT_SECONDS = 10L

        /** begin() and settle() come from different instances, but from one process. */
        private val LOCK = Any()

        /** From the mark to the end of saving. */
        @Volatile private var pairingUnderWay = false

        /** The tag of ours among all [tags] of a job, for a job that goes on for it. */
        fun tagOf(tags: Set<String>): String? = tags.firstOrNull { it.startsWith(PREFIX) }

        /** Whether a job belongs to the pairing [present] that began with the mark [round]. */
        internal fun mayStay(tags: Set<String>, present: String, round: String): Boolean =
            tagOf(tags) in setOf(PAIRING + present, UNKNOWN_IN + round, UNKNOWN_UNREAD)

        /** Before a job sends. The gate after this one compares the device id. */
        internal fun stepFor(tags: Set<String>, originDeviceId: String?, owed: Owed): Step = when {
            tagOf(tags) == UNKNOWN_UNREAD -> Step.WAIT
            !originDeviceId.isNullOrBlank() || owed == Owed.NO -> Step.GO_ON
            else -> Step.WAIT
        }

        fun of(context: Context): AlertPairing = AlertPairing(context.applicationContext.filesDir, WaitingJobs(context.applicationContext))
    }

    private class WaitingJobs(private val context: Context) : Jobs {
        /** WorkManager gives every job the name of its worker as a tag. */
        override suspend fun waiting(): List<Job> = withContext(Dispatchers.IO) {
            WorkManager.getInstance(context).getWorkInfosByTag(TamperAlertWorker::class.java.name)
                .get(WAIT_SECONDS, TimeUnit.SECONDS)
                .filterNot { it.state.isFinished }
                .map { Job(it.id, it.tags) }
        }

        override suspend fun cancel(ids: List<UUID>) = withContext(Dispatchers.IO) {
            ids.forEach { WorkManager.getInstance(context).cancelWorkById(it).result.get(WAIT_SECONDS, TimeUnit.SECONDS) }
        }
    }
}
