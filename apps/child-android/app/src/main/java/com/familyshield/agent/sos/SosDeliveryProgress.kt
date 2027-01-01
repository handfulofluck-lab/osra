package com.familyshield.agent.sos

import android.os.SystemClock
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update

internal class SosDeliveryProgress(
    private val clock: () -> Long = { SystemClock.elapsedRealtime() },
    private val onDelivered: () -> Unit = {},
) {
    enum class Status { SENDING, QUEUED, DELIVERED, FAILED }

    private val current = MutableStateFlow(Status.SENDING)
    val status = current.asStateFlow()

    @Volatile
    var deliveredAtElapsedMs: Long? = null
        private set

    fun queued() {
        current.compareAndSet(Status.SENDING, Status.QUEUED)
    }

    fun delivered() {
        if (deliveredAtElapsedMs == null) {
            deliveredAtElapsedMs = clock()
        }
        current.value = Status.DELIVERED
        onDelivered()
    }

    fun failed() {
        current.update { if (it == Status.DELIVERED) it else Status.FAILED }
    }

    fun retry(): Boolean = current.compareAndSet(Status.FAILED, Status.SENDING)
}
