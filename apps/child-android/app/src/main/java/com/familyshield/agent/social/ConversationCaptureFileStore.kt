package com.familyshield.agent.social

import android.content.Context
import java.io.DataInputStream
import java.io.DataOutputStream
import java.io.EOFException
import java.io.File
import java.io.FileInputStream
import java.io.FileOutputStream
import java.io.IOException

internal class ConversationCaptureFileStore(
    private val file: File,
    private val clock: () -> Long = System::currentTimeMillis,
) : ConversationCaptureStateStore {
    constructor(context: Context) : this(File(context.filesDir, "visible-capture-v1.bin"))

    private val lock = Any()
    private val temporary: File get() = File(file.parentFile, "${file.name}.tmp")
    private val tombstoneFile: File get() = File(file.parentFile, "${file.name}.invalid")
    private val tombstoneTemporary: File get() = File(file.parentFile, "${file.name}.invalid.tmp")

    override fun load(): List<CaptureConversationState> = synchronized(lock) {
        val invalidations = readTombstones()
        if (invalidations.contains(null)) return@synchronized emptyList()
        if (!file.isFile) return@synchronized emptyList()
        val states = FileInputStream(file).use { input ->
            DataInputStream(input).use { data ->
                if (data.readInt() != VERSION) throw IOException("Unsupported capture-state version")
                val count = data.readCount(ConversationCaptureRetention.MAX_CONVERSATIONS)
                val result = List(count) { data.readState() }
                if (data.read() != -1) throw IOException("Trailing capture-state data")
                result
            }
        }
        val retained = states.filterNot { state ->
            state.key.split('\u0000').getOrNull(1) in invalidations
        }
        ConversationCaptureRetention.prune(retained, clock())
    }

    override fun save(states: List<CaptureConversationState>) = synchronized(lock) {
        val retained = ConversationCaptureRetention.prune(states, clock())
        file.parentFile?.let { if (!it.isDirectory && !it.mkdirs() && !it.isDirectory) throw IOException("Cannot create capture-state directory") }
        try {
            FileOutputStream(temporary, false).use { output ->
                DataOutputStream(output).use { data ->
                    data.writeInt(VERSION)
                    data.writeInt(retained.size)
                    for (state in retained) data.writeState(state)
                }
            }
            if (!temporary.renameTo(file)) {
                if (file.exists() && !file.delete()) throw IOException("Cannot replace capture state")
                if (!temporary.renameTo(file)) throw IOException("Cannot commit capture state")
            }
            deleteTombstones()
        } catch (error: Throwable) {
            temporary.delete()
            throw error
        }
    }

    override fun clear() = synchronized(lock) {
        writeTombstones(setOf(null))
        if (file.exists() && !file.delete()) throw IOException("Cannot clear capture state")
        if (temporary.exists() && !temporary.delete()) throw IOException("Cannot clear temporary capture state")
    }

    override fun invalidate(appKey: String) = synchronized(lock) {
        writeTombstones(readTombstones() + appKey)
    }

    private fun writeTombstones(scopes: Set<String?>) {
        file.parentFile?.let { if (!it.isDirectory && !it.mkdirs() && !it.isDirectory) throw IOException("Cannot create capture-state directory") }
        try {
            FileOutputStream(tombstoneTemporary, false).use { output ->
                DataOutputStream(output).use { data ->
                    data.writeInt(TOMBSTONE_VERSION)
                    data.writeInt(scopes.size)
                    for (scope in scopes) {
                        data.writeBoolean(scope == null)
                        if (scope != null) data.writeString(scope)
                    }
                }
            }
            if (!tombstoneTemporary.renameTo(tombstoneFile)) {
                if (tombstoneFile.exists() && !tombstoneFile.delete()) throw IOException("Cannot replace capture tombstones")
                if (!tombstoneTemporary.renameTo(tombstoneFile)) throw IOException("Cannot commit capture tombstones")
            }
        } catch (error: Throwable) {
            tombstoneTemporary.delete()
            throw error
        }
    }

    private fun readTombstones(): Set<String?> {
        if (!tombstoneFile.isFile) return emptySet()
        return FileInputStream(tombstoneFile).use { input ->
            DataInputStream(input).use { data ->
                if (data.readInt() != TOMBSTONE_VERSION) throw IOException("Unsupported capture-tombstone version")
                val count = data.readCount(ConversationCaptureRetention.MAX_CONVERSATIONS + 1)
                val scopes = LinkedHashSet<String?>()
                repeat(count) {
                    if (data.readBoolean()) scopes += null else scopes += data.readString()
                }
                if (data.read() != -1) throw IOException("Trailing capture-tombstone data")
                scopes
            }
        }
    }

    private fun deleteTombstones() {
        if (tombstoneFile.exists() && !tombstoneFile.delete()) throw IOException("Cannot clear capture tombstones")
        if (tombstoneTemporary.exists() && !tombstoneTemporary.delete()) throw IOException("Cannot clear temporary capture tombstones")
    }

    private fun DataOutputStream.writeState(state: CaptureConversationState) {
        writeString(state.key)
        writeLong(state.nextOccurrenceId)
        writeLong(state.touchedAtMs)
        writeInt(state.tailItemCount ?: NULL_TAIL_COUNT)
        writeStrings(state.signatures.toList())
        writeStrings(state.lastVisible)
        writeInt(state.history.size)
        for (entry in state.history) {
            writeBoolean(entry == null)
            if (entry != null) writeString(entry)
        }
    }

    private fun DataInputStream.readState(): CaptureConversationState {
        val key = readString()
        val nextId = readLong()
        val touched = readLong()
        val tail = readInt()
        if (nextId < 1L || touched < 0L || (tail != NULL_TAIL_COUNT && tail < 0)) throw IOException("Invalid capture-state scalar")
        val signatures = LinkedHashSet(readStrings(MAX_SIGNATURES))
        if (signatures.size > MAX_SIGNATURES) throw IOException("Too many capture signatures")
        return CaptureConversationState(
            key = key,
            signatures = signatures,
            nextOccurrenceId = nextId,
            touchedAtMs = touched,
            lastVisible = readStrings(MAX_VISIBLE),
            history = readHistory(),
            tailItemCount = if (tail == NULL_TAIL_COUNT) null else tail,
        )
    }

    private fun DataOutputStream.writeStrings(values: List<String>) {
        writeInt(values.size)
        for (value in values) writeString(value)
    }

    private fun DataInputStream.readStrings(max: Int): List<String> = List(readCount(max)) { readString() }

    private fun DataInputStream.readHistory(): List<String?> = List(readCount(MAX_HISTORY)) {
        if (readBoolean()) null else readString()
    }

    private fun DataOutputStream.writeString(value: String) {
        val bytes = value.toByteArray(Charsets.UTF_8)
        if (bytes.size > MAX_STRING_BYTES) throw IOException("Capture-state string is too large")
        writeInt(bytes.size)
        write(bytes)
    }

    private fun DataInputStream.readString(): String {
        val size = readCount(MAX_STRING_BYTES)
        val bytes = ByteArray(size)
        readFully(bytes)
        return String(bytes, Charsets.UTF_8)
    }

    private fun DataInputStream.readCount(max: Int): Int {
        val count = try {
            readInt()
        } catch (error: EOFException) {
            throw IOException("Truncated capture state", error)
        }
        if (count !in 0..max) throw IOException("Invalid capture-state count")
        return count
    }

    private companion object {
        const val VERSION = 1
        const val TOMBSTONE_VERSION = 1
        const val NULL_TAIL_COUNT = Int.MIN_VALUE
        const val MAX_SIGNATURES = 128
        const val MAX_VISIBLE = 20
        const val MAX_HISTORY = 200
        const val MAX_STRING_BYTES = 16 * 1024
    }
}
