package com.familyshield.agent

import java.io.File
import javax.xml.parsers.DocumentBuilderFactory
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import org.w3c.dom.Element

/**
 * osra-security#201: clearer wording for the eight device-admin strings, pinned as literals exactly as
 * the Bureaus settled them — English (Claude lead 7990146545, extras 7990895797), Arabic (Arabic Bureau
 * 7990186555 for six, 8034964578 for the two extras), French (Neon 7990275361, extras 7990938325), Indonesian and Malay
 * (Antigravity covering Hydrogen, 7995405088). A changed or missing settled value turns this red.
 *
 * Turkish and Urdu were added afterwards (Neon 8036383120 for both; the two Turkish lines in the
 * child's "sen" form from 8036455482). A changed or missing value in any of the seven languages turns
 * this red.
 */
class DeviceAdminWording201Test {

    private val settledKeys = listOf(
        "device_admin_description",
        "setup_protect_body",
        "onboarding_grant_device_admin_why",
        "c05_grant_device_admin_why",
        "status_protection_admin",
        "device_admin_add_explanation",
        "status_protection_alert_only",
        "device_admin_disable_warning",
    )

    private val settled = mapOf(
        "values/strings.xml" to mapOf(
            "device_admin_description" to "Lets OSRA Kids lock the phone and helps prevent removal. If a parent PIN is set, OSRA Kids asks for it before turning off protection in the app.",
            "setup_protect_body" to "On the next screen, activate device admin for OSRA Kids. This lets your parent lock the phone remotely and helps prevent removal. If a parent PIN is set, OSRA Kids asks for it before turning off protection in the app. Without device admin, OSRA Kids can still alert your parent about removal attempts.",
            "onboarding_grant_device_admin_why" to "Helps stop the app being removed, and lets the parent lock the phone.",
            "c05_grant_device_admin_why" to "Helps stop OSRA Kids being removed, and lets your parent lock the phone.",
            "status_protection_admin" to "✓ Device admin is active",
            "device_admin_add_explanation" to "Device admin helps protect OSRA Kids from removal and lets it lock the screen when your parent asks.",
            "status_protection_alert_only" to "⚠️ Device admin is not active",
            "device_admin_disable_warning" to "Without device admin, OSRA Kids is easier to remove and may not be able to lock this phone’s screen. OSRA Kids will try to alert your parent.",
        ),
        "values-ar/strings.xml" to mapOf(
            "device_admin_description" to "يتيح لتطبيق أسرة للأطفال قفل الجهاز، ويساعد على منع إزالة التطبيق. وإذا كان رمز PIN للوالدين معيّنًا، يُطلب قبل إيقاف الحماية من داخل التطبيق.",
            "setup_protect_body" to "في الشاشة التالية، فعّل «مسؤول الجهاز» لتطبيق أسرة للأطفال. يتيح ذلك لأهلك قفل الجهاز عن بُعد، ويساعد على منع إزالة التطبيق. وإذا كان رمز PIN للوالدين معيّنًا، يُطلب قبل إيقاف الحماية من داخل التطبيق. ومن دون هذه الصلاحية، يظل بإمكان التطبيق تنبيه أهلك إلى محاولات إزالته.",
            "onboarding_grant_device_admin_why" to "يساعد على منع إزالة التطبيق، ويتيح لوليّ الأمر قفل الجهاز.",
            "c05_grant_device_admin_why" to "يساعد على منع إزالة تطبيق أسرة للأطفال، ويتيح لأهلك قفل الجهاز.",
            "status_protection_admin" to "✓ مسؤول الجهاز مفعّل",
            "device_admin_add_explanation" to "تساعد صلاحية مسؤول الجهاز على حماية تطبيق أسرة للأطفال من الإزالة، وتتيح له قفل الشاشة عندما يطلب أهلك ذلك.",
            "status_protection_alert_only" to "⚠️ مسؤول الجهاز غير مفعّل",
            "device_admin_disable_warning" to "من دون صلاحية مسؤول الجهاز، تصبح إزالة تطبيق أسرة للأطفال أسهل، وقد لا يتمكن التطبيق من قفل شاشة هذا الهاتف. وسيحاول التطبيق تنبيه أهلك.",
        ),
        "values-fr/strings.xml" to mapOf(
            "device_admin_description" to "Permet à OSRA Kids de verrouiller le téléphone et aide à empêcher sa suppression. Si un code parental est défini, OSRA Kids le demande avant de désactiver la protection dans l’application.",
            "setup_protect_body" to "Sur l’écran suivant, activez l’administrateur de l’appareil pour OSRA Kids. Cela permet à votre parent de verrouiller le téléphone à distance et aide à empêcher la suppression de l’application. Si un code parental est défini, OSRA Kids le demande avant de désactiver la protection dans l’application. Sans administrateur de l’appareil, OSRA Kids peut tout de même alerter votre parent en cas de tentative de suppression.",
            "onboarding_grant_device_admin_why" to "Aide à empêcher la suppression de l’application et permet au parent de verrouiller le téléphone.",
            "c05_grant_device_admin_why" to "Aide à empêcher la suppression d’OSRA Kids et permet au parent de verrouiller le téléphone.",
            "status_protection_admin" to "✓ L’administrateur de l’appareil est actif",
            "device_admin_add_explanation" to "L’administrateur de l’appareil aide à protéger OSRA Kids contre la suppression et lui permet de verrouiller l’écran lorsque votre parent le demande.",
            "status_protection_alert_only" to "⚠️ L’administrateur de l’appareil n’est pas actif",
            "device_admin_disable_warning" to "Sans administrateur de l’appareil, OSRA Kids est plus facile à supprimer et peut ne pas pouvoir verrouiller l’écran de ce téléphone. OSRA Kids essaiera d’alerter votre parent.",
        ),
        "values-in/strings.xml" to mapOf(
            "device_admin_description" to "Mengizinkan OSRA Kids mengunci ponsel dan membantu mencegah penghapusan aplikasi. Jika PIN orang tua diatur, OSRA Kids akan memintanya sebelum menonaktifkan perlindungan di aplikasi.",
            "setup_protect_body" to "Di layar berikutnya, aktifkan admin perangkat untuk OSRA Kids. Ini memungkinkan orang tuamu mengunci ponsel dari jarak jauh dan membantu mencegah penghapusan aplikasi. Jika PIN orang tua diatur, OSRA Kids akan memintanya sebelum menonaktifkan perlindungan di aplikasi. Tanpa admin perangkat, OSRA Kids tetap dapat memberi peringatan kepada orang tuamu tentang upaya penghapusan.",
            "onboarding_grant_device_admin_why" to "Membantu mencegah aplikasi dihapus, dan memungkinkan orang tua mengunci ponsel.",
            "c05_grant_device_admin_why" to "Membantu mencegah OSRA Kids dihapus, dan memungkinkan orang tuamu mengunci ponsel.",
            "status_protection_admin" to "✓ Admin perangkat aktif",
            "device_admin_add_explanation" to "Admin perangkat membantu melindungi OSRA Kids dari penghapusan dan memungkinkannya mengunci layar saat orang tuamu meminta.",
            "status_protection_alert_only" to "⚠️ Admin perangkat tidak aktif",
            "device_admin_disable_warning" to "Tanpa admin perangkat, OSRA Kids lebih mudah dihapus dan mungkin tidak dapat mengunci layar ponsel ini. OSRA Kids akan mencoba memberi peringatan kepada orang tuamu.",
        ),
        "values-ms/strings.xml" to mapOf(
            "device_admin_description" to "Membenarkan OSRA Kids mengunci telefon dan membantu menghalang pembuangan apl. Jika PIN ibu bapa ditetapkan, OSRA Kids akan memintanya sebelum mematikan perlindungan dalam apl.",
            "setup_protect_body" to "Pada skrin seterusnya, aktifkan pentadbir peranti untuk OSRA Kids. Ini membenarkan ibu bapa anda mengunci telefon dari jauh dan membantu menghalang pembuangan apl. Jika PIN ibu bapa ditetapkan, OSRA Kids akan memintanya sebelum mematikan perlindungan dalam apl. Tanpa pentadbir peranti, OSRA Kids masih boleh memberi amaran kepada ibu bapa anda tentang cubaan pembuangan.",
            "onboarding_grant_device_admin_why" to "Membantu menghalang apl daripada dibuang, dan membenarkan ibu bapa mengunci telefon.",
            "c05_grant_device_admin_why" to "Membantu menghalang OSRA Kids daripada dibuang, dan membenarkan ibu bapa anda mengunci telefon.",
            "status_protection_admin" to "✓ Pentadbir peranti aktif",
            "device_admin_add_explanation" to "Pentadbir peranti membantu melindungi OSRA Kids daripada dibuang dan membenarkannya mengunci skrin apabila ibu bapa anda meminta.",
            "status_protection_alert_only" to "⚠️ Pentadbir peranti tidak aktif",
            "device_admin_disable_warning" to "Tanpa pentadbir peranti, OSRA Kids lebih mudah dibuang dan mungkin tidak dapat mengunci skrin telefon ini. OSRA Kids akan cuba memberi amaran kepada ibu bapa anda.",
        ),
        "values-tr/strings.xml" to mapOf(
            "device_admin_description" to "OSRA Kids’in telefonu kilitlemesine izin verir ve kaldırılmasını önlemeye yardımcı olur. Ebeveyn PIN’i ayarlandıysa, OSRA Kids uygulamada korumayı kapatmadan önce bunu ister.",
            "setup_protect_body" to "Sonraki ekranda OSRA Kids için cihaz yöneticisini etkinleştir. Bu, ebeveyninin telefonu uzaktan kilitlemesine izin verir ve uygulamanın kaldırılmasını önlemeye yardımcı olur. Ebeveyn PIN’i ayarlandıysa, OSRA Kids uygulamada korumayı kapatmadan önce bunu ister. Cihaz yöneticisi olmadan da OSRA Kids kaldırma girişimlerini ebeveynine bildirebilir.",
            "onboarding_grant_device_admin_why" to "Uygulamanın kaldırılmasını önlemeye yardımcı olur ve ebeveynin telefonu kilitlemesine izin verir.",
            "c05_grant_device_admin_why" to "OSRA Kids’in kaldırılmasını önlemeye yardımcı olur ve ebeveyninin telefonu kilitlemesine izin verir.",
            "status_protection_admin" to "✓ Cihaz yöneticisi etkin",
            "device_admin_add_explanation" to "Cihaz yöneticisi, OSRA Kids’i kaldırılmaya karşı korumaya yardımcı olur ve ebeveynin istediğinde ekranı kilitlemesine izin verir.",
            "status_protection_alert_only" to "⚠️ Cihaz yöneticisi etkin değil",
            "device_admin_disable_warning" to "Cihaz yöneticisi olmadan OSRA Kids’i kaldırmak daha kolaydır ve bu telefonun ekranını kilitleyemeyebilir. OSRA Kids ebeveynine uyarı göndermeyi deneyecektir.",
        ),
        "values-ur/strings.xml" to mapOf(
            "device_admin_description" to "یہ OSRA Kids کو فون لاک کرنے کی اجازت دیتا ہے اور ایپ کو ہٹائے جانے سے روکنے میں مدد کرتا ہے۔ اگر والدین کا پِن سیٹ ہو تو OSRA Kids ایپ میں تحفظ بند کرنے سے پہلے یہ پِن مانگتا ہے۔",
            "setup_protect_body" to "اگلی اسکرین پر OSRA Kids کے لیے ڈیوائس ایڈمن فعال کریں۔ اس سے آپ کے والدین دور سے فون لاک کر سکتے ہیں اور یہ ایپ کو ہٹائے جانے سے روکنے میں مدد کرتا ہے۔ اگر والدین کا پِن سیٹ ہو تو OSRA Kids ایپ میں تحفظ بند کرنے سے پہلے یہ پِن مانگتا ہے۔ ڈیوائس ایڈمن کے بغیر بھی OSRA Kids ایپ ہٹانے کی کوششوں پر آپ کے والدین کو اطلاع دے سکتا ہے۔",
            "onboarding_grant_device_admin_why" to "ایپ کو ہٹائے جانے سے روکنے میں مدد کرتا ہے اور والدین کو فون لاک کرنے کی اجازت دیتا ہے۔",
            "c05_grant_device_admin_why" to "یہ OSRA Kids کو ہٹائے جانے سے روکنے میں مدد کرتا ہے اور آپ کے والدین کو فون لاک کرنے کی اجازت دیتا ہے۔",
            "status_protection_admin" to "✓ ڈیوائس ایڈمن فعال ہے",
            "device_admin_add_explanation" to "ڈیوائس ایڈمن OSRA Kids کو ہٹائے جانے سے بچانے میں مدد کرتا ہے اور آپ کے والدین کے کہنے پر اسکرین لاک کرنے کی اجازت دیتا ہے۔",
            "status_protection_alert_only" to "⚠️ ڈیوائس ایڈمن فعال نہیں ہے",
            "device_admin_disable_warning" to "ڈیوائس ایڈمن کے بغیر OSRA Kids کو ہٹانا آسان ہو جاتا ہے اور ممکن ہے یہ اس فون کی اسکرین لاک نہ کر سکے۔ OSRA Kids آپ کے والدین کو اطلاع دینے کی کوشش کرے گا۔",
        ),
    )

    @Test
    fun `every settled device-admin string matches the Bureau wording verbatim`() {
        for ((file, expected) in settled) {
            val strings = strings(file)
            for ((key, want) in expected) {
                assertEquals("$file:$key", want, strings[key])
            }
        }
    }

    @Test
    fun `all eight keys are present in every locale file`() {
        for (file in listOf("values", "values-ar", "values-fr", "values-in", "values-ms", "values-tr", "values-ur")) {
            val strings = strings("$file/strings.xml")
            for (key in settledKeys) assertTrue("$file/strings.xml:$key is missing", strings.containsKey(key))
        }
    }

    private fun strings(relativeToRes: String): Map<String, String> {
        val document = DocumentBuilderFactory.newInstance().newDocumentBuilder()
            .parse(locate("src/main/res/$relativeToRes"))
        val nodes = document.getElementsByTagName("string")
        return (0 until nodes.length)
            .map { nodes.item(it) as Element }
            .associate { it.getAttribute("name") to it.textContent }
    }

    private fun locate(relativeToModule: String): File {
        val working = File(System.getProperty("user.dir") ?: ".").absoluteFile
        return listOf(File(working, relativeToModule), File(working, "app/$relativeToModule"))
            .firstOrNull { it.isFile }
            ?: error("could not find $relativeToModule below ${working.path}")
    }
}
