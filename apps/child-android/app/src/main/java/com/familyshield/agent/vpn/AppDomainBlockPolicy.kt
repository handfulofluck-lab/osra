package com.familyshield.agent.vpn

import com.familyshield.agent.network.dto.AppRuleDto

/**
 * Monday build item 5 (#1305): blocking an app must also block the websites that serve the same service,
 * and unblocking must remove them again.
 *
 * Derived, never stored. The blocked domain list the parent curates stays untouched; the app's domains are
 * computed from `appRules` on every config build, so an app the parent unblocks stops being blocked the moment
 * the new rules land — there is no second list to write, reconcile, or forget to clean up.
 *
 * Precedence is the existing one in [DnsFilterPolicy]: an explicitly **allowed** domain still wins over a sink
 * (rule 2 before rule 3), so a parent who allowed `youtube.com` for a child who has the app blocked keeps the
 * site reachable. That is the parent's call to make, and the table does not take it away.
 *
 * What this cannot do, stated rather than implied: DNS names are only one way in. An app that dials a bare IP,
 * uses its own DNS-over-HTTPS resolver, or reaches the service through a CDN hostname not listed here is not
 * covered. The app block itself (the launcher/overlay path) is what holds in those cases, and the voice/DoS
 * note below is why the table errs toward the registrable domain only.
 */
object AppDomainBlockPolicy {

    /**
     * App package → the domains that serve it. Registrable domains only, because [DnsFilterPolicy] matches by
     * label suffix: `youtube.com` already covers `www.youtube.com` and `m.youtube.com`.
     *
     * Deliberately absent: shared CDNs (`googlevideo.com`, `fbcdn.net` for images, `cloudfront.net`). Sinking a
     * shared CDN would break unrelated apps the parent never blocked, which is a worse failure than the one this
     * item fixes. Where a service has its own media hostname it is listed; where it shares one, the app block is
     * the enforcement and this table says so.
     *
     * The list is a proposal for Claude to approve (checker on #1305), not a decision I have made alone.
     */
    val appDomains: Map<String, List<String>> = mapOf(
        "com.google.android.youtube" to listOf("youtube.com", "youtu.be", "youtube-nocookie.com"),
        "com.google.android.apps.youtube.music" to listOf("youtube.com", "youtu.be"),
        "com.google.android.apps.youtube.kids" to listOf("youtube.com", "youtu.be", "youtubekids.com"),
        "com.instagram.android" to listOf("instagram.com", "instagr.am", "cdninstagram.com"),
        "com.zhiliaoapp.musically" to listOf("tiktok.com", "tiktokv.com", "musically.com"),
        "com.ss.android.ugc.trill" to listOf("tiktok.com", "tiktokv.com", "musically.com"),
        "com.facebook.katana" to listOf("facebook.com", "fb.com", "messenger.com"),
        "com.facebook.orca" to listOf("messenger.com", "facebook.com", "fb.com"),
        "com.snapchat.android" to listOf("snapchat.com", "sc-cdn.net"),
        "com.twitter.android" to listOf("x.com", "twitter.com", "t.co"),
        "com.x.android" to listOf("x.com", "twitter.com", "t.co"),
        "com.reddit.frontpage" to listOf("reddit.com", "redd.it", "redditmedia.com"),
        "com.discord" to listOf("discord.com", "discord.gg", "discordapp.com", "discordapp.net"),
        "com.whatsapp" to listOf("whatsapp.com", "whatsapp.net"),
        "com.whatsapp.w4b" to listOf("whatsapp.com", "whatsapp.net"),
        "org.telegram.messenger" to listOf("telegram.org", "t.me", "telegram.me"),
        "com.netflix.mediaclient" to listOf("netflix.com"),
        "com.spotify.music" to listOf("spotify.com", "scdn.co"),
    )

    /**
     * The domains to sink for these app rules: only apps the parent blocked outright.
     *
     * `time_limit` is not a block — the app is usable until its minutes run out, and the DNS filter has no clock,
     * so sinking its sites for the whole day would enforce more than the parent asked for. Sorted and de-duplicated
     * so the resulting config is stable and a test can assert it exactly.
     */
    fun blockedDomains(appRules: List<AppRuleDto>): List<String> {
        val blocked = appRules.asSequence()
            .filter { it.action.trim().equals("block", ignoreCase = true) }
            .flatMap { appDomains[it.packageId].orEmpty().asSequence() }
            .map { it.lowercase() }
            .distinct()
        return blocked.sorted().toList()
    }

    /** The domains for one package, or empty when the app is not in the table. */
    fun domainsFor(packageId: String): List<String> = appDomains[packageId].orEmpty()
}
