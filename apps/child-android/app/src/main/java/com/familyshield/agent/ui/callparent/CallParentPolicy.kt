package com.familyshield.agent.ui.callparent

import com.familyshield.agent.network.dto.ParentCallContactDto
import com.familyshield.agent.ui.home.AdultsNameFormatter

sealed interface CallParentDecision {
    /** #1440: no parent has added a verified phone number yet — explain instead of opening an empty dialer. */
    data object NoNumber : CallParentDecision

    data class Dial(val phoneE164: String) : CallParentDecision {
        val dialUri: String
            get() = CallParentPolicy.dialUri(phoneE164)
    }

    data class Choose(val contacts: List<ParentCallContactDto>) : CallParentDecision
}

data class CallParentContactPresentation(
    val displayName: String,
    val phoneE164: String,
)

object CallParentPolicy {
    fun decide(contacts: List<ParentCallContactDto>): CallParentDecision {
        val usable = contacts.filter { it.phoneE164.isNotBlank() }
        return when (usable.size) {
            0 -> CallParentDecision.NoNumber
            1 -> dial(usable[0])
            else -> CallParentDecision.Choose(usable)
        }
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
