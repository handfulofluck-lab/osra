package com.familyshield.agent.vpn

import android.content.Context
import androidx.work.BackoffPolicy
import androidx.work.CoroutineWorker
import androidx.work.Data
import androidx.work.ExistingWorkPolicy
import androidx.work.OneTimeWorkRequestBuilder
import androidx.work.WorkManager
import androidx.work.WorkerParameters
import androidx.work.workDataOf
import com.familyshield.agent.data.AgentSettings
import com.familyshield.agent.data.RowOwner
import com.familyshield.agent.data.WaitingClock
import com.familyshield.agent.data.WaitingGate
import com.familyshield.agent.data.pairingMark
import com.familyshield.agent.di.WorkerEntryPoint
import com.familyshield.agent.network.ApiService
import com.familyshield.agent.network.dto.AlertDto
import com.familyshield.agent.setup.ScanScopeDecision
import com.familyshield.agent.telemetry.CapturedAt
import dagger.hilt.android.EntryPointAccessors
import java.util.concurrent.TimeUnit
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.TimeoutCancellationException
import kotlinx.coroutines.withTimeout
import retrofit2.HttpException

/** Sends one [HelplineVisit] and decides whether it still waits afterwards. */
internal class HelplineAlertDelivery(
    private val api: ApiService,
    private val settings: AgentSettings,
    private val clock: () -> CapturedAt,
    private val gate: WaitingGate,
    private val timeoutMs: Long = CapturedAt.SEND_TIMEOUT_MS,
) {
    enum class Outcome { SETTLED, LATER }

    suspend fun deliver(visit: HelplineVisit): Outcome {
        if (gate.ended()) return Outcome.SETTLED
        when (val pairing = settings.resolveScanScopeDecision()) {
            is ScanScopeDecision.Value -> if (pairing.scope != visit.owner.scope) return Outcome.SETTLED
            ScanScopeDecision.Unpaired -> return Outcome.SETTLED
            else -> return Outcome.LATER
        }
        if (!settings.isSignAndUploadAllowed()) return Outcome.LATER
        if (!gate.isYoung(visit.readAt)) return Outcome.SETTLED
        if (gate.paused()) return Outcome.LATER
        return try {
            withTimeout(timeoutMs) { api.postInternalAlert(alert(visit), visit.owner.planVersion) }
            Outcome.SETTLED
        } catch (e: TimeoutCancellationException) {
            Outcome.LATER
        } catch (e: CancellationException) {
            throw e // NOTE: never swallow coroutine cancellation
        } catch (e: HttpException) {
            // Signing in, a pause (428), a slow or a busy server say nothing about the alert. Every other 4xx is the server's last word.
            if (e.code() in 400..499 && e.code() !in setOf(401, 408, 428, 429)) Outcome.SETTLED else Outcome.LATER
        } catch (e: Exception) {
            Outcome.LATER
        }
    }

    private suspend fun alert(visit: HelplineVisit) = AlertDto(
        childId = settings.childId(),
        deviceId = settings.deviceId(),
        severity = "warning",
        category = "helpline_visit",
        title = "Connection to a help or crisis service",
        // Not "visited": this is a name lookup, before any page opens.
        body = "This device tried to connect to a help or crisis service. This can happen in " +
            "the background, even if nobody opened the page. This service always stays open.",
        metadata = mapOf("serviceId" to visit.serviceId),
        dedupeKey = HelplinePolicy.dedupeKey(visit.serviceId, visit.utcDay),
        consentPeriod = visit.owner.consentPeriod,
        // Measured again for every try.
        capturedAgoMs = visit.at.agoMs(clock()),
    )
}

/** No network constraint (#1658): a try without a network fails and the next one comes a minute later each time. */
class HelplineAlertWorker(context: Context, params: WorkerParameters) : CoroutineWorker(context, params) {
    override suspend fun doWork(): Result {
        val visit = read(inputData) ?: return Result.success()
        val entry = EntryPointAccessors.fromApplication(applicationContext, WorkerEntryPoint::class.java)
        val outcome = HelplineAlertDelivery(
            entry.apiService(), entry.agentSettings(), { CapturedAt.now(applicationContext) },
            WaitingGate(WaitingClock.get(applicationContext), entry.consentState()),
        ).deliver(visit)
        return if (outcome == HelplineAlertDelivery.Outcome.LATER) Result.retry() else Result.success()
    }

    internal companion object {
        fun enqueue(context: Context, visit: HelplineVisit) {
            WorkManager.getInstance(context).enqueueUniqueWork(
                // One per service, day and period. The mark keeps the IDs out of the name.
                "${HelplinePolicy.dedupeKey(visit.serviceId, visit.utcDay)}:${pairingMark("${visit.owner.scope} ${visit.owner.consentPeriod}")}",
                ExistingWorkPolicy.KEEP,
                OneTimeWorkRequestBuilder<HelplineAlertWorker>()
                    .setInputData(write(visit))
                    .addTag(TAG)
                    .setBackoffCriteria(BackoffPolicy.LINEAR, 1, TimeUnit.MINUTES)
                    .build(),
            )
        }

        fun cancelAll(context: Context) {
            WorkManager.getInstance(context).cancelAllWorkByTag(TAG)
        }

        private const val TAG = "helpline_alert"

        fun write(visit: HelplineVisit): Data = workDataOf(
            "serviceId" to visit.serviceId,
            "utcDay" to visit.utcDay,
            "scope" to visit.owner.scope,
            "consentPeriod" to visit.owner.consentPeriod,
            "planVersion" to visit.owner.planVersion,
            "elapsedMs" to visit.at.elapsedMs,
            "bootCount" to visit.at.bootCount,
            "readAt" to visit.readAt,
        )

        fun read(data: Data): HelplineVisit? {
            return HelplineVisit(
                serviceId = data.getString("serviceId") ?: return null,
                utcDay = data.getString("utcDay") ?: return null,
                owner = RowOwner(data.getString("scope") ?: return null, data.getString("consentPeriod"), data.keyValueMap["planVersion"] as? Int),
                at = CapturedAt(data.getLong("elapsedMs", 0), data.keyValueMap["bootCount"] as? Int),
                readAt = data.getLong("readAt", 0),
            )
        }
    }
}
