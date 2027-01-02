package com.familyshield.agent

import java.io.File
import javax.xml.parsers.DocumentBuilderFactory
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import org.w3c.dom.Element

/**
 * #480: the lines Android itself shows for the agent (the Accessibility list, the device-admin sheet)
 * and the wipe notice on the pairing screen speak Arabic, exactly as Karim approved on 2026-10-31 06:20Z
 * (`arabic-review/2026-10-31-child-system-strings`, Q1–Q5; the block screen's window line, Q10, 15:30Z). Each line is pinned as a literal, so a
 * changed or missing translation turns this red.
 *
 * `app_name_ar` keeps no Arabic override on purpose. #1697 aligned Android's launcher name with iPhone:
 * `values/strings.xml` sets `app_name` = `OSRA Kids` and `values-ar/strings.xml` overrides `app_name` = `أسرة للأطفال`.
 *
 * As in `PairingStringsTest`, the resource merger is not on the JVM test classpath, so this reads the
 * two source files. How the sheets render on a phone needs a device.
 */
class ChildSystemStringsTest {

    private val english = strings("values/strings.xml")
    private val arabic = strings("values-ar/strings.xml")

    /** Approved Arabic system labels, line for line (#480, #1758, #1697). */
    private val approvedArabic = linkedMapOf(
        "app_name" to "أسرة للأطفال",
        "accessibility_service_label" to "أسرة للأطفال",
        "accessibility_description" to "يستخدم تطبيق أسرة للأطفال خدمة إمكانية الوصول لحظر التطبيقات وصفحات الويب، وتطبيق حدود وقت الشاشة، وحماية إعداداته، وفحص عمليات البحث، وفحص النصوص الظاهرة على الشاشة في تطبيقات المحادثة والتواصل والفيديو، ما لم يوقف أهلك هذا الفحص أو ذاك.",
        "device_admin_label" to "الرقابة الأبوية من تطبيق أسرة للأطفال",
        "device_admin_description" to "يتيح لتطبيق أسرة للأطفال قفل الجهاز، ويمنع إزالة التطبيق دون رمز PIN للوالدين.",
        "wipe_detected_notice" to "مُسحت بيانات تطبيق أسرة للأطفال على هذا الهاتف، لذلك لم يعد محميًا. اطلب من والدك أو والدتك إقرانه مرة أخرى.",
        // #473/#496, Q10 (Karim 2026-10-31 15:30Z): the block screen's window line.
        "block_window_line" to "محجوب بواسطة %1\$s حتى %2\$s",
        "block_window_bedtime" to "وقت النوم",
        "block_window_school" to "الساعات المدرسية",
    )

    @Test
    fun `each system line has an English source and an Arabic counterpart`() {
        approvedArabic.keys.forEach { key ->
            assertTrue("English '$key' is missing", english.containsKey(key))
            assertTrue("Arabic '$key' is missing", arabic.containsKey(key))
        }
    }

    @Test
    fun `the Arabic is exactly the approved wording`() {
        approvedArabic.forEach { (key, approved) ->
            assertEquals("'$key' differs from the approved Arabic", approved, arabic.getValue(key))
        }
    }

    @Test
    fun `the Arabic window line keeps both placeholders, in order`() {
        // A translation that drops or swaps %1$s / %2$s would crash String.format or name the time as the window.
        listOf(english, arabic).forEach { strings ->
            val line = strings.getValue("block_window_line")
            assertTrue("'$line' must name the window first", line.indexOf("%1\$s") in 0 until line.indexOf("%2\$s"))
        }
    }

    @Test
    fun `the launcher and system labels match the OSRA Kids rulings (#1697)`() {
        assertEquals("OSRA Kids", english.getValue("app_name"))
        assertEquals("OSRA Kids accessibility", english.getValue("accessibility_service_label"))
        assertEquals("OSRA Kids parental controls", english.getValue("device_admin_label"))
        assertEquals("أسرة للأطفال", arabic.getValue("app_name"))
        assertFalse("'app_name_ar' is a brand-name data string and should not be overridden in Arabic", arabic.containsKey("app_name_ar"))
        val fullEn = stringsFrom("src/full/res/values/full_update_strings.xml")
        val fullAr = stringsFrom("src/full/res/values-ar/full_update_strings.xml")
        assertEquals("OSRA Kids app updates", fullEn.getValue("full_update_channel"))
        assertEquals("تحديثات تطبيق أسرة للأطفال", fullAr.getValue("full_update_channel"))
        // #1697 + #1767 carry-over: Arabic maker hints and accessibility fallback name «أسرة للأطفال».
        listOf(
            "oem_hint_xiaomi_battery",
            "oem_hint_xiaomi_overlay",
            "oem_hint_xiaomi_accessibility",
            "oem_hint_samsung_battery",
            "oem_hint_samsung_accessibility",
            "oem_hint_huawei_battery",
            "oem_hint_coloros_battery",
            "battery_list_hint",
            "battery_list_hint_samsung",
        ).forEach { key ->
            val v = arabic.getValue(key)
            assertTrue("Arabic '$key' must name «أسرة للأطفال»: $v", v.contains("«أسرة للأطفال»"))
            assertFalse("Arabic '$key' must not still say «OSRA»: $v", v.contains("«OSRA»"))
        }
        val a11yFallback = arabic.getValue("setup_accessibility_settings_unavailable")
        assertTrue(a11yFallback.contains("«أسرة للأطفال»") && a11yFallback.contains("«OSRA Kids»"))
    }

    /** ADR-0098. Android's own words in its Settings, android10-release to android14-release: All apps, Don't optimize, Done. */
    @Test
    fun `the battery list hint quotes the words that Android shows in that language`() {
        val words = mapOf(
            "" to listOf("All apps", "Don't optimize", "Done"),
            "-ar" to listOf("جميع التطبيقات", "أسرة للأطفال", "عدم تحسين", "تم"),
            "-fr" to listOf("Toutes les applis", "Ne pas optimiser", "Terminé"),
            "-tr" to listOf("Tüm uygulamalar", "Optimize etme", "Bitti"),
            "-ur" to listOf("سبھی ایپس", "بہترین مت بنائیں", "ہوگیا"),
            "-in" to listOf("Semua aplikasi", "Jangan optimalkan", "Selesai"),
            "-ms" to listOf("Semua apl", "Jangan optimumkan", "Selesai"),
        )
        words.forEach { (language, expected) ->
            val hint = stringsFrom("src/main/res/values$language/strings.xml").getValue("battery_list_hint").replace("\\", "")
            assertEquals(language, expected, Regex("[\"«](.+?)[\"»]").findAll(hint).map { it.groupValues[1].trim() }.toList())
        }
    }

    /** Samsung's own words, read from the Settings app of a Galaxy A33 (Android 16): All, Unrestricted. */
    @Test
    fun `the battery list hint for Samsung quotes the words that Samsung shows in that language`() {
        val words = mapOf(
            "" to listOf("All", "Unrestricted"),
            "-ar" to listOf("أسرة للأطفال", "الكل", "أسرة للأطفال", "غير مقيد"),
            "-fr" to listOf("Tout", "Non restreinte"),
            "-tr" to listOf("Tümü", "Kısıtlanmamış"),
            "-ur" to listOf("تمام", "غیر محدود کردہ"),
            "-in" to listOf("Semua", "Tidak dibatasi"),
            "-ms" to listOf("Semua", "Tidak terhad"),
        )
        words.forEach { (language, expected) ->
            val hint = stringsFrom("src/main/res/values$language/strings.xml").getValue("battery_list_hint_samsung").replace("\\", "")
            assertEquals(language, expected, Regex("[\"«](.+?)[\"»]").findAll(hint).map { it.groupValues[1].trim() }.toList())
        }
    }

    @Test
    fun `the Samsung leftover admin page names its buttons as they are written`() {
        for (language in listOf("", "-ar", "-fr", "-tr", "-in", "-ms", "-ur")) {
            val words = stringsFrom("src/main/res/values$language/strings.xml").mapValues { it.value.replace("\\", "") }
            val recovery = words.getValue("admin_stale_recovery")
            for (button in listOf("admin_stale_action", "setup_try_activate_again", "c05_grant_device_admin_button")) {
                assertTrue("values$language must name $button", recovery.contains(words.getValue(button)))
            }
        }
    }

    @Test
    fun `the block screen's Arabic is Karim's approved Q12, verbatim (#506)`() {
        // Karim approved all five at 16:28Z (quoted in full on this PR). Pinned as literals the way #487
        // and #502 pin theirs: a changed word, a dropped line or a partial translation turns this red, and
        // this pin is the only thing that would — nothing else reads `values-ar`.
        val approved = mapOf(
            "block_title_blocked" to "حجب والدك أو والدتك هذا التطبيق",
            "block_title_time_limit" to "انتهى وقت الشاشة اليومي",
            "block_request_access" to "اطلب السماح",
            "block_request_sent" to "أُرسل الطلب إلى والدك أو والدتك",
            "block_exit_home" to "الخروج إلى الشاشة الرئيسية",
        )
        approved.forEach { (key, wording) ->
            assertEquals("Arabic '$key'", wording, arabic.getValue(key))
        }
        // The English is pinned too (#514 review): a reworded key kept the row green while an English phone's
        // screen changed, which is the same class of hole the Arabic pin closes.
        mapOf(
            "block_title_blocked" to "This app is blocked by your parent",
            "block_title_time_limit" to "Daily limit reached",
            "block_request_access" to "Request access",
            "block_request_sent" to "Request sent to your parent",
            "block_exit_home" to "Exit to Home screen",
        ).forEach { (key, wording) ->
            assertEquals("English '$key'", wording, english.getValue(key))
        }
    }

    @Test
    fun `the block screen reads its words from resources, not from its own source (#506)`() {
        // The fault this catches is the one the Flip4 showed: the reason line Arabic, everything around it
        // English, because the sentences were literals in the composable. A literal here turns this red even
        // when the resource is also correct, which is the point — two sources of the same sentence drift.
        // Comments are stripped first: this file's KDoc quotes the sentences to explain the alert it posts,
        // and prose is not a second source of truth.
        val source = codeOnly(locate("src/main/java/com/familyshield/agent/enforcement/BlockActivity.kt").readText())
        listOf(
            "This app is blocked by your parent",
            "Daily limit reached",
            "Request access",
            "Request sent to your parent",
            "Exit to Home screen",
        ).forEach { wording ->
            assertFalse("'$wording' is hardcoded in BlockActivity", source.contains("\"$wording\""))
        }
        listOf(
            "R.string.block_title_blocked",
            "R.string.block_title_time_limit",
            "R.string.block_request_access",
            "R.string.block_request_sent",
            "R.string.block_exit_home",
        ).forEach { reference ->
            assertTrue("$reference is never read by BlockActivity", source.contains(reference))
        }
    }

    private fun strings(relativeToRes: String): Map<String, String> =
        stringsFrom("src/main/res/$relativeToRes")

    private fun stringsFrom(relativeToModule: String): Map<String, String> {
        val document = DocumentBuilderFactory.newInstance().newDocumentBuilder().parse(locate(relativeToModule))
        val nodes = document.getElementsByTagName("string")
        return (0 until nodes.length)
            .map { nodes.item(it) as Element }
            .associate { it.getAttribute("name") to it.textContent }
    }

    /** Strips block and line comments, so a source-text row judges code rather than prose. */
    private fun codeOnly(source: String): String =
        source.replace(Regex("/\\*[\\s\\S]*?\\*/"), "").replace(Regex("//[^\\n]*"), "")

    private fun locate(relativeToModule: String): File {
        val working = File(System.getProperty("user.dir") ?: ".").absoluteFile
        return listOf(File(working, relativeToModule), File(working, "app/$relativeToModule"))
            .firstOrNull { it.isFile }
            ?: error("could not find $relativeToModule below ${working.path}")
    }
}
