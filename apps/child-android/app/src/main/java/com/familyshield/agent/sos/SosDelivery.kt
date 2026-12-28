package com.familyshield.agent.sos

import android.util.Log
import com.familyshield.agent.data.AgentSettings
import com.familyshield.agent.network.dto.AlertDto
import com.familyshield.agent.setup.PairingDecision
import com.familyshield.agent.setup.PairingLifecycleState
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.delay

/** What the pairing on this phone means for one SOS. The page and the queue ask the same question. */
internal enum class SosPairingStep {
    /** The pairing is intact and the SOS belongs to it. */
    SEND,

    /** The storage cannot be read at the moment: keep the SOS queued and send nothing. */
    HOLD,

    /** The phone has to be connected again: it cannot send now, and what is queued stays for the same pairing. */
    RECONNECT,

    /** The phone belongs to another pairing or to none: the SOS ends. */
    STOP,
}

internal object SosPairingPolicy {
    fun step(decision: PairingDecision, sameDeviceAndChild: Boolean): SosPairingStep = when {
        !sameDeviceAndChild -> SosPairingStep.STOP
        decision.canSignAndUpload -> SosPairingStep.SEND
        decision.state == PairingLifecycleState.TEMPORARILY_UNAVAILABLE -> SosPairingStep.HOLD
        decision.state == PairingLifecycleState.UNPAIRED -> SosPairingStep.STOP
        else -> SosPairingStep.RECONNECT
    }

    suspend fun step(settings: AgentSettings, deviceId: String?, childId: String?): SosPairingStep {
        if (deviceId.isNullOrBlank() || childId.isNullOrBlank()) return SosPairingStep.STOP
        val decision = settings.classifyPairingState()
        val same = try {
            deviceId == settings.deviceId() && childId == settings.childId()
        } catch (err: CancellationException) {
            throw err
        } catch (_: Exception) {
            return SosPairingStep.HOLD // Unreadable settings do not say that the pairing is gone.
        }
        return step(decision, same)
    }
}

/** The fast tries of one SOS from the page. The queue ([SosRetryWorker]) has it before the first of them. */
internal class SosDelivery(
    private val pairing: suspend (AlertDto) -> SosPairingStep,
    private val post: suspend (AlertDto) -> Unit,
    private val enqueue: suspend (AlertDto, Long, SosDeliveryProgress) -> Boolean,
    private val finish: (AlertDto, delivered: Boolean) -> Unit,
    private val wait: suspend (Long) -> Unit = { delay(it) },
    private val armSecondWake: (String) -> Unit = SosReconnect::armSecondWake,
) {
    suspend fun deliver(alert: AlertDto, sentAtMs: Long, delivery: SosDeliveryProgress) {
        when (pairing(alert)) {
            SosPairingStep.SEND, SosPairingStep.HOLD -> Unit
            SosPairingStep.RECONNECT -> return delivery.failed()
            SosPairingStep.STOP -> return stop(alert, delivery)
        }
        // #1507: persist the SOS before the first try. A multi-minute outage (3 Dec failover: ~5 min of 503s)
        // outlasts the fast tries below, and the app can be closed mid-send; the WorkManager queue keeps
        // posting this same AlertDto until the server has it, and is cancelled when a fast try succeeds.
        alert.dedupeKey?.let(armSecondWake)
        var queued = enqueue(alert, sentAtMs, delivery)
        var attempt = 0
        while (true) {
            when (pairing(alert)) {
                SosPairingStep.SEND -> Unit
                SosPairingStep.HOLD -> {
                    // The queue has its own copy of the SOS and sends it once the storage can be read again.
                    if (!queued) queued = enqueue(alert, sentAtMs, delivery)
                    if (!queued) delivery.failed()
                    Log.i(TAG, "sos send handoff=queue storage=unreadable queued=$queued")
                    return
                }
                SosPairingStep.RECONNECT -> return delivery.failed()
                SosPairingStep.STOP -> return stop(alert, delivery)
            }
            try {
                post(alert)
                Log.i(TAG, SosSendLogger.successLine())
                delivery.delivered()
                finish(alert, true)
                return
            } catch (err: CancellationException) {
                throw err
            } catch (err: Exception) {
                val retryable = when (err) {
                    is retrofit2.HttpException -> SosDeliveryPolicy.isRetryableStatus(err.code())
                    is java.io.IOException -> true
                    else -> false
                }
                val waitMs = SosDeliveryPolicy.retryDelayMs(attempt)
                if (!retryable || waitMs == null) {
                    // #1507: the queued worker takes over from here (it retries 401/403/408/429/5xx and stops only on a validation 4xx).
                    Log.w(TAG, SosSendLogger.failureLine(err))
                    // #1507 (Codex review): the queue must be confirmed before the activity lets go.
                    if (!queued) queued = enqueue(alert, sentAtMs, delivery)
                    if (!queued) delivery.failed()
                    Log.i(TAG, "sos send handoff=queue queued=$queued")
                    return
                }
                attempt += 1
                Log.w(
                    TAG,
                    "SOS delivery retry $attempt/${SosDeliveryPolicy.MAX_ATTEMPTS} in $waitMs ms " +
                        "(${err.javaClass.simpleName})",
                )
                wait(waitMs)
            }
        }
    }

    /** Ends the queue as not delivered, so the page never says "sent" for an SOS that was only cancelled. */
    private fun stop(alert: AlertDto, delivery: SosDeliveryProgress) {
        finish(alert, false)
        delivery.failed()
    }

    private companion object {
        const val TAG = "SosActivity"
    }
}
