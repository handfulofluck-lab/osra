package com.familyshield.agent

import java.io.File
import javax.xml.parsers.DocumentBuilderFactory
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Test
import org.w3c.dom.Element

/**
 * Regression gate for #1814 (Arabic Language Bureau ruling, 13 Dec 2026):
 * on the child's phone, the child app is «تطبيق أسرة للأطفال» (and «التطبيق» on
 * subsequent mention in the same string), never bare «تطبيق أسرة».
 *
 * Mutant: revert any of the 14 updated `values-ar` keys to bare «تطبيق أسرة»
 * (or introduce bare «تطبيق أسرة» in a new child-app string outside the 6
 * parent-app/service exceptions) and this suite fails immediately.
 */
class ArabicChildAppName1814Test {

    private fun resFile(relative: String): File {
        val direct = File(relative)
        if (direct.isFile) return direct
        val fromApp = File("app/$relative")
        if (fromApp.isFile) return fromApp
        error("Could not locate $relative from ${File(".").absolutePath}")
    }

    private fun parseStrings(file: File): Map<String, String> {
        val doc = DocumentBuilderFactory.newInstance().newDocumentBuilder().parse(file)
        val nodes = doc.getElementsByTagName("string")
        val out = LinkedHashMap<String, String>()
        for (i in 0 until nodes.length) {
            val el = nodes.item(i) as Element
            out[el.getAttribute("name")] = el.textContent
        }
        return out
    }

    @Test
    fun `full_update_strings values-ar matches Arabic Bureau verbatim copy (#1814)`() {
        val ar = parseStrings(resFile("src/full/res/values-ar/full_update_strings.xml"))
        val expected = mapOf(
            "full_update_install" to "يحتاج تطبيق أسرة للأطفال إلى تحديث. اضغط لتثبيته.",
            "full_update_permission" to "يحتاج تطبيق أسرة للأطفال إلى إذن لتثبيت تحديثاته. اضغط لفتح الإعدادات.",
            "full_update_guide_title" to "تحديث تطبيق أسرة للأطفال",
            "full_update_guide_body" to "يفحص Google التطبيقات المثبّتة من خارج متجر Play. تطبيق أسرة للأطفال آمن؛ اضغط «التثبيت على أي حال» في الشاشة التالية.",
            "full_update_blocked_title" to "يحتاج تطبيق أسرة للأطفال إلى تحديث",
        )
        for ((key, want) in expected) {
            assertEquals("full_update_strings.xml:$key", want, ar[key])
        }
    }

    @Test
    fun `main strings values-ar matches Arabic Bureau verbatim copy (#1814)`() {
        val ar = parseStrings(resFile(MAIN_AR)) + parseStrings(resFile(FULL_SETUP_AR))
        val expected = mapOf(
            "c05_checks_title" to "ما الذي يتابعه تطبيق أسرة للأطفال",
            "c05_grant_accessibility_why" to "تتيح لتطبيق أسرة للأطفال حظر التطبيقات وتطبيق الحدود وفحص عمليات البحث والنصوص الظاهرة على الشاشة في تطبيقات المحادثة والتواصل والفيديو، ما لم يوقف أهلك هذا الفحص. لا يعمل التطبيق بدونها.",
            "c05_grant_device_admin_why" to "يمنع إزالة تطبيق أسرة للأطفال دون موافقة أهلك.",
            "c05_grant_location_why" to "يتيح لأهلك معرفة مكان هذا الهاتف، حتى عندما يكون تطبيق أسرة للأطفال مغلقًا.",
            "c05_grant_battery_why" to "تُبقي تطبيق أسرة للأطفال يعمل في الخلفية، فتصل التغييرات التي يجريها أهلك في وقتها.",
            "c05_grant_notification_why" to "يتيح لتطبيق أسرة للأطفال فحص الرسائل الواردة من تطبيقات الدردشة حفاظًا على سلامتك.",
            "miui_battery_saver_why" to "تم تفعيل التشغيل التلقائي. اختر الآن «بدون قيود» ليبقى تطبيق أسرة للأطفال يعمل.",
            "onboarding_grant_updates_title" to "السماح لتطبيق أسرة للأطفال بتثبيت تحديثاته",
            "battery_drop_notice_body" to "توقّف هاتفك عن السماح لتطبيق أسرة للأطفال بالعمل في الخلفية. اضغط لضبط البطارية على «بلا قيود» مرة أخرى.",
        )
        for ((key, want) in expected) {
            assertEquals("strings.xml:$key", want, ar[key])
        }
    }

    @Test
    fun `no unexpected child Android values-ar string uses bare تطبيق أسرة (#1814)`() {
        // The 6 keys explicitly ruled correct by Arabic Bureau (#1814) because they
        // refer to the parent app or the OSRA service, not the child Android app.
        val parentOrServiceKeys = setOf(
            "disclosure_app_info_closing",
            "reset_code_intro",
            "reset_code_intro_unnamed",
            "reset_code_safety",
            "pair_consent",
            "pair_qr_invalid",
            "call_parent_no_number_body",
            // #2030: OSRA itself received the SOS, not the app on this phone (Arabic Bureau's text).
            "sos_sent_body",
            "pin_gate_reason_already_set",
        )
        val offenders = mutableListOf<String>()
        for (path in listOf("src/full/res/values-ar/full_update_strings.xml", FULL_SETUP_AR, MAIN_AR)) {
            for ((key, value) in parseStrings(resFile(path))) {
                if (path == MAIN_AR && key in serverKeys) continue
                if (key !in parentOrServiceKeys && barePhrase.containsMatchIn(value)) {
                    offenders.add("$path:$key=$value")
                }
            }
        }
        assertTrue("Unexpected bare 'تطبيق أسرة' in child Android AR strings: $offenders", offenders.isEmpty())
    }

    /**
     * #442 (Arabic Bureau, 23 and 24 Dec 2026): five disclosure texts name the servers of the OSRA service, «خوادم
     * تطبيق أسرة». They are left out of the check above, so this one is exact: the bare name stands there once, right
     * after the whole word «خوادم». The two connecting errors follow the same rule (Arabic Bureau, 31 Dec 2026); one of
     * them writes the preposition «بـ» joined to the word, «بخوادم».
     *
     * Mutant: in one of them, write «خوادم تطبيق أسرة للأطفال», delete the phrase, take «خوادم» away or add a second
     * bare name -> this fails.
     */
    @Test
    fun `the texts about our servers use the bare name once, for the servers of the service (#442)`() {
        val ar = parseStrings(resFile(MAIN_AR))
        for (key in serverKeys) {
            val value = ar[key]
            assertNotNull("$key exists", value)
            val bare = barePhrase.findAll(value!!).toList()
            assertEquals("$key: one bare name in: $value", 1, bare.size)
            val before = value.substring(0, bare.single().range.first)
            assertTrue("$key: the bare name follows «خوادم» in: $value", Regex("(^|\\s)ب?خوادم $").containsMatchIn(before))
        }
    }

    private companion object {
        const val MAIN_AR = "src/main/res/values-ar/strings.xml"
        const val FULL_SETUP_AR = "src/full/res/values-ar/full_setup_strings.xml"
        val barePhrase = Regex("تطبيق أسرة(?! للأطفال)")
        val serverKeys = setOf(
            "disclosure_accessibility_point_apps",
            "disclosure_accessibility_point_text",
            "disclosure_accessibility_point_search",
            "disclosure_location_intro",
            "disclosure_web_filter_intro",
            "disclosure_app_info_intro",
            "setup_error_http",
            "pair_network_error",
            "disclosure_preview_why",
        )
    }
}
