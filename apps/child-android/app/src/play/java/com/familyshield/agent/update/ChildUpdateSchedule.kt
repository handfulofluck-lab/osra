package com.familyshield.agent.update

import android.app.Activity
import android.content.Context

internal object ChildUpdateSchedule {
    fun resumePending(@Suppress("UNUSED_PARAMETER") context: Context) = Unit
    fun showForegroundUpdate(@Suppress("UNUSED_PARAMETER") activity: Activity, shownUpdate: String?): String? = shownUpdate

    fun readyUpdateCard(@Suppress("UNUSED_PARAMETER") context: Context): ReadyUpdateCard? = null

    fun launchReadyUpdate(@Suppress("UNUSED_PARAMETER") activity: Activity) = Unit

    fun onPairingCleared(@Suppress("UNUSED_PARAMETER") context: Context) = Unit

    fun reportState(@Suppress("UNUSED_PARAMETER") context: Context): ChildUpdateReport? = null

    /** Google Play owns updates for the store variant. */
    fun schedule(@Suppress("UNUSED_PARAMETER") context: Context) = Unit

    fun channelChanged(@Suppress("UNUSED_PARAMETER") context: Context) = Unit
}
