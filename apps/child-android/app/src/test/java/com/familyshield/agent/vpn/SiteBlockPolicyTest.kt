package com.familyshield.agent.vpn

import com.familyshield.agent.network.dto.AppRuleDto
import com.familyshield.agent.network.dto.RuleSetDto
import com.familyshield.agent.network.dto.WebFilterRuleDto
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import java.io.File
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * #1051 way A: the pure rules of the block page for a blocked site whose page is in front in a browser.
 *
 * Mutants, one per row:
 * - a look-alike host or a shared video server matched by `youtube.com` -> [a blocked site covers itself and its
 *   subdomains only].
 * - an allowed domain losing to a block -> [an allowed site stays open].
 * - a blocked app's own site not covered -> [a blocked app's site is covered through the same rules].
 * - the retry window dropping the Home escalation (or sending Home on the first hit) -> [a repeat of the same rule
 *   inside five seconds sends the phone Home first].
 * - the block page allowed over SOS, a Ring or a Lock -> [the block page never comes over SOS, a Ring or a Lock].
 * - the child not shown how to leave, or Back returning to the blocked page -> [wiring — ...] (exit button, Back
 *   goes Home).
 * - the page staying up after the parent unblocks the site -> [wiring — ...] (rule-change listener, address extra).
 */
class SiteBlockPolicyTest {

    private fun rules(
        blocked: List<String> = emptyList(),
        allowed: List<String> = emptyList(),
        apps: List<AppRuleDto> = emptyList(),
    ) = RuleSetDto(
        id = "r-1",
        childId = "c-1",
        webFilter = WebFilterRuleDto(blockedDomains = blocked, allowedDomains = allowed),
        appRules = apps,
    )

    @Test
    fun `the host comes from the address-bar text as the path guard reads it`() {
        assertEquals("www.youtube.com", SiteBlockPolicy.hostOf("https://www.youtube.com/watch?v=abc#t=1"))
        assertEquals("m.youtube.com", SiteBlockPolicy.hostOf("m.youtube.com/results?search_query=x"))
        assertEquals("youtube.com", SiteBlockPolicy.hostOf("  YouTube.com  "))
        assertEquals("example.org", SiteBlockPolicy.hostOf("user@example.org:8080/a/b"))
        assertNull("a search draft is not an address", SiteBlockPolicy.hostOf("how to block youtube"))
        assertNull(SiteBlockPolicy.hostOf(null))
        assertNull(SiteBlockPolicy.hostOf(""))
        assertNull("a bare word is no host", SiteBlockPolicy.hostOf("localhost"))
    }

    @Test
    fun `a blocked site covers itself and its subdomains only`() {
        val r = rules(blocked = listOf("youtube.com"))
        assertEquals("youtube.com", SiteBlockPolicy.blockedRuleFor("https://www.youtube.com/watch?v=x", r))
        assertEquals("youtube.com", SiteBlockPolicy.blockedRuleFor("https://m.youtube.com/watch?v=x", r))
        assertEquals("youtube.com", SiteBlockPolicy.blockedRuleFor("https://youtube.com/", r))
        assertNull("a look-alike beside the rule is not covered", SiteBlockPolicy.blockedRuleFor("https://notyoutube.com/watch", r))
        assertNull("the rule as a prefix of another host is not covered", SiteBlockPolicy.blockedRuleFor("https://youtube.com.evil.example/watch", r))
        assertNull("the shared video server is not covered by blocking the site (way B/C stay out)", SiteBlockPolicy.blockedRuleFor("https://rr1---sn-x.googlevideo.com/videoplayback", r))
        assertNull("no rules: nothing", SiteBlockPolicy.blockedRuleFor("https://www.youtube.com/", null))
        assertNull("an unrelated allowed page", SiteBlockPolicy.blockedRuleFor("https://example.org/", r))
    }

    @Test
    fun `an allowed site stays open`() {
        val r = rules(blocked = listOf("youtube.com"), allowed = listOf("youtube.com"))
        assertNull("the parent's allow wins over the block", SiteBlockPolicy.blockedRuleFor("https://www.youtube.com/watch?v=x", r))
        val sub = rules(blocked = listOf("youtube.com"), allowed = listOf("music.youtube.com"))
        assertNull("an allowed subdomain wins for itself", SiteBlockPolicy.blockedRuleFor("https://music.youtube.com/", sub))
        assertEquals("and the rest of the site stays blocked", "youtube.com", SiteBlockPolicy.blockedRuleFor("https://www.youtube.com/", sub))
    }

    @Test
    fun `a blocked app's site is covered through the same rules`() {
        val r = rules(apps = listOf(AppRuleDto(packageId = "com.google.android.youtube", action = "block")))
        assertEquals("youtube.com", SiteBlockPolicy.blockedRuleFor("https://m.youtube.com/watch?v=x", r))
        val timeLimit = rules(apps = listOf(AppRuleDto(packageId = "com.google.android.youtube", action = "time_limit")))
        assertNull("a time limit is not a block", SiteBlockPolicy.blockedRuleFor("https://m.youtube.com/watch?v=x", timeLimit))
        val both = rules(blocked = listOf("youtube.com", "www.youtube.com"))
        assertEquals("the longest matching rule names the site", "www.youtube.com", SiteBlockPolicy.blockedRuleFor("https://www.youtube.com/watch", both))
    }

    @Test
    fun `a repeat of the same rule inside five seconds sends the phone Home first`() {
        val r = rules(blocked = listOf("youtube.com"))
        val url = "https://www.youtube.com/watch?v=x"
        assertEquals(SiteBlockPolicy.Trigger("youtube.com", sendHome = false), SiteBlockPolicy.decide(url, r, lastRule = null, lastAtMs = 0L, nowMs = 10_000L))
        assertEquals(SiteBlockPolicy.Trigger("youtube.com", sendHome = true), SiteBlockPolicy.decide(url, r, lastRule = "youtube.com", lastAtMs = 10_000L, nowMs = 14_999L))
        assertEquals("at the window edge still Home", SiteBlockPolicy.Trigger("youtube.com", sendHome = true), SiteBlockPolicy.decide(url, r, lastRule = "youtube.com", lastAtMs = 10_000L, nowMs = 15_000L))
        assertEquals("after the window the block page alone again", SiteBlockPolicy.Trigger("youtube.com", sendHome = false), SiteBlockPolicy.decide(url, r, lastRule = "youtube.com", lastAtMs = 10_000L, nowMs = 15_001L))
        assertEquals("another rule is a fresh hit", SiteBlockPolicy.Trigger("youtube.com", sendHome = false), SiteBlockPolicy.decide(url, r, lastRule = "example.com", lastAtMs = 10_000L, nowMs = 10_100L))
        assertNull(SiteBlockPolicy.decide("https://example.org/", r, lastRule = "youtube.com", lastAtMs = 10_000L, nowMs = 10_100L))
    }

    @Test
    fun `the block page never comes over SOS, a Ring or a Lock`() {
        assertTrue(SiteBlockPolicy.mayCoverPage(lockActive = false, ringing = false, sosShowing = false))
        assertFalse(SiteBlockPolicy.mayCoverPage(lockActive = true, ringing = false, sosShowing = false))
        assertFalse(SiteBlockPolicy.mayCoverPage(lockActive = false, ringing = true, sosShowing = false))
        assertFalse(SiteBlockPolicy.mayCoverPage(lockActive = false, ringing = false, sosShowing = true))
    }

    private fun source(relative: String): String {
        val root = listOf(File("src/main/java"), File("app/src/main/java")).first(File::exists)
        return root.resolve(relative).readText()
    }

    @Test
    fun `a site unblocked while its page is up no longer matches the rule`() {
        val url = "https://www.youtube.com/watch?v=x"
        assertEquals("youtube.com", SiteBlockPolicy.blockedRuleFor(url, rules(blocked = listOf("youtube.com"))))
        assertNull("the parent removed the block while the page is up: the page lifts",
            SiteBlockPolicy.blockedRuleFor(url, rules(blocked = listOf("tiktok.com"))))
        assertNull("the parent allowed the site while the page is up: the page lifts",
            SiteBlockPolicy.blockedRuleFor(url, rules(blocked = listOf("youtube.com"), allowed = listOf("youtube.com"))))
    }

    @Test
    fun `wiring — the hook, the guard, the activity and the manifest stay inside way A`() {
        val service = source("com/familyshield/agent/services/AccessibilityMonitorService.kt")
        val hook = service.substringAfter("searches.onAddressRead = { _, address ->").substringBefore("searches.onForegroundPageRead")
        assertTrue("the path guard still runs first and unchanged", hook.contains("when (urlGuard.check(address))") && hook.contains("performGlobalAction(GLOBAL_ACTION_BACK)"))
        val noneBranch = hook.substringAfter("com.familyshield.agent.vpn.UrlCategoryGuard.Action.NONE ->").substringBefore("com.familyshield.agent.vpn.UrlCategoryGuard.Action.BACK ->")
        assertTrue("only when no path rule matched is the blocked-site check run, on the same address text (no new reading)",
            noneBranch.contains("when (siteBlockGuard.check(address))"))
        assertTrue("a first hit brings the block page to the front", noneBranch.contains("SiteBlockGuard.Action.SHOW_PAGE -> {") && noneBranch.contains("showSiteBlockPage(address)"))
        assertTrue("a repeat sends the phone Home first (the path guard's retry care)",
            noneBranch.substringAfter("HOME_AND_SHOW_PAGE -> {").substringBefore("}").let { it.contains("performGlobalAction(GLOBAL_ACTION_HOME)") && it.contains("showSiteBlockPage(address)") })
        assertTrue("the read stops once the page was answered", noneBranch.contains("-> false"))
        val show = service.substringAfter("private fun showSiteBlockPage(address: String?) {").substringBefore("private fun showPageBlockedToast()")
        assertTrue("the page is raised as its own task", show.contains("SiteBlockActivity::class.java") && show.contains("FLAG_ACTIVITY_NEW_TASK"))
        val guard = source("com/familyshield/agent/vpn/SiteBlockGuard.kt")
        assertTrue("nothing while protection is paused (ADR-0008 3)", guard.contains("if (consent.isPaused()) return Action.NONE"))
        assertTrue("never over SOS, a Ring or a Lock", guard.contains("SiteBlockPolicy.mayCoverPage(") && guard.contains("LockState.isActive(context)") && guard.contains("Ringer.isRinging") && guard.contains("SosActivity.isShowing"))
        assertTrue("the decision and its retry window are the pure policy's", guard.contains("SiteBlockPolicy.decide(address, rules.cachedRules(), lastRule, lastAtMs, nowMs)"))
        assertTrue("the guard reports nothing to the parent and uploads nothing", !guard.contains("api.") && !guard.contains("postInternalAlert"))
        val activity = source("com/familyshield/agent/vpn/SiteBlockActivity.kt")
        val strings = Regex("R\\.string\\.([A-Za-z0-9_]+)").findAll(activity).map { it.groupValues[1] }.toSet()
        assertEquals("no new copy: only existing localized strings (site_page_blocked and the Exit to Home screen button)",
            setOf("site_page_blocked", "block_exit_home"), strings)
        assertTrue("the page carries that address", show.contains("putExtra") && show.contains("EXTRA_ADDRESS"))
        assertTrue("the child sees how to leave: the existing Exit to Home screen button", activity.contains("onExit = ::goHome") && activity.contains("R.string.block_exit_home"))
        val back = activity.substringAfter("override fun handleOnBackPressed() {").substringBefore("}")
        assertTrue("back does what Home does, not return to the blocked page behind", back.contains("goHome()"))
        val goHome = activity.substringAfter("private fun goHome() {").substringBefore("companion object")
        assertTrue("Home is the launcher, then the page closes", goHome.contains("Intent.ACTION_MAIN") && goHome.contains("Intent.CATEGORY_HOME") && goHome.contains("finish()"))
        assertTrue("the page lifts when protection is paused or ended while it is up", activity.contains("consentState()") && activity.contains("isPaused()"))
        assertTrue("the page closes by itself when the parent unblocks the site while it is up (not only after a pause)",
            activity.contains("addRulesChangedListener") && activity.contains("removeRulesChangedListener") &&
                activity.contains("SiteBlockPolicy.blockedRuleFor(shownAddress, entry.ruleRepository().cachedRules())") &&
                activity.contains("if (!stillBlocked) finish()"))
        val manifest = listOf(File("src/main/AndroidManifest.xml"), File("app/src/main/AndroidManifest.xml")).first(File::exists).readText()
        val decl = manifest.substringAfter("<activity android:name=\".vpn.SiteBlockActivity\"").substringBefore("/>")
        assertTrue("its own task, not exported, no recents entry", decl.contains("android:exported=\"false\"") && decl.contains("android:launchMode=\"singleTask\"") && decl.contains("android:excludeFromRecents=\"true\"") && decl.contains("android:taskAffinity=\"\""))
        val stringsXml = (listOf(File("src/main/res/values/strings.xml"), File("app/src/main/res/values/strings.xml")).first(File::exists)).readText()
        assertTrue("the string exists in English and the page adds none", stringsXml.contains("<string name=\"site_page_blocked\">"))
    }
}
