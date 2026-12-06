package com.familyshield.agent.social

/**
 * Monitored social/chat apps (Features #2/#17): maps a foreground package name to the app key used
 * in rule socialMonitoring flags, scan payloads and server-side vault entries. Pure JVM object.
 */
object MonitoredApps {

    /**
     * #1470: the fourteen monitored app keys. Karim's standing rule (30 Nov 21:14) is that every
     * capture fix covers all of them; this set is what the tests count. Facebook Lite keeps its own
     * key so the parent sees it as its own row (Karim, 3 Dec 10:24: 14 apps = the 12 + Facebook +
     * Facebook Lite).
     */
    val APP_KEYS: Set<String> = setOf(
        "whatsapp", "instagram", "tiktok", "snapchat", "twitter", "discord", "roblox",
        "line", "youtube", "telegram", "reddit", "messenger", "facebook", "facebook_lite",
    )

    /** App key for [packageId], or null when the package is not monitored. */
    fun appKeyFor(packageId: String): String? = when (packageId) {
        "com.whatsapp", "com.whatsapp.w4b" -> "whatsapp" // w4b = WhatsApp Business
        "com.instagram.android" -> "instagram"
        "com.zhiliaoapp.musically", "com.ss.android.ugc.trill" -> "tiktok" // global + China variants
        "com.snapchat.android" -> "snapchat"
        "com.twitter.android", "com.x.android" -> "twitter"
        "com.discord" -> "discord"
        "com.roblox.client" -> "roblox"
        "jp.naver.line.android" -> "line"
        "com.google.android.youtube", "com.google.android.apps.youtube.kids" -> "youtube"
        "org.telegram.messenger", "org.telegram.plus" -> "telegram"
        "com.reddit.frontpage" -> "reddit"
        "com.facebook.orca" -> "messenger"
        "com.facebook.katana" -> "facebook" // #1358: the 13th app
        "com.facebook.lite" -> "facebook_lite" // #1470: the 14th app, its own parent row
        "sms" -> "sms" // Internal SMS context scope; not an additional monitored app key.
        else -> null
    }
}
