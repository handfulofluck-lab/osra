package com.familyshield.agent.update

import android.content.Context

internal object ChildUpdateSchedule {
    fun reportState(@Suppress("UNUSED_PARAMETER") context: Context): ChildUpdateReport? = null

    /** Google Play owns updates for the store variant. */
    fun schedule(@Suppress("UNUSED_PARAMETER") context: Context) = Unit

    fun channelChanged(@Suppress("UNUSED_PARAMETER") context: Context) = Unit
}
