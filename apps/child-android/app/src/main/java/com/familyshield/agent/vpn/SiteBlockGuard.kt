package com.familyshield.agent.vpn

import android.content.Context
import com.familyshield.agent.commands.Ringer
import com.familyshield.agent.data.ConsentState
import com.familyshield.agent.data.RuleRepository
import com.familyshield.agent.enforcement.LockState
import com.familyshield.agent.sos.SosActivity
import dagger.hilt.android.qualifiers.ApplicationContext
import javax.inject.Inject
import javax.inject.Singleton

/**
 * #1051 way A: decides from the address-bar text the browser in front already offers ([com.familyshield.agent.social.SearchCapture]
 * → `onAddressRead`) whether the page belongs to a blocked site ([SiteBlockPolicy]) and what the service does
 * about it: bring the block page to the front, and on a repeat of the same rule inside the retry window send the
 * phone Home first (the retry care [UrlCategoryGuard] uses for path rules).
 *
 * Never over SOS, a Ring or a Lock ([SiteBlockPolicy.mayCoverPage]), and nothing while protection is paused
 * (ADR-0008 §3). No new permission, no new reading; the path never leaves the phone and nothing is uploaded here
 * (the DNS filter already reported the blocked name).
 */
@Singleton
class SiteBlockGuard @Inject constructor(
    @ApplicationContext private val context: Context,
    private val rules: RuleRepository,
    private val consent: ConsentState,
) {
    enum class Action { NONE, SHOW_PAGE, HOME_AND_SHOW_PAGE }

    private val lock = Any()
    private var lastRule: String? = null
    private var lastAtMs: Long = 0L

    /** Called with the address-bar text of the browser in front. */
    fun check(address: String?, nowMs: Long = System.currentTimeMillis()): Action {
        if (consent.isPaused()) return Action.NONE
        if (!SiteBlockPolicy.mayCoverPage(
                lockActive = LockState.isActive(context),
                ringing = Ringer.isRinging,
                sosShowing = SosActivity.isShowing,
            )
        ) return Action.NONE
        synchronized(lock) {
            val trigger = SiteBlockPolicy.decide(address, rules.cachedRules(), lastRule, lastAtMs, nowMs)
                ?: return Action.NONE
            lastRule = trigger.rule
            lastAtMs = nowMs
            return if (trigger.sendHome) Action.HOME_AND_SHOW_PAGE else Action.SHOW_PAGE
        }
    }
}
