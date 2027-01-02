package com.familyshield.agent.ui.home

import com.familyshield.agent.network.dto.RoutineDto
import com.familyshield.agent.network.dto.RuleSetDto
import com.familyshield.agent.network.dto.ScreenTimeRuleDto
import java.io.File
import java.time.ZoneOffset
import java.time.ZonedDateTime
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * Issue #1179 (C-01 Child home + C-01-RTL): pure JVM tests covering G5 shared time-left ring
 * formula, F7 adults-name formatting (EN + AR), next routine + bedtime, G10 pending-request
 * age-out, calm SOS invariant, feature-switch fallback, and EN/AR string parity.
 */
class ChildHomePolicyTest {

    private val wedAfternoon = ZonedDateTime.of(2026, 11, 25, 15, 18, 0, 0, ZoneOffset.UTC)
    private val satAfternoon = ZonedDateTime.of(2026, 11, 28, 15, 0, 0, 0, ZoneOffset.UTC)

    @Test
    fun `G5 timeBudget uses weekday limit on Wednesday and adds local today bonus`() {
        val rules = RuleSetDto(
            screenTime = ScreenTimeRuleDto(dailyLimitMinutes = 120, weekendLimitMinutes = 180),
        )
        val budget = ChildHomePolicy.timeBudget(
            ruleSet = rules,
            now = wedAfternoon,
            minutesUsedToday = mapOf("a" to 50, "b" to 30),
            localBonusMinutes = 30,
        )
        assertEquals(150, budget.effectiveLimitMinutes)
        assertEquals(80, budget.usedMinutes)
        assertEquals(70, budget.remainingMinutes)
        assertEquals(70f / 150f, budget.remainingFraction, 0.001f)
    }

    @Test
    fun `G5 timeBudget uses weekend limit on Saturday when above zero`() {
        val rules = RuleSetDto(
            screenTime = ScreenTimeRuleDto(dailyLimitMinutes = 120, weekendLimitMinutes = 180),
        )
        val budget = ChildHomePolicy.timeBudget(
            ruleSet = rules,
            now = satAfternoon,
            minutesUsedToday = mapOf("a" to 60),
            localBonusMinutes = 0,
        )
        assertEquals(180, budget.effectiveLimitMinutes)
        assertEquals(120, budget.remainingMinutes)
    }

    @Test
    fun `timeBudget returns null limit when dailyLimitMinutes is zero`() {
        val budget = ChildHomePolicy.timeBudget(
            ruleSet = RuleSetDto(screenTime = ScreenTimeRuleDto(dailyLimitMinutes = 0)),
            now = wedAfternoon,
            minutesUsedToday = mapOf("a" to 25),
            localBonusMinutes = 0,
        )
        assertNull(budget.effectiveLimitMinutes)
        assertNull(budget.remainingMinutes)
        assertEquals(25, budget.usedMinutes)
    }

    @Test
    fun `timeBudget treats 1440 as no daily limit while keeping weekday and weekend independent (#1577)`() {
        // Mutant: returning 1440 as effectiveLimitMinutes instead of null shows "24 h left" on Child Home;
        // dropping weekend/weekday independence loses the finite limit on the other half of the week.
        val weekendNoLimit = RuleSetDto(
            screenTime = ScreenTimeRuleDto(dailyLimitMinutes = 120, weekendLimitMinutes = 1440),
        )
        val satBudget = ChildHomePolicy.timeBudget(weekendNoLimit, satAfternoon, mapOf("a" to 40), localBonusMinutes = 0)
        assertNull("Weekend 1440 must show No limit (null), never 24 h left", satBudget.effectiveLimitMinutes)
        assertNull(satBudget.remainingMinutes)
        assertEquals(40, satBudget.usedMinutes)

        val wedBudget = ChildHomePolicy.timeBudget(weekendNoLimit, wedAfternoon, mapOf("a" to 40), localBonusMinutes = 0)
        assertEquals("Weekday 120 must stay active when weekend is 1440", 120, wedBudget.effectiveLimitMinutes)
        assertEquals(80, wedBudget.remainingMinutes)

        val weekdayNoLimit = RuleSetDto(
            screenTime = ScreenTimeRuleDto(dailyLimitMinutes = 1440, weekendLimitMinutes = 180),
        )
        val wedUnlimited = ChildHomePolicy.timeBudget(weekdayNoLimit, wedAfternoon, mapOf("a" to 40), localBonusMinutes = 0)
        assertNull("Weekday 1440 must show No limit (null)", wedUnlimited.effectiveLimitMinutes)
        val satFinite = ChildHomePolicy.timeBudget(weekdayNoLimit, satAfternoon, mapOf("a" to 40), localBonusMinutes = 0)
        assertEquals("Weekend 180 must stay active when weekday is 1440", 180, satFinite.effectiveLimitMinutes)

        val restOfTodayBonus = ChildHomePolicy.timeBudget(weekendNoLimit, wedAfternoon, mapOf("a" to 40), localBonusMinutes = 1440)
        assertNull("Rest-of-today 1440 bonus must show No limit (null)", restOfTodayBonus.effectiveLimitMinutes)
    }

    @Test
    fun `F7 AdultsNameFormatter follows Arabic Bureau 7191839045 rules for 0, 1, 2, 3, and 4+ adults`() {
        assertEquals("أهلي", AdultsNameFormatter.format(emptyList(), "أهلي", isArabic = true))
        assertEquals("\u2068سارة\u2069", AdultsNameFormatter.format(listOf("سارة"), "أهلي", isArabic = true))
        assertEquals(
            "\u2068سارة\u2069 و\u2068عمر\u2069",
            AdultsNameFormatter.format(listOf("سارة", "عمر"), "أهلي", isArabic = true),
        )
        assertEquals(
            "\u2068سارة\u2069 و\u2068عمر\u2069 و\u2068خالد\u2069",
            AdultsNameFormatter.format(listOf("سارة", "عمر", "خالد"), "أهلي", isArabic = true),
        )
        // Claude lead (#1191 7197409788): 4+ adults fall back to generic form so no adult is silently dropped.
        assertEquals(
            "أهلي",
            AdultsNameFormatter.format(listOf("سارة", "عمر", "خالد", "نور"), "أهلي", isArabic = true),
        )
        assertEquals(
            "my parents",
            AdultsNameFormatter.format(listOf("Sarah", "Omar", "Khaled", "Noor"), "my parents", isArabic = false),
        )
        assertEquals(
            "\u2068Sarah\u2069 and \u2068Omar\u2069",
            AdultsNameFormatter.format(listOf("Sarah", "Omar"), "my parents", isArabic = false),
        )
        assertEquals(
            "\u2068Sarah\u2069, \u2068Omar\u2069 and \u2068Khaled\u2069",
            AdultsNameFormatter.format(listOf("Sarah", "Omar", "Khaled"), "my parents", isArabic = false),
        )
    }

    @Test
    fun `nextRoutine picks soonest upcoming routine today and bedtimeStart hides disabled window`() {
        val rules = RuleSetDto(
            screenTime = ScreenTimeRuleDto(bedtimeStart = "21:30", bedtimeEnd = "07:00"),
            routines = listOf(
                RoutineDto(id = "r1", name = "Dinner", startTime = "18:00", endTime = "19:00", days = listOf(3)),
                RoutineDto(id = "r2", name = "Homework", startTime = "16:00", endTime = "17:00", days = listOf(3)),
            ),
        )
        val next = ChildHomePolicy.nextRoutine(rules, wedAfternoon)
        assertNotNull(next)
        assertEquals("Homework", next!!.name)
        assertEquals("16:00", next.startHhMm)
        assertEquals(42, next.startsInMinutes)
        assertEquals("21:30", ChildHomePolicy.bedtimeStart(rules))

        val disabled = RuleSetDto(screenTime = ScreenTimeRuleDto(bedtimeStart = "00:00", bedtimeEnd = "00:00"))
        assertNull(ChildHomePolicy.bedtimeStart(disabled))
    }

    @Test
    fun `G10 pendingStatus waits under 2 hours and ages out to NO_ANSWER_YET after 2 hours`() {
        val sentAt = 1_000_000L
        val req = PendingChildRequest(requestType = "time", minutes = 15, appLabel = null, sentAtMs = sentAt)
        assertEquals(PendingRequestStatus.WAITING, ChildHomePolicy.pendingStatus(req, sentAt + 60_000L))
        assertEquals(
            PendingRequestStatus.NO_ANSWER_YET,
            ChildHomePolicy.pendingStatus(req, sentAt + ChildHomePolicy.PENDING_AGE_OUT_MS),
        )
        assertEquals(PendingRequestStatus.NONE, ChildHomePolicy.pendingStatus(null, sentAt))
    }

    @Test
    fun `G5 B1 bonusMinutesForToday sums only today bonus_time grants and ignores yesterday and ruleSet aggregate`() {
        val yesterdayMs = wedAfternoon.minusDays(1).toInstant().toEpochMilli()
        val todayMorningMs = wedAfternoon.minusHours(3).toInstant().toEpochMilli()
        val todayEarlierMs = wedAfternoon.minusMinutes(20).toInstant().toEpochMilli()
        val decisions = listOf(
            ChildDecisionRecord(kind = "bonus_time", minutes = 45, timestampMs = yesterdayMs),
            ChildDecisionRecord(kind = "bonus_time", minutes = 15, timestampMs = todayMorningMs),
            ChildDecisionRecord(kind = "bonus_time", minutes = 30, timestampMs = todayEarlierMs),
            ChildDecisionRecord(kind = "rules_updated", minutes = 60, timestampMs = todayEarlierMs),
            ChildDecisionRecord(kind = "bonus_time", minutes = -10, timestampMs = todayEarlierMs),
        )
        assertEquals(45, ChildHomePolicy.bonusMinutesForToday(decisions, wedAfternoon))
        // Even if ruleSet carries a stale/unrelated aggregate, timeBudget uses only local today grants.
        val rules = RuleSetDto(
            screenTime = ScreenTimeRuleDto(dailyLimitMinutes = 120, weekendLimitMinutes = 180),
        )
        val nextDay = wedAfternoon.plusDays(1)
        assertEquals(0, ChildHomePolicy.bonusMinutesForToday(decisions, nextDay))
        val nextDayBudget = ChildHomePolicy.timeBudget(
            ruleSet = rules,
            now = nextDay,
            minutesUsedToday = mapOf("a" to 20),
            localBonusMinutes = ChildHomePolicy.bonusMinutesForToday(decisions, nextDay),
        )
        assertEquals(120, nextDayBudget.effectiveLimitMinutes)
        assertEquals(100, nextDayBudget.remainingMinutes)
    }

    @Test
    fun `B2 submitTimeRequest persists pending only on POST success and never latches on failure`() {
        val saved = mutableListOf<PendingChildRequest>()
        val failed = kotlinx.coroutines.runBlocking {
            ChildHomePolicy.submitTimeRequest(
                minutes = 30,
                nowMs = 1_700_000_000_000L,
                postRequest = { Result.failure(java.io.IOException("offline")) },
                persistPending = { saved += it },
            )
        }
        assertFalse("failed POST must return false", failed)
        assertTrue("failed POST must NEVER save PendingChildRequest", saved.isEmpty())

        val succeeded = kotlinx.coroutines.runBlocking {
            ChildHomePolicy.submitTimeRequest(
                minutes = 30,
                nowMs = 1_700_000_000_000L,
                postRequest = { Result.success(Unit) },
                persistPending = { saved += it },
            )
        }
        assertTrue("successful POST must return true", succeeded)
        assertEquals(1, saved.size)
        assertEquals("time", saved[0].requestType)
        assertEquals(30, saved[0].minutes)
        assertEquals(1_700_000_000_000L, saved[0].sentAtMs)

        // #1577: 60 minutes (+1 h) is accepted and emitted verbatim; unsupported 45 falls back to 15.
        // Mutant: keeping `if (minutes == 30) 30 else 15` coerces 60 down to 15.
        val posted = mutableListOf<Int>()
        val ok60 = kotlinx.coroutines.runBlocking {
            ChildHomePolicy.submitTimeRequest(
                minutes = 60,
                nowMs = 1_700_000_000_100L,
                postRequest = { mins ->
                    posted += mins
                    Result.success(Unit)
                },
                persistPending = { saved += it },
            )
        }
        assertTrue(ok60)
        assertEquals(listOf(60), posted)
        assertEquals(60, saved.last().minutes)

        val ok45 = kotlinx.coroutines.runBlocking {
            ChildHomePolicy.submitTimeRequest(
                minutes = 45,
                nowMs = 1_700_000_000_200L,
                postRequest = { mins ->
                    posted += mins
                    Result.success(Unit)
                },
                persistPending = { saved += it },
            )
        }
        assertTrue(ok45)
        assertEquals(listOf(60, 15), posted)
        assertEquals(15, saved.last().minutes)
    }

    @Test
    fun `a long name is shortened, the word SOS never`() {
        // Mutants: cut the end of the label (Urdu and Turkish order), leave an isolate open, cut although it fits, the whole name when nothing fits.
        val name = AdultsNameFormatter.firstStrongIsolate("Abdulrahman Alexander Montgomery")
        for (pattern in listOf("Send SOS to %s", "%s کو SOS بھیجیں", "إرسال استغاثة إلى %s", "SOS gönder: %s")) {
            val label = pattern.format(name)
            assertEquals(label, ChildHomePolicy.sosLabelThatFits(label, name) { true })
            val shown = ChildHomePolicy.sosLabelThatFits(label, name) { it.length <= label.length - 10 }
            assertTrue(shown, shown.length <= label.length - 10 && shown.contains("Abdulrahman…".take(5)) && shown.contains("…"))
            for (part in pattern.split("%s")) assertTrue(shown, shown.contains(part))
            assertEquals(shown.count { it == '\u2068' }, shown.count { it == '\u2069' })
            val shortest = ChildHomePolicy.sosLabelThatFits(label, name) { false }
            assertEquals("nothing fits: the shortest name", pattern.format("\u2068A…\u2069"), shortest)
        }
    }

    @Test
    fun `the SOS button takes a third line only when its own words need it, and then no fourth`() {
        // Mutants: the whole name when two lines are too few (six lines on a narrow Arabic phone); one letter of the
        // name although the third line has room.
        val name = AdultsNameFormatter.firstStrongIsolate("Abdulrahman Alexander Montgomery")
        val label = "Send SOS to $name"
        fun lines(width: Int) = { text: String -> (text.length + width - 1) / width }
        val two = ChildHomePolicy.sosLabelInFewestLines(label, name, lines(12))
        assertEquals(2, lines(12)(two))
        val three = ChildHomePolicy.sosLabelInFewestLines(label, name, lines(7))
        assertEquals("the words alone need three lines of seven", 3, lines(7)(three))
        assertEquals("the third line is used", 21, three.length)
        assertTrue(three, three.startsWith("Send SOS to "))
    }

    @Test
    fun `two or three adults are never cut inside the word between them`() {
        // Mutants: cut anywhere ("Ali a…", Codex, osra#2606); "Ali and …" with no letter of the next name.
        val adults = listOf("Ali", "MontgomeryFitzgerald", "Sara")
        for (arabic in listOf(false, true)) for (count in 2..3) {
            val names = AdultsNameFormatter.format(adults.take(count), "", arabic)
            val label = (if (arabic) "إرسال استغاثة إلى " else "Send SOS to ") + names
            val joining = if (arabic) " و" else if (count == 3) ", " else " and "
            val seen = mutableSetOf<String>()
            for (width in 1..40) {
                val shown = ChildHomePolicy.sosLabelInFewestLines(label, names) { (it.length + width - 1) / width }
                if (shown == label) continue
                assertEquals(shown, shown.count { it == '\u2068' }, shown.count { it == '\u2069' })
                assertTrue("the ellipsis belongs to a name: $shown", shown.endsWith("…\u2069"))
                val kept = shown.removePrefix(label.removeSuffix(names)).replace("\u2068", "").replace("\u2069", "").removeSuffix("…")
                seen += kept
                val parts = kept.split(joining, if (arabic) " و" else " and ")
                assertTrue("width $width: $kept", parts.withIndex().all { (i, part) -> part.isNotEmpty() && adults[i].startsWith(part) })
            }
            assertTrue("$seen", "Ali" in seen && seen.any { it.startsWith("Ali${joining}M") })
        }
    }

    @Test
    fun `a parent's name made of symbols is shortened too, at whole characters`() {
        // Mutants: count only letters and digits as a name (Codex, osra#2595: six lines); cut inside an emoji;
        // take a lone ellipsis for the name when it fits (Codex, osra#2606, width 8).
        fun lines(text: String) = (text.length + 6) / 7
        for (character in listOf("❤", "❤\uFE0F", "\uD83D\uDC69")) for (plain in listOf(character.repeat(24), character + " Abdulrahman Alexander Montgomery")) {
            val name = AdultsNameFormatter.firstStrongIsolate(plain)
            val shown = ChildHomePolicy.sosLabelInFewestLines("Send SOS to $name", name, ::lines)
            assertEquals(shown, 3, lines(shown))
            assertTrue(shown, shown.startsWith("Send SOS to \u2068$character") && shown.endsWith("…\u2069"))
            if (plain.endsWith(character)) for (width in 1..24) {
                val cut = ChildHomePolicy.sosLabelInFewestLines("Send SOS to $name", name) { (it.length + width - 1) / width }
                    .removePrefix("Send SOS to \u2068").removeSuffix("\u2069").removeSuffix("…")
                assertEquals("whole characters at width $width", 0, cut.length % character.length)
                assertTrue("a name, not only an ellipsis, at width $width", cut.startsWith(character))
            }
        }
    }

    @Test
    fun `a tile keeps an adult's name whole unless a word breaks or it has more than four lines`() {
        // Mutants: ignore a break inside a word (lead, A33: "Montgomery-Fitzg / er"); shorten names that fit; no line limit.
        fun wrap(width: Int): (String) -> List<Int> = { text ->
            val ends = mutableListOf<Int>()
            var start = 0
            while (text.length - start > width) {
                val space = text.lastIndexOfAny(charArrayOf(' ', '-'), start + width - 1)
                start = if (space > start) space + 1 else start + width
                ends += start
            }
            ends + text.length
        }
        fun shown(plain: String, width: Int): String {
            val name = AdultsNameFormatter.firstStrongIsolate(plain)
            return ChildHomePolicy.tileTitleThatFits("What $name can see", name, wrap(width))
        }
        fun whole(plain: String) = "What \u2068$plain\u2069 can see"
        assertEquals("fits", whole("Mohammed and Fatima"), shown("Mohammed and Fatima", 16))
        val long = "Abdulrahman Alexander Montgomeryfitzgerald"
        val cut = shown(long, 18)
        assertTrue(cut, cut.startsWith("What \u2068Abdulrahman Alexander Mont") && cut.endsWith("…\u2069 can see"))
        val ends = wrap(18)(cut)
        assertTrue(cut, ends.size <= 4 && ends.dropLast(1).none { cut[it - 1].isLetter() && cut[it].isLetter() })
        // Arabic drawing, 31 Dec: "…" and "؟" stood alone on the last line.
        val name = AdultsNameFormatter.firstStrongIsolate("Abdulrahman")
        val question = ChildHomePolicy.tileTitleThatFits("What sees $name؟", name, wrap(12))
        assertTrue(question, wrap(12)(question).dropLast(1).none { question.drop(it).trimStart('\u2069').first() in "…؟" })
        assertTrue("too many lines", wrap(12)(shown("Ann Bea Cat Dora Eva Fay Gina Hope Ida Jane Kim", 12)).size <= 4)
    }

    @Test
    fun `tab words shrink only as far as they must, never below normal size`() {
        // Mutants: no lower limit, start above 1.3, shrink although everything fits, grow small text.
        assertEquals(1.3f, ChildHomePolicy.tabLabelScale(2f) { true })
        assertEquals(1.15f, ChildHomePolicy.tabLabelScale(1.15f) { true })
        assertEquals(1.1f, ChildHomePolicy.tabLabelScale(2f) { it <= 1.101f }, 0.011f)
        assertEquals("cut by an ellipsis then", 1f, ChildHomePolicy.tabLabelScale(2f) { false })
        assertEquals("small text stays small", 0.85f, ChildHomePolicy.tabLabelScale(0.85f) { false })
    }

    @Test
    fun `C-01 screen uses calm SOS row, keeps legacy fallback, and has EN-AR parity`() {
        val root = findAppSrcRoot()
        val screen = File(root, "java/com/familyshield/agent/ui/home/ChildHomeScreen.kt").readText()
        val activity = File(root, "java/com/familyshield/agent/setup/PairingActivity.kt").readText()
        val enStrings = File(root, "res/values/strings.xml").readText()
        val arStrings = File(root, "res/values-ar/strings.xml").readText()

        val activityCode = activity.lineSequence()
            .filterNot { it.trimStart().startsWith("//") || it.trimStart().startsWith("*") }
            .joinToString("\n")
        assertFalse("C-01 must never draw a red danger SOS button", screen.contains("palette.danger"))
        assertFalse("B1: PairingActivity must never call bonusMinutesTodaySnapshot", activityCode.contains("bonusMinutesTodaySnapshot"))
        assertFalse("B1: PairingActivity code must never read bonusMinutesToday", activityCode.contains("bonusMinutesToday"))
        assertTrue("B1: PairingActivity must sum today bonus from decisions", activityCode.contains("ChildHomePolicy.bonusMinutesForToday("))
        assertTrue("B2: PairingActivity must route time requests through submitTimeRequest", activityCode.contains("ChildHomePolicy.submitTimeRequest("))
        assertTrue("PairingActivity must keep C-01 behind ChildUxFlags fallback", activity.contains("ChildUxFlags.c01ChildHomeEnabled"))
        assertTrue("PairingActivity must keep legacy setup/status reachable", activity.contains("forceLegacyStatusView = true"))

        for (key in listOf(
            "c01_tab_today",
            "c01_tab_requests",
            "c01_tab_messages",
            "c01_time_left_today",
            "c01_used_of_limit",
            "c01_ask_more_time",
            "c01_what_adults_see",
            "c01_my_activity",
            "c01_send_sos",
            "c01_call_parent",
            "c01_waiting_reply",
            "c01_request_failed",
            "c01_request_60_min",
            "c01_pending_time_title_1h",
            "c01_no_daily_limit",
            "c02_rules_daily_limit_no_limit",
        )) {
            assertTrue("EN strings missing $key", enStrings.contains("name=\"$key\""))
            assertTrue("AR strings missing $key", arStrings.contains("name=\"$key\""))
        }
        // Arabic Bureau 7191839045 + 7197357265 core lines:
        assertTrue(arStrings.contains("يومي"))
        assertTrue(arStrings.contains("الطلبات"))
        assertTrue(arStrings.contains("الرسائل"))
        assertTrue(arStrings.contains("المتبقي اليوم: %1\$s"))
        assertTrue(arStrings.contains("المستخدَم: %1\$s · الحد: %2\$s"))
        assertTrue(arStrings.contains("المستخدَم اليوم: %1\$s"))
        assertTrue(arStrings.contains("الوقت المتبقي قبل قفل الشاشة: %1\$s"))
        assertTrue(arStrings.contains("التالي: %1\$s %2\$s · الوقت المتبقي: %3\$s"))
        assertTrue(arStrings.contains("المتبقي بالدقائق"))
        assertFalse(arStrings.contains("الدقائق المتبقية"))
        assertTrue(arStrings.contains("إرسال استغاثة إلى %1\$s"))
        assertTrue(arStrings.contains("الاتصال بأهلي"))
        assertTrue(arStrings.contains("ما الذي يُعرض على %1\$s؟"))
        assertTrue(screen.contains("ChildHomePolicy.shouldShowRingCaption(density.fontScale)"))
    }

    @Test
    fun `Arabic C-01 minutes, hours, pending, and bonus strings format with Western digits only and ring caption hides above 1_3x`() {
        // Mutant A: keep `%1$d` in `c01_minutes` / `c01_hours` / `c01_pending_time_title` / `c01_decision_bonus_*`
        // or format integers under the active Arabic locale -> Arabic-Indic digits (`٤٢`, `٧٨`, `١٢٠`, `١٥`) appear.
        // Mutant B: render `c01_ring_unit_min` unconditionally at 2.0x text scale -> caption collides inside the 96 dp ring.
        val root = findAppSrcRoot()
        val enDoc = javax.xml.parsers.DocumentBuilderFactory.newInstance().newDocumentBuilder()
            .parse(File(root, "res/values/strings.xml"))
        val arDoc = javax.xml.parsers.DocumentBuilderFactory.newInstance().newDocumentBuilder()
            .parse(File(root, "res/values-ar/strings.xml"))
        val activityCode = File(root, "java/com/familyshield/agent/setup/PairingActivity.kt")
            .readText()
            .lineSequence()
            .filterNot { it.trimStart().startsWith("//") || it.trimStart().startsWith("*") }
            .joinToString("\n")

        fun collectC01Strings(doc: org.w3c.dom.Document): Map<String, String> {
            val out = LinkedHashMap<String, String>()
            val nodes = doc.getElementsByTagName("string")
            for (i in 0 until nodes.length) {
                val el = nodes.item(i) as org.w3c.dom.Element
                val name = el.getAttribute("name")
                if (name.startsWith("c01_")) out[name] = el.textContent
            }
            return out
        }

        fun collectC01Plurals(doc: org.w3c.dom.Document): Map<String, Map<String, String>> {
            val out = LinkedHashMap<String, Map<String, String>>()
            val nodes = doc.getElementsByTagName("plurals")
            for (i in 0 until nodes.length) {
                val el = nodes.item(i) as org.w3c.dom.Element
                val name = el.getAttribute("name")
                if (!name.startsWith("c01_")) continue
                val items = LinkedHashMap<String, String>()
                val itemNodes = el.getElementsByTagName("item")
                for (j in 0 until itemNodes.length) {
                    val item = itemNodes.item(j) as org.w3c.dom.Element
                    items[item.getAttribute("quantity")] = item.textContent
                }
                out[name] = items
            }
            return out
        }

        val enStrings = collectC01Strings(enDoc)
        val arStrings = collectC01Strings(arDoc)
        val enPlurals = collectC01Plurals(enDoc)
        val arPlurals = collectC01Plurals(arDoc)

        val intPlaceholder = Regex("%(\\d+\\$)?d")
        for ((k, v) in enStrings + arStrings) {
            assertFalse("c01 string $k must use %s with formatWesternInt, never %d: $v", intPlaceholder.containsMatchIn(v))
        }
        for ((k, map) in enPlurals + arPlurals) {
            for ((qty, v) in map) {
                assertFalse("c01 plural $k[$qty] must use %s with formatWesternInt, never %d: $v", intPlaceholder.containsMatchIn(v))
            }
        }

        assertEquals("المتبقي بالدقائق", arStrings["c01_ring_unit_min"])

        // Format under an Arabic locale that uses Arabic-Indic digits for `%d`, proving Western digits win.
        val arIndicLocale = java.util.Locale.forLanguageTag("ar-AE-u-nu-arab")
        val nonWesternDigits = Regex("[\\u0660-\\u0669\\u06F0-\\u06F9]")
        val defaultBefore = java.util.Locale.getDefault()
        try {
            java.util.Locale.setDefault(arIndicLocale)
            assertEquals("42", ChildHomePolicy.formatWesternInt(42))

            val arMinutes = arPlurals.getValue("c01_minutes")
            for ((qty, sample) in listOf("zero" to 0, "one" to 1, "two" to 2, "few" to 5, "many" to 42, "other" to 120)) {
                val formatted = String.format(arIndicLocale, arMinutes.getValue(qty), ChildHomePolicy.formatWesternInt(sample))
                assertFalse("Arabic minutes [$qty=$sample] must contain no Arabic-Indic digits: $formatted", nonWesternDigits.containsMatchIn(formatted))
            }
            assertEquals("42 دقيقة", String.format(arIndicLocale, arMinutes.getValue("many"), ChildHomePolicy.formatWesternInt(42)))
            assertEquals("120 دقيقة", String.format(arIndicLocale, arMinutes.getValue("other"), ChildHomePolicy.formatWesternInt(120)))

            val arHours = arPlurals.getValue("c01_hours")
            for ((qty, sample) in listOf("zero" to 0, "one" to 1, "two" to 2, "few" to 4, "many" to 12, "other" to 100)) {
                val formatted = String.format(arIndicLocale, arHours.getValue(qty), ChildHomePolicy.formatWesternInt(sample))
                assertFalse("Arabic hours [$qty=$sample] must contain no Arabic-Indic digits: $formatted", nonWesternDigits.containsMatchIn(formatted))
            }

            val pendingFormatted = String.format(
                arIndicLocale,
                arStrings.getValue("c01_pending_time_title"),
                ChildHomePolicy.formatWesternInt(15),
            )
            assertEquals("طلبك: 15 دقيقة إضافية من وقت الشاشة", pendingFormatted)
            assertFalse(nonWesternDigits.containsMatchIn(pendingFormatted))

            val bonusNamed = String.format(
                arIndicLocale,
                arStrings.getValue("c01_decision_bonus_named"),
                ChildHomePolicy.formatWesternInt(30),
                "سارة",
            )
            assertEquals("30 دقيقة إضافية من سارة", bonusNamed)
            assertFalse(nonWesternDigits.containsMatchIn(bonusNamed))

            val bonusUnnamed = String.format(
                arIndicLocale,
                arStrings.getValue("c01_decision_bonus_unnamed"),
                ChildHomePolicy.formatWesternInt(15),
            )
            assertEquals("15 دقيقة إضافية من وقت الشاشة", bonusUnnamed)
            assertFalse(nonWesternDigits.containsMatchIn(bonusUnnamed))
        } finally {
            java.util.Locale.setDefault(defaultBefore)
        }

        // PairingActivity wiring checks for Western-digit formatting at all 5 call sites
        // (#1710: duration plural formatting is delegated to shared TimeRequestReplyNotice.formatDuration):
        val noticeHelperCode = File(
            root,
            "java/com/familyshield/agent/enforcement/TimeRequestReplyNotice.kt",
        ).readText(Charsets.UTF_8)
        assertTrue(activityCode.contains("TimeRequestReplyNotice.formatDuration(this, totalMinutes)"))
        assertTrue(noticeHelperCode.contains("res.getQuantityString(R.plurals.c01_hours, hours, hoursWestern)"))
        assertTrue(noticeHelperCode.contains("res.getQuantityString(R.plurals.c01_minutes, mins, minsWestern)"))
        assertTrue(activityCode.contains("R.string.c01_pending_time_title,\n                com.familyshield.agent.ui.home.ChildHomePolicy.formatWesternInt("))
        assertTrue(activityCode.contains("R.string.c01_decision_bonus_named,\n                            minsWestern,"))
        assertTrue(activityCode.contains("getString(R.string.c01_decision_bonus_unnamed, minsWestern)"))

        // Ring caption visibility threshold (~1.3x text scale):
        assertTrue(ChildHomePolicy.shouldShowRingCaption(1.0f))
        assertTrue(ChildHomePolicy.shouldShowRingCaption(1.3f))
        assertFalse(ChildHomePolicy.shouldShowRingCaption(1.31f))
        assertFalse(ChildHomePolicy.shouldShowRingCaption(2.0f))
    }

    @Test
    fun `daily budget counts all screen-on time including OSRA Home, launcher, SystemUI and Settings and agrees with RuleEngine (#1442)`() {
        // Mutant (#1442, supersedes #1283): excluding OSRA Home, launcher, SystemUI, or Settings
        // drops usedMinutes from 100 to 45 and leaves remainingMinutes frozen while sitting on OSRA Home.
        val rules = RuleSetDto(
            screenTime = ScreenTimeRuleDto(dailyLimitMinutes = 180, weekendLimitMinutes = 180),
        )
        val usage = mapOf(
            com.familyshield.agent.enforcement.EssentialPackages.SCREEN_ON_HOME_BUCKET to 15,
            "com.sec.android.app.launcher" to 20,
            "com.android.systemui" to 10,
            "com.android.settings" to 10,
            "com.whatsapp" to 20,
            "com.android.chrome" to 25,
        )
        val budget = ChildHomePolicy.timeBudget(
            ruleSet = rules,
            now = wedAfternoon,
            minutesUsedToday = usage,
            localBonusMinutes = 0,
        )
        assertEquals(100, budget.usedMinutes)
        assertEquals(80, budget.remainingMinutes)

        // UsageStatsManager backfill guard still never skips real apps.
        assertFalse(com.familyshield.agent.enforcement.EssentialPackages.isExcludedFromDailyBudget("com.android.chrome"))
        assertFalse(com.familyshield.agent.enforcement.EssentialPackages.isExcludedFromDailyBudget("com.google.android.youtube"))
        assertFalse(com.familyshield.agent.enforcement.EssentialPackages.isExcludedFromDailyBudget("com.android.vending"))
        assertFalse(com.familyshield.agent.enforcement.EssentialPackages.isExcludedFromDailyBudget("com.whatsapp"))
    }

    private fun findAppSrcRoot(): File {
        var dir = File(System.getProperty("user.dir") ?: ".")
        repeat(5) {
            val candidate = File(dir, "src/main")
            if (candidate.isDirectory) return candidate
            val nested = File(dir, "app/src/main")
            if (nested.isDirectory) return nested
            dir = dir.parentFile ?: return candidate
        }
        return File("src/main")
    }
}
