package com.familyshield.agent.ui.callparent

import com.familyshield.agent.network.dto.ParentCallContactDto
import com.familyshield.agent.ui.home.AdultsNameFormatter

sealed interface CallParentDecision {
    data class Dial(val phoneE164: String?) : CallParentDecision {
        val dialUri: String?
            get() = phoneE164?.let(CallParentPolicy::dialUri)
    }

    data class Choose(val contacts: List<ParentCallContactDto>) : CallParentDecision
}

data class CallParentContactPresentation(
    val displayName: String,
    val phoneE164: String,
)

object CallParentPolicy {
    fun decide(contacts: List<ParentCallContactDto>): CallParentDecision = when (contacts.size) {
        0 -> CallParentDecision.Dial(null)
        1 -> dial(contacts[0])
        else -> CallParentDecision.Choose(contacts)
    }

    fun dial(contact: ParentCallContactDto): CallParentDecision.Dial =
        CallParentDecision.Dial(contact.phoneE164)

    fun dialUri(phoneE164: String): String = "tel:$phoneE164"

    fun presentation(contact: ParentCallContactDto): CallParentContactPresentation =
        CallParentContactPresentation(
            displayName = AdultsNameFormatter.firstStrongIsolate(contact.displayName),
            phoneE164 = AdultsNameFormatter.ltrIsolate(contact.phoneE164),
        )
}
