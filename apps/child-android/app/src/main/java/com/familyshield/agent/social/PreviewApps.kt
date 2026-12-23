package com.familyshield.agent.social

/**
 * ADR-0076 (#1981): the apps whose message previews OSRA Kids from Google Play may read, each with its name on the
 * disclosure (`preview_app_names`, same order). One list for the reader and the notice, so neither can grow alone.
 *
 * YouTube Kids is monitored on screen but is left out here: it has no chat between people.
 */
object PreviewApps {
    val NAME_BY_PACKAGE: Map<String, String> = linkedMapOf(
        "com.whatsapp" to "WhatsApp",
        "com.whatsapp.w4b" to "WhatsApp Business",
        "com.instagram.android" to "Instagram",
        "com.facebook.orca" to "Messenger",
        "com.facebook.katana" to "Facebook",
        "com.facebook.lite" to "Facebook Lite",
        "com.snapchat.android" to "Snapchat",
        "com.zhiliaoapp.musically" to "TikTok",
        "com.ss.android.ugc.trill" to "TikTok",
        "org.telegram.messenger" to "Telegram",
        "org.telegram.plus" to "Plus Messenger",
        "com.discord" to "Discord",
        "com.twitter.android" to "X",
        "com.x.android" to "X",
        "jp.naver.line.android" to "LINE",
        "com.reddit.frontpage" to "Reddit",
        "com.roblox.client" to "Roblox",
        "com.google.android.youtube" to "YouTube",
    )

    /** The key of the parent's switch for [packageId], or null when its previews are never read. */
    fun appKeyFor(packageId: String): String? =
        if (packageId in NAME_BY_PACKAGE) MonitoredApps.appKeyFor(packageId) else null
}
