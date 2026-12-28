package com.familyshield.agent.commands

import android.content.Context
import android.os.SystemClock
import android.util.Log
import com.familyshield.agent.enforcement.PinOpenStore
import com.familyshield.agent.enforcement.PinOpenTime
import com.familyshield.agent.network.ApiService
import com.familyshield.agent.network.dto.PinRelockDto
import com.familyshield.agent.network.dto.PinUnlockDto
import com.familyshield.agent.telemetry.BootClock
import dagger.hilt.android.qualifiers.ApplicationContext
import javax.inject.Inject
import javax.inject.Singleton
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock

/**
 * osra#2024 and osra#2248: tells the server that the parent PIN opened this phone, and later that it locked itself again.
 * Sent before every request for commands, oldest first.
 */
@Singleton
class PinReports @Inject constructor(
    @ApplicationContext private val context: Context,
    private val api: ApiService,
) {
    private val sending = Mutex()

    /** Stops at the first report that has to wait, because the server drops an end whose beginning it doesn't know. */
    suspend fun flush(deviceId: String) = sending.withLock {
        for (report in PinOpenStore.reports(context)) {
            val status = try {
                send(deviceId, report)
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                Log.i(TAG, "a PIN report waits: ${e.javaClass.simpleName}")
                return@withLock
            }
            if (!isSettled(status)) return@withLock
            PinOpenStore.remove(context, report)
        }
    }

    /**
     * Until the server knows of the PIN, a Lock in its queue may be older than the PIN. It stays unanswered, and the
     * server offers it again if it is newer.
     */
    fun holds(type: String): Boolean = type in CLOSING && PinOpenStore.reports(context).any { it.isUnlock }

    private suspend fun send(deviceId: String, report: PinOpenStore.Report): Int {
        val waitedMs = PinOpenTime.passedMs(
            report.atElapsedMs, report.bootCount, SystemClock.elapsedRealtime(), BootClock.bootCountNow(context),
        )
        val locked = report.locked
        val answer = if (locked == null) {
            api.postPinUnlock(deviceId, PinUnlockDto(report.id, waitedMs, report.openMinutes))
        } else {
            api.postPinRelock(deviceId, PinRelockDto(report.id, waitedMs, locked))
        }
        return answer.code()
    }

    internal companion object {
        private const val TAG = "PinReports"

        /** The commands that the PIN ends (`ENDS` in the server's `deviceCommands.ts`). */
        private val CLOSING = setOf("lock", "pause", "pause_internet")

        /** Neither stored nor refused for good. 428 is a pause of the protection, and it ends. */
        private val KEPT = setOf(401, 403, 408, 428, 429)

        /** Stored, or refused for good: a report that the server never takes must not keep every Lock away. */
        fun isSettled(status: Int): Boolean = status in 200..299 || (status in 400..499 && status !in KEPT)
    }
}
