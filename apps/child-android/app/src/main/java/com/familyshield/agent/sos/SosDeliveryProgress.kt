package com.familyshield.agent.sos

import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update

internal class SosDeliveryProgress {
    enum class Status { SENDING, QUEUED, DELIVERED, FAILED }

    private val current = MutableStateFlow(Status.SENDING)
    val status = current.asStateFlow()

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

    /** The countdown runs, or the server has not confirmed the alert yet. A failed or queued alert is still pending. */
    fun isPending(state: SosStateMachine.State): Boolean = when (state) {
        SosStateMachine.State.Idle, SosStateMachine.State.Cancelled -> false
        is SosStateMachine.State.Counting -> true
        SosStateMachine.State.Fired -> current.value != Status.DELIVERED
    }
}
