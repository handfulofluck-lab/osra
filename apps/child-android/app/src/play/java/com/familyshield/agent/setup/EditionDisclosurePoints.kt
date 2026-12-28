package com.familyshield.agent.setup

import com.familyshield.agent.R

/** The store edition reads no notification text, so its Accessibility page can say so (#2100). */
internal object EditionDisclosurePoints {
    val accessibility: List<Int> = listOf(R.string.disclosure_accessibility_point_calls)
}
