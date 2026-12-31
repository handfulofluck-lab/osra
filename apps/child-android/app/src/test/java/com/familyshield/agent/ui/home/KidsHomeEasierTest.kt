package com.familyshield.agent.ui.home

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File

/**
 * The child's home and "Ask for more time" screens, redrawn for children (Karim, 24 Dec 2026).
 *
 * Mutants:
 * - M1: drop the time comparison from `isAnswerTo` -> extra time given before the request reads as its answer.
 * - M2: return a fixed 48 sp from `ringNumberSp` -> "1380" at 1.3x text runs past the ring and reads "138".
 * - M3: send from an amount tile again -> `only the Send button sends a request` fails.
 * - M4: move SOS below Parent settings, or shrink it -> `SOS keeps its place and size` fails.
 * - M5: stop reading the routine sentence to TalkBack -> `the picture signs still say the whole sentence` fails.
 * - M6: show the caption at any width, or drop the sentence that replaces it -> `the child always reads that ...` fails.
 * - M7: drop the group around the tabs, the role of the "Finish setup" row or the merge of an activity row ->
 *   `TalkBack hears what each part is` fails.
 */
class KidsHomeEasierTest {

    private val screen = source("src/main/java/com/familyshield/agent/ui/home/ChildHomeScreen.kt")

    @Test
    fun `an answer belongs to the request only when it came after it`() {
        assertTrue(ChildHomePolicy.isAnswerTo(requestSentAtMs = 1_000L, answerAtMs = 1_500L))
        assertFalse("older extra time is not the answer", ChildHomePolicy.isAnswerTo(1_000L, 999L))
        assertFalse("no request, no answer", ChildHomePolicy.isAnswerTo(null, 1_500L))
    }

    @Test
    fun `the ring number is large and never wider than the ring`() {
        assertEquals(48f, ChildHomePolicy.ringNumberSp("45", 1f), 0.01f)
        // Direction marks around the number are not digits.
        assertEquals(48f, ChildHomePolicy.ringNumberSp("\u206645\u2069", 1f), 0.01f)
        for (number in listOf("0", "45", "138", "1380")) {
            for (scale in listOf(0.85f, 1f, 1.3f, 1.5f, 2f)) {
                val widthDp = number.length * 0.7f * ChildHomePolicy.ringNumberSp(number, scale) * scale
                assertTrue("$number at $scale is $widthDp dp wide", widthDp <= 120.01f)
            }
        }
    }

    @Test
    fun `only the Send button sends a request`() {
        val requests = screen.functionBody("private fun RequestsTabContent(")
        assertEquals(1, Regex("""onRequestMoreTime\(""").findAll(requests).count())
        assertTrue(requests.substringAfterLast("    Button(").contains("onRequestMoreTime(option.minutes)"))
        assertTrue("tiles only select", requests.contains("onClick = { if (!sending) onSelectMinutes(item.minutes) }"))
        assertTrue(
            "one request at a time",
            requests.contains("if (copy.pendingIsWaiting || copy.requestOptions.isEmpty()) return"),
        )
    }

    @Test
    fun `SOS keeps its place and size`() {
        val today = screen.functionBody("private fun TodayTabContent(")
        val tiles = today.indexOf("onClick = onOpenActivity")
        val sos = today.indexOf("if (showSos) SosRow(label = copy.sendSosLabel, shape = controlShape, page = page, onClick = onSendSos)")
        val parent = today.indexOf("onClick = onOpenParentSettings")
        assertTrue("SOS sits under the cards and above Parent settings", tiles in 0 until sos && sos < parent)
        val button = screen.functionBody("private fun SosRow(")
        assertTrue(button.contains(".fillMaxWidth()") && button.contains(".heightIn(min = 48.dp)"))
        assertFalse("SOS on home stays calm (F5)", screen.contains("palette.danger") || screen.contains("R.drawable.ic_sos)"))
    }

    @Test
    fun `the third step says what is awaited until the answer brings its own words`() {
        // Mutants: drop the fallback, or the text in the copy -> the third circle has no words again.
        val requests = screen.functionBody("private fun RequestsTabContent(")
        assertTrue(requests.contains("answerLabel = timeAnswer?.amountLabel ?: copy.requestAnswerLabel,"))
        val pairing = source("src/main/java/com/familyshield/agent/setup/PairingActivity.kt")
        assertTrue(pairing.contains("requestAnswerLabel = getString(R.string.c01_step_answer),"))
    }

    @Test
    fun `no name breaks inside a word because something stands beside it`() {
        // Mutants: put the time, the tick or the "Done" badge beside the words again at large text.
        assertTrue(screen.contains("ActivityRow(item, stacked = fontScale >= LARGE_TEXT_SCALE)"))
        val row = screen.functionBody("private fun ActivityRow(").substringAfter("if (stacked) {").substringBefore("} else {")
        assertTrue("the time stands below the name", row.contains("Column(") && row.indexOf("name(") < row.indexOf("time()"))
        val ask = source("src/main/java/com/familyshield/agent/ui/request/AskParentScreen.kt").functionBody("fun AskParentScreen(")
        assertTrue(ask.substringAfter("modifier = Modifier.weight(1f),").substringBefore("onClick").contains("checkAboveText = true"))
        val list = source("src/main/java/com/familyshield/agent/ui/pairing/OnboardingWelcomeAndStepsScreen.kt")
            .functionBody("fun OnboardingChecklistScreen(")
        assertTrue(list.contains("val largeText = LocalDensity.current.fontScale >= LARGE_TEXT_FONT_SCALE_THRESHOLD"))
        assertTrue(list.contains("if (largeText) {"))
        assertTrue(list.substringAfter("if (largeText) {").substringBefore("} else {").contains("ChecklistRowTitle(row, Modifier.fillMaxWidth())"))
    }

    @Test
    fun `with large text SOS stands above the tabs, once, and only on Today`() {
        // Mutants: drop the scale check, pin it at every size, draw it twice, pin it under the tabs.
        val home = screen.functionBody("fun ChildHomeScreen(")
        assertTrue(home.contains("val sosStaysInView = fontScale >= LARGE_TEXT_SCALE"))
        assertTrue(screen.contains("private const val LARGE_TEXT_SCALE = 1.5f"))
        assertTrue("never both", home.contains("showSos = !sosStaysInView,"))
        val scroll = home.indexOf(".verticalScroll(")
        val pinned = home.indexOf("if (sosStaysInView && activeTab == ChildHomeTab.TODAY) {")
        assertTrue("outside the scrolling page, above the tabs", scroll in 0 until pinned && pinned < home.indexOf("// Bottom 3-tab bar"))
        assertEquals("once on the page, once above the tabs", 1, Regex("""(?<!fun )PinnedSosRow\(""").findAll(home).count())
        assertEquals(0, Regex("""(?<!Pinned)SosRow\(""").findAll(home).count())
        assertEquals(1, Regex("""SosRow\(""").findAll(screen.functionBody("private fun TodayTabContent(")).count())
    }

    @Test
    fun `a parent's long name never squeezes See all`() {
        // Mutants: no weight on the name, no ellipsis, See all may wrap.
        val today = screen.functionBody("private fun TodayTabContent(")
        val name = today.substringAfter("text = copy.latestSectionLabel,").substringBefore("style =")
        assertTrue(name.contains("Modifier.weight(1f)") && name.contains("maxLines = 2") && name.contains("TextOverflow.Ellipsis"))
        assertTrue(today.contains("Text(text = copy.seeAllLabel, color = palette.primary, maxLines = 1, softWrap = false)"))
    }

    @Test
    fun `the picture signs still say the whole sentence`() {
        val today = screen.functionBody("private fun TodayTabContent(")
        assertTrue(today.contains("description = copy.nextRoutineLine"))
        assertTrue(today.contains("description = copy.timeLeftHeadline"))
        assertTrue(screen.contains("modifier.clearAndSetSemantics { contentDescription = description }"))
    }

    @Test
    fun `the child always reads that the minutes are what is left`() {
        assertTrue(ChildHomePolicy.ringCaptionFits(110f))
        assertFalse("runs into the ring", ChildHomePolicy.ringCaptionFits(110.1f))
        assertTrue(screen.functionBody("private fun ringCaptionFits(").contains("ChildHomePolicy.ringCaptionFits(widthPx / density.density)"))
        val instead = screen.substringAfter("if (!showCaption) {").substringBefore("color =")
        assertTrue("no caption, then the sentence", instead.contains("text = copy.timeLeftHeadline"))
    }

    @Test
    fun `every picture on the screen exists and none is red`() {
        val names = Regex("""R\.drawable\.(\w+)""").findAll(screen).map { it.groupValues[1] }.toSet()
        assertTrue(names.size > 10)
        for (name in names) {
            val xml = source("src/main/res/drawable/$name.xml")
            val colors = Regex("#[0-9A-Fa-f]{6,8}").findAll(xml).map { it.value }.toSet()
            assertEquals("$name is one plain shape the screen colours", setOf("#000000"), colors)
        }
    }

    @Test
    fun `TalkBack hears what each part is`() {
        val tabs = screen.substringBefore("BottomTabButton(").substringAfterLast("Row(")
        assertTrue("a tab is one of three", tabs.contains(".selectableGroup()"))
        val row = screen.functionBody("private fun NavigationListRow(")
        assertTrue("the row is a button", row.contains(".clickable(role = Role.Button, onClick = onClick)"))
        val activity = screen.functionBody("private fun ActivityRow(")
        assertTrue("an app is read with its time", activity.contains(".semantics(mergeDescendants = true) {}"))
        assertEquals("in both layouts", 2, Regex("modifier = together,?").findAll(activity).count())
    }

    private fun String.functionBody(signature: String): String {
        assertTrue("missing $signature", contains(signature))
        return substringAfter(signature).substringBefore("\n}\n")
    }

    private fun source(path: String): String =
        listOf(File(path), File("app/$path")).first(File::isFile).readText()
}
