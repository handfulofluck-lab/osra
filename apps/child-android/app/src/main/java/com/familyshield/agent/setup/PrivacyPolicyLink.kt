package com.familyshield.agent.setup

import android.content.Context
import android.content.Intent
import android.net.Uri
import com.familyshield.agent.R

/**
 * #442: the privacy policy, on every disclosure and in parent settings. The label shows the address too, so it can be
 * read on a phone where no browser opens. The browser follows the same rules as when it is opened any other way.
 */
object PrivacyPolicyLink {
    const val URL = "https://osratech.com/privacy/"
    private const val SHOWN = "osratech.com/privacy"

    fun label(context: Context): String =
        context.getString(R.string.privacy_policy_link, RestrictedSettingsPolicy.isolateServiceLabel(SHOWN))

    fun open(context: Context) {
        runCatching {
            context.startActivity(Intent(Intent.ACTION_VIEW, Uri.parse(URL)).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
        }
    }
}
