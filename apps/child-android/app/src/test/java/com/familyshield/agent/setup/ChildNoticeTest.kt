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
 * - Add one translated file without the other, drop one of its paragraphs, or lose a number -> [every translation...] fails.
 * - Show a translation without the draft line or without the way to the English text -> [a translation says...] fails.
 * - Ignore the teen page in `isDue` -> [the notice is due until...] fails.
 * - Remove the Child home row or the clear on re-pair -> [Child home reopens it...] fails.
 */
class ChildNoticeTest {
    private val notice = locate("src/main/res/raw/child_notice.txt").readText().replace("\r\n", "\n")
    private val teen = locate("src/main/res/raw/child_notice_teen.txt").readText().replace("\r\n", "\n")
    private val main = "src/main/java/com/familyshield/agent"

    @Test
    fun `the words are the approved words`() {
        // SHA-256 of 4.1 and 4.2 as extracted from version 4 of the pack, 4.1 without the passages below. New words
        // need legal approval and a new VERSION.
        assertEquals("edd7b04bc42b06983f2ac94fbbb666a921326c613b0423d03f0e3154a63ec228", sha256(notice))
        assertEquals("ce57670e3e8fc3da805e2093ab184baead14b83fc806013d961ca83c43f3b09a", sha256(teen))
        assertTrue("the date version 4 was signed", Regex("\\d{4}-\\d{2}-\\d{2}").matches(ChildNotice.VERSION))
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
    fun `every translation has both files, every paragraph and every number`() {
        val folders = locate("src/main/res").listFiles { file -> file.name.startsWith("raw-") }.orEmpty()
        for (folder in folders) {
            for ((name, english) in listOf("child_notice.txt" to notice, "child_notice_teen.txt" to teen)) {
                val file = File(folder, name)
                assertTrue("${folder.name}/$name is missing", file.exists())
                val translated = ChildNotice.paragraphs(file.readText())
                val original = ChildNotice.paragraphs(english)
                assertEquals("${folder.name}/$name", original.size, translated.size)
                original.zip(translated).forEachIndexed { index, (from, to) ->
                    assertEquals("${folder.name}/$name, paragraph ${index + 1}", numbers(from), numbers(to))
                }
            }
        }
    }

    @Test
    fun `a translation says that it is a draft and keeps the English text on the same page`() {
        val screen = locate("$main/setup/ChildNoticeActivity.kt").readText()
        assertTrue(screen.contains("note = if (pages === approved) null else getString(R.string.child_notice_draft)"))
        assertTrue(screen.contains("onOtherLanguage = { inEnglish = !inEnglish }"))
        val layout = locate("$main/ui/disclosure/DisclosureScreen.kt").readText()
        assertTrue(layout.contains("copy.note?.let { Paragraph(") && layout.contains("onClick = onOtherLanguage"))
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

    /** The numbers in [text], in any script's digits, in ascending order: word order differs between languages. */
    private fun numbers(text: String): List<Int> =
        Regex("\\p{Nd}+").findAll(text).map { it.value.toInt() }.sorted().toList()

    private fun sha256(text: String): String =
        MessageDigest.getInstance("SHA-256").digest(text.toByteArray()).joinToString("") { "%02x".format(it) }

    private fun locate(path: String): File =
        listOf(File(path), File("app/$path"), File("apps/child-android/app/$path")).first { it.exists() }
}
