package com.familyshield.agent.setup

import com.familyshield.agent.network.dto.RuleSetDto
import java.io.File
import java.security.MessageDigest
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * #1374 (legal pack, Schedule 4): the notice shows the approved words, all of them, in order, and the teen page only
 * to a teen.
 *
 * Mutants:
 * - Change one character of either text file -> [the words are the approved words] fails.
 * - Drop, reorder or repeat a paragraph in `pages` -> [the pages hold every paragraph once and in order] fails.
 * - Always add the teen page, or never -> [the teen page comes last and only for a teen] fails.
 * - Ignore the teen page in `isDue` -> [the notice is due until...] fails.
 * - Remove the Child home row or the clear on re-pair -> [Child home reopens it...] fails.
 */
class ChildNoticeTest {
    private val notice = locate("src/main/res/raw/child_notice.txt").readText().replace("\r\n", "\n")
    private val teen = locate("src/main/res/raw/child_notice_teen.txt").readText().replace("\r\n", "\n")
    private val main = "src/main/java/com/familyshield/agent"

    @Test
    fun `the words are the approved words`() {
        // SHA-256 of 4.1 and 4.2 as extracted from version 3 of the pack, 4.1 without the passages below. New words
        // need legal approval and a new VERSION.
        assertEquals("2b9df43ce372de108afcaa22c26b67bf2a56ca71f349363b6a60df060a80a955", sha256(notice))
        assertEquals("ce57670e3e8fc3da805e2093ab184baead14b83fc806013d961ca83c43f3b09a", sha256(teen))
        assertEquals("2026-12-24", ChildNotice.VERSION)
        // The approval: a passage stays out of every published text until its feature is live.
        for (words in listOf("message alerts", "three messages before", "Windows", "Ask for help", "screenshot")) {
            assertFalse(words, notice.contains(words))
        }
    }

    @Test
    fun `the pages hold every paragraph once and in order`() {
        val pages = ChildNotice.pages(notice, teen, teen = false)
        assertEquals(notice.trim(), pages.flatten().joinToString("\n\n"))
        assertEquals(5, pages.size)
    }

    @Test
    fun `the teen page comes last and only for a teen`() {
        val child = ChildNotice.pages(notice, teen, teen = false)
        val forTeen = ChildNotice.pages(notice, teen, teen = true)
        assertEquals(child, forTeen.dropLast(1))
        assertEquals(teen.trim(), forTeen.last().joinToString("\n\n"))
    }

    @Test
    fun `the notice is due until this version, and the teen page for a teen, was displayed`() {
        val now = ChildNotice.VERSION
        assertTrue(ChildNotice.isDue(null, null, teen = false))
        assertTrue("an older version", ChildNotice.isDue("2026-01-01", null, teen = false))
        assertFalse(ChildNotice.isDue(now, null, teen = false))
        assertTrue("became a teen", ChildNotice.isDue(now, null, teen = true))
        assertFalse(ChildNotice.isDue(now, now, teen = true))
    }

    @Test
    fun `a server that says nothing means no teen page`() {
        assertFalse(RuleSetDto().teenNotice)
    }

    @Test
    fun `Child home reopens it at any time and a new pairing shows it again`() {
        val pairing = locate("$main/setup/PairingActivity.kt").readText()
        assertTrue(pairing.contains("onOpenChildNotice = ::openChildNotice"))
        // Offered before Child home is drawn, so it is the last step of a new pairing.
        val status = pairing.substringAfter("private fun showStatus()")
        assertTrue(status.substringBefore("ChildHomeScreen(").contains("            offerChildNotice()\n"))
        assertTrue(locate("$main/ui/home/ChildHomeScreen.kt").readText().contains("onClick = onOpenChildNotice"))
        val settings = locate("$main/data/AgentSettings.kt").readText()
        assertTrue(settings.substringAfter("suspend fun clearPairing()").contains("ChildNoticeStore.clear(context)"))
    }

    private fun sha256(text: String): String =
        MessageDigest.getInstance("SHA-256").digest(text.toByteArray()).joinToString("") { "%02x".format(it) }

    private fun locate(path: String): File =
        listOf(File(path), File("app/$path"), File("apps/child-android/app/$path")).first { it.exists() }
}
