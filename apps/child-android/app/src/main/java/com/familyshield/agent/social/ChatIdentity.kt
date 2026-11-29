package com.familyshield.agent.social

import java.security.SecureRandom
import java.text.Normalizer
import javax.crypto.Mac
import javax.crypto.spec.SecretKeySpec

/**
 * #1305 item 6 (Karim 29 Nov): device-local identity of one WhatsApp conversation **visit**.
 *
 * The chat is named by WhatsApp's top-bar title (`conversation_contact_name`) read in the same snapshot
 * as the rows. A snapshot is *certain* only when [ConversationCapturePolicy.Conversation.identityCertain]
 * holds, the header reads the same before and after the walk, and no `TYPE_WINDOW_STATE_CHANGED` for the
 * package landed during the walk. Only certain snapshots get a [keyFor] key; an uncertain one calls
 * [breakVisit], so context never spans a moment where the chat could have switched.
 *
 * The key is `HMAC-SHA256(k, pkg ‖ 0 ‖ NFC(title) ‖ 0 ‖ visitEpoch)`, hex, 22 chars. `k` is 32 random bytes
 * held only in memory and dropped on [reset] (re-pair, consent pause, opt-out). A new visit (title changed,
 * window generation changed, or an uncertain read in between) gets a new epoch, so two chats that share
 * a title can never share a key. Neither the key nor the title leaves the device.
 */
internal class ChatIdentity(
    private val newSecret: () -> ByteArray = { ByteArray(32).also { SecureRandom().nextBytes(it) } },
) {
    private data class Visit(val title: String, val generation: Long, val epoch: Long)

    private var secret: ByteArray? = null
    private var nextEpoch = 1L
    private val windowGeneration = HashMap<String, Long>()
    private val visits = HashMap<String, Visit>()

    @Synchronized
    fun onWindowStateChanged(pkg: String) {
        windowGeneration[pkg] = (windowGeneration[pkg] ?: 0L) + 1L
    }

    @Synchronized
    fun generation(pkg: String): Long = windowGeneration[pkg] ?: 0L

    /** Opaque key for a certain snapshot of [pkg] whose header read [title] at window [generation]. */
    @Synchronized
    fun keyFor(pkg: String, title: String, generation: Long): String {
        val normalized = normalize(title)
        val current = visits[pkg]
        val visit = if (current != null && current.title == normalized && current.generation == generation) {
            current
        } else {
            Visit(normalized, generation, nextEpoch++).also { visits[pkg] = it }
        }
        val k = secret ?: newSecret().also { secret = it }
        val mac = Mac.getInstance("HmacSHA256")
        mac.init(SecretKeySpec(k, "HmacSHA256"))
        val digest = mac.doFinal("$pkg\u0000$normalized\u0000${visit.epoch}".toByteArray(Charsets.UTF_8))
        return digest.joinToString("") { "%02x".format(it) }.take(KEY_LENGTH)
    }

    /** An uncertain read ends the current visit of [pkg]: the next certain read starts a new scope. */
    @Synchronized
    fun breakVisit(pkg: String) {
        visits.remove(pkg)
    }

    /** Drops the secret and every visit (re-pair, consent pause, opt-out). */
    @Synchronized
    fun reset() {
        secret?.fill(0)
        secret = null
        visits.clear()
    }

    companion object {
        const val KEY_LENGTH: Int = 22

        fun normalize(title: String): String = Normalizer.normalize(title.trim(), Normalizer.Form.NFC)
    }
}

/** Pure decision for one snapshot (#1305 item 6), kept apart from Android types for JVM tests. */
internal object ChatIdentityCheck {
    fun isCertain(
        conversation: ConversationCapturePolicy.Conversation,
        headerReread: List<String?>,
        generationBefore: Long,
        generationAfter: Long,
    ): Boolean {
        if (!conversation.identityCertain) return false
        val title = conversation.contact ?: return false
        if (generationBefore != generationAfter) return false
        val again = headerReread.singleOrNull() ?: return false
        return ChatIdentity.normalize(again) == ChatIdentity.normalize(title)
    }
}

/** Wire value for the scan payload's `direction` (#1305 item 6). */
internal val Direction.wire: String
    get() = when (this) {
        Direction.INBOUND -> "inbound"
        Direction.OUTBOUND -> "outbound"
    }
