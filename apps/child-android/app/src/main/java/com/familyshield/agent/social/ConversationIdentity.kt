package com.familyshield.agent.social

import java.security.SecureRandom
import java.text.Normalizer
import java.util.Base64
import javax.crypto.Mac
import javax.crypto.spec.SecretKeySpec

internal data class ChatAssessment(
    val contact: String,
    val contactUncertain: Boolean,
    val verifiedChatKey: String?,
)

internal class ConversationIdentity(
    private val randomBytes: (Int) -> ByteArray = { size ->
        ByteArray(size).also(SecureRandom()::nextBytes)
    },
) {
    private data class Visit(val title: String, val windowGeneration: Long, val epoch: Long)

    private val lock = Any()
    private val windowGenerations = HashMap<String, Long>()
    private val visits = HashMap<String, Visit>()
    private var keyGeneration: String? = null
    private var keyBytes: ByteArray? = null

    private fun scopeKey(packageId: String, userId: Int): String =
        if (userId == 0) packageId else "$packageId\u0000u$userId"

    fun onWindowStateChanged(packageId: String, userId: Int = 0) = synchronized(lock) {
        val k = scopeKey(packageId, userId)
        windowGenerations[k] = (windowGenerations[k] ?: 0L) + 1L
    }

    fun windowGeneration(packageId: String, userId: Int = 0): Long = synchronized(lock) {
        windowGenerations[scopeKey(packageId, userId)] ?: 0L
    }

    fun assess(
        packageId: String,
        nodes: List<ConversationCapturePolicy.VisibleNode>,
        directions: List<Direction?>,
        windowGenerationBefore: Long,
        windowGenerationAfter: Long,
        rereadHeader: String?,
        pairingGeneration: String?,
        userId: Int = 0,
    ): ChatAssessment = synchronized(lock) {
        if (keyGeneration != pairingGeneration) {
            keyGeneration = pairingGeneration
            keyBytes = null
            visits.clear()
        }

        val headers = nodes.filter { matches(it.viewIdResourceName, "conversation_contact_name", packageId) }
        val contact = headers.firstOrNull()?.text?.trim().orEmpty()
        val visitKey = scopeKey(packageId, userId)
        val previousVisit = visits[visitKey]
        val epoch = if (
            previousVisit == null ||
            previousVisit.title != contact ||
            previousVisit.windowGeneration != windowGenerationAfter
        ) {
            (previousVisit?.epoch ?: 0L) + 1L
        } else {
            previousVisit.epoch
        }
        visits[visitKey] = Visit(contact, windowGenerationAfter, epoch)

        val headerWindow = headers.singleOrNull()?.windowId
        val capturedRows = nodes.filter { matches(it.viewIdResourceName, "message_text", packageId) }
        val sameWindow = headerWindow != null && capturedRows.all { it.windowId == headerWindow }
        val modeExcluded = nodes.any { node ->
            val id = node.viewIdResourceName
            id.contains("action_mode") ||
                matches(id, "search_input", packageId) ||
                matches(id, "search_edit_text", packageId) ||
                (node.isEditable && node.isFocused && !matches(id, "entry", packageId))
        }
        val certain = headers.size == 1 &&
            contact.isNotEmpty() &&
            rereadHeader?.trim() == contact &&
            windowGenerationBefore == windowGenerationAfter &&
            sameWindow &&
            !modeExcluded &&
            directions.isNotEmpty() &&
            directions.none { it == null } &&
            !looksLikeUnsavedNumber(contact) &&
            !pairingGeneration.isNullOrBlank()

        val key = if (certain) {
            val bytes = keyBytes ?: randomBytes(KEY_BYTES).also { keyBytes = it }
            hmacKey(bytes, packageId, contact, epoch, userId)
        } else {
            null
        }
        ChatAssessment(contact, contactUncertain = !certain, verifiedChatKey = key)
    }

    private fun hmacKey(key: ByteArray, packageId: String, title: String, visitEpoch: Long, userId: Int = 0): String {
        val normalized = Normalizer.normalize(title.trim(), Normalizer.Form.NFC)
        val payload = buildString {
            append(packageId)
            if (userId != 0) {
                append('\u0000')
                append("u$userId")
            }
            append('\u0000')
            append(normalized)
            append('\u0000')
            append(visitEpoch)
        }
        val mac = Mac.getInstance("HmacSHA256")
        mac.init(SecretKeySpec(key, "HmacSHA256"))
        return Base64.getUrlEncoder().withoutPadding()
            .encodeToString(mac.doFinal(payload.toByteArray(Charsets.UTF_8)))
            .substring(0, KEY_LENGTH)
    }

    private fun looksLikeUnsavedNumber(title: String): Boolean {
        if (!title.all { Character.digit(it, 10) >= 0 || it in "+-(). \u00A0" }) return false
        return title.count { Character.digit(it, 10) >= 0 } >= 4
    }

    private fun matches(actual: String, base: String, packageId: String): Boolean = when (packageId) {
        "com.whatsapp" -> actual == "com.whatsapp:id/$base"
        "com.whatsapp.w4b" -> actual == "com.whatsapp.w4b:id/$base"
        else -> false
    }

    private companion object {
        const val KEY_BYTES = 32
        const val KEY_LENGTH = 22
    }
}
