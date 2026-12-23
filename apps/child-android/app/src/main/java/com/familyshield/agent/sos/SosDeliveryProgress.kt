package com.familyshield.agent.sos

import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update

internal class SosDeliveryProgress {
    enum class Status {
        SENDING, QUEUED, DELIVERED,

        /** Given up after 24 hours in which the phone never had internet. */
        EXPIRED,

        /** Not sent for any other reason. Whether OSRA has it all the same is not known. */
        FAILED;

        val notSent: Boolean get() = this == EXPIRED || this == FAILED
    }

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

    fun failed(status: Status = Status.FAILED) {
        current.update { if (it == Status.DELIVERED) it else status }
    }

    fun retry(): Boolean = current.compareAndSet(Status.FAILED, Status.SENDING)
}
