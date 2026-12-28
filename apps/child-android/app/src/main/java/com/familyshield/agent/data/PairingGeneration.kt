package com.familyshield.agent.data

import java.util.UUID
import java.util.concurrent.CopyOnWriteArrayList

internal class PairingGeneration {
    @Volatile private var value: String = UUID.randomUUID().toString()
    private val listeners = CopyOnWriteArrayList<() -> Unit>()

    fun current(): String = value

    fun addListener(listener: () -> Unit) {
        listeners += listener
    }

    @Synchronized
    fun advance() {
        value = UUID.randomUUID().toString()
        listeners.forEach { listener -> runCatching { listener() } }
    }
}
