package com.familyshield.agent.sos

import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update

internal class SosDeliveryProgress {
    enum class Status { SENDING, QUEUED, DELIVERED, FAILED }

    private val current = MutableStateFlow(Status.SENDING)
    val status = current.asStateFlow()

    /**
     * True while quick tries run: right after the press, after "Try again" and when a network is back. Only when they
     * are over can the phone say that OSRA does not answer.
     */
    private val trying = MutableStateFlow(true)
    val quickTries = trying.asStateFlow()

    fun quickTriesStart() {
        trying.value = true
    }

    fun quickTriesOver() {
        trying.value = false
    }

    fun queued() {
        current.compareAndSet(Status.SENDING, Status.QUEUED)
    }

    fun delivered() {
        current.value = Status.DELIVERED
    }

    fun failed() {
        current.update { if (it == Status.DELIVERED) it else Status.FAILED }
    }

    fun retry(): Boolean = current.compareAndSet(Status.FAILED, Status.SENDING)
}
