package com.familyshield.agent.security

import android.content.Context
import android.content.SharedPreferences
import android.util.Log
import androidx.work.BackoffPolicy
import androidx.work.CoroutineWorker
import androidx.work.ExistingWorkPolicy
import androidx.work.OneTimeWorkRequestBuilder
import androidx.work.WorkManager
import androidx.work.WorkerParameters
import com.familyshield.agent.di.WorkerEntryPoint
import com.familyshield.agent.network.dto.AlertDto
import com.familyshield.agent.setup.PairingDecision
import com.familyshield.agent.setup.PairingLifecycleState
import dagger.hilt.android.EntryPointAccessors
import java.util.UUID
import java.util.concurrent.TimeUnit

/**
 * Tells the parents when the first parent PIN is set after the pairing.
 *
 * Not sent when it is set in the same visit as the pairing: the parent who paired is still there. In doubt the parents
 * are told.
 *
 * The note is on disk before the PIN is saved. It holds no PIN and nothing about it. The server writes the words the
 * parents read.
 */
object ParentPinSetReport {
    const val TYPE_PARENT_PIN_SET = "parent_pin_set"

    enum class Step { SEND, WAIT, DROP }

    internal data class Note(val deviceId: String, val id: String)

    /** Before the PIN is saved. Null when the note cannot be written: then the PIN is not saved either. */
    internal fun prepare(context: Context, deviceId: String?): Note? {
        val device = deviceId?.trim().orEmpty()
        if (device.isEmpty()) return null
        return Note(device, UUID.randomUUID().toString()).takeIf { write(context, it) }
    }

    private fun write(context: Context, note: Note): Boolean =
        prefs(context).edit().putString(KEY_DEVICE, note.deviceId).putString(KEY_ID, note.id).commit()

    /** The PIN could not be saved, or the alert is with the server. */
    fun discard(context: Context) {
        prefs(context).edit().clear().commit()
    }

    internal fun note(context: Context): Note? {
        val device = prefs(context).getString(KEY_DEVICE, null) ?: return null
        val id = prefs(context).getString(KEY_ID, null) ?: return null
        return Note(device, id)
    }

    /** What to do with [note] now. A phone that is only unreadable for a moment keeps it. */
    internal fun step(note: Note, decision: PairingDecision, deviceId: String?, pin: ParentPinStatus): Step = when {
        decision.state == PairingLifecycleState.UNPAIRED -> Step.DROP
        deviceId != null && deviceId != note.deviceId -> Step.DROP
        pin == ParentPinStatus.CONFIRMED_ABSENT -> Step.DROP // the app was closed before the PIN was saved
        deviceId == null || !decision.canSignAndUpload || pin != ParentPinStatus.SET -> Step.WAIT
        else -> Step.SEND
    }

    internal fun alert(childId: String, note: Note): AlertDto = AlertDto(
        childId = childId,
        deviceId = note.deviceId,
        severity = "warning",
        category = "tamper",
        title = "A parent PIN was set",
        body = "A parent PIN was set in OSRA Kids. If no parent did this, change the PIN.",
        metadata = mapOf("type" to TYPE_PARENT_PIN_SET),
        dedupeKey = "${note.deviceId}|$TYPE_PARENT_PIN_SET|${note.id}",
    )

    /** The PIN is saved. */
    internal fun saved(context: Context, note: Note) {
        keep(context, note)
        enqueue(context)
    }

    /**
     * A try that ran in between may have dropped [note], because the PIN wasn't there yet, or has sent it already. Which of
     * the two is not known here, so the same note goes back: the server counts one ID once.
     */
    internal fun keep(context: Context, note: Note) {
        if (note(context) == null) write(context, note)
    }

    /** Also at every start of the app: sends what is still waiting. */
    fun enqueue(context: Context) {
        val app = context.applicationContext
        if (note(app) == null) return
        // No network condition: with OSRA's own VPN up Android can hold such work back for hours (#1658).
        val request = OneTimeWorkRequestBuilder<ParentPinSetWorker>()
            .setBackoffCriteria(BackoffPolicy.LINEAR, 60, TimeUnit.SECONDS)
            .build()
        WorkManager.getInstance(app).enqueueUniqueWork(UNIQUE_WORK_NAME, ExistingWorkPolicy.KEEP, request)
    }

    /** One try. False when it has to be repeated. */
    internal suspend fun deliver(
        context: Context,
        decide: suspend (Note) -> Step,
        childId: suspend () -> String?,
        post: suspend (AlertDto) -> Unit,
    ): Boolean {
        val note = note(context) ?: return true
        when (decide(note)) {
            Step.WAIT -> return false
            Step.DROP -> Unit
            Step.SEND -> try {
                post(alert(childId() ?: return false, note))
            } catch (err: retrofit2.HttpException) {
                // Refused for good only when the server says that the report itself is wrong.
                if (err.code() != 400 && err.code() != 422) return false
                Log.w(TAG, "parent PIN report refused (${err.code()})")
            } catch (err: java.io.IOException) {
                return false
            }
        }
        if (note(context) == note) discard(context)
        return true
    }

    private fun prefs(context: Context): SharedPreferences =
        context.applicationContext.getSharedPreferences("osra_parent_pin_report_v1", Context.MODE_PRIVATE)

    private const val TAG = "FSParentPinSet"
    private const val KEY_DEVICE = "device"
    private const val KEY_ID = "id"
    internal const val UNIQUE_WORK_NAME = "parent_pin_set"
}

class ParentPinSetWorker(context: Context, params: WorkerParameters) : CoroutineWorker(context, params) {
    override suspend fun doWork(): Result {
        val entry = EntryPointAccessors.fromApplication(applicationContext, WorkerEntryPoint::class.java)
        val settings = entry.agentSettings()
        val done = try {
            ParentPinSetReport.deliver(
                applicationContext,
                decide = {
                    val decision = settings.classifyPairingState()
                    val device = settings.deviceId()
                    ParentPinSetReport.step(it, decision, device, entry.parentPinStore().resolveStatus(device))
                },
                childId = settings::childId,
                post = { entry.apiService().postInternalAlert(it) },
            )
        } catch (err: kotlinx.coroutines.CancellationException) {
            throw err
        } catch (err: Exception) {
            false
        }
        return if (done) Result.success() else Result.retry()
    }
}
