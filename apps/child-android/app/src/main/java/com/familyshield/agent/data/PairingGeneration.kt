package com.familyshield.agent.data

import java.util.UUID
import java.util.concurrent.CopyOnWriteArrayList
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock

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

    companion object {
        /** Held while a pairing is saved or cleared, and while an answer from the server takes effect. Not reentrant. */
        val changes = Mutex()
    }
}

/**
 * Runs [block] only while the pairing is still the one a request was [asked] with, and holds the next pairing back until
 * it has run. Null means that the phone was paired again or unpaired in the meantime: the answer belongs to the earlier
 * pairing and must change nothing. Read [asked] before the request, with [AgentSettings.pairingGenerationSync].
 */
internal suspend inline fun <T : Any> AgentSettings.whilePairedAs(asked: String?, block: () -> T): T? =
    PairingGeneration.changes.withLock { if (pairingGenerationSync() == asked) block() else null }
