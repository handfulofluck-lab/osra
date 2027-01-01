package com.familyshield.agent.security

import android.app.Application
import android.content.Context
import android.os.LocaleList
import com.familyshield.agent.security.TamperScreenPolicy.SpecialAccess
import org.junit.Assert.assertEquals
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.annotation.Config

/** Android's VPN pages on an Arabic phone, with the sentences of Android 16 and the name of our VPN service. */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34], application = Application::class, qualifiers = "ar")
class ArabicVpnPagesTest {

    private val context: Context = RuntimeEnvironment.getApplication()

    private fun classify(
        vararg text: String,
        page: String?,
        packageName: String = TamperScreenPolicy.VPN_DIALOG_PACKAGE,
        ownRequest: Boolean = false,
        special: Set<SpecialAccess> = setOf(SpecialAccess.VPN),
    ) = TamperScreenPolicy.classify(
        packageName = packageName,
        texts = text.toList(),
        windowClass = page,
        agentLabel = "أسرة للأطفال",
        adminLabel = "الرقابة الأبوية من تطبيق أسرة للأطفال",
        agentPackage = "com.osratech.child",
        ourAdminActive = true,
        ourSpecialAccess = special,
        filterProtectionActive = true,
        ownVpnConsentPending = ownRequest,
        vpnServiceNames = VpnServiceName.onPageOf(packageName, context),
    )

    private fun question(app: String) =
        "\u200Fيريد $app إعداد الاتصال بشبكة VPN التي تتيح له مراقبة حركة المرور على الشبكة. فلا توافق إلا إذا كنت تثق في المصدر."

    @Test
    fun `the page that disconnects our VPN asks for the PIN`() {
        assertEquals(TamperScreen.VPN_CONSENT, classify("أسرة", "المدة:", "إلغاء", "قطع الاتصال", page = "ManageDialog"))
    }

    @Test
    fun `the same page of another VPN app doesn't`() {
        assertEquals(TamperScreen.NONE, classify("شبكة العمل", "قطع الاتصال", page = "ManageDialog"))
        assertEquals(TamperScreen.NONE, classify("أسرة سعيدة", "قطع الاتصال", page = "ManageDialog"))
    }

    @Test
    fun `our own question stays free while we ask`() {
        for (name in listOf("أسرة (com.osratech.child)", "أسرة ( com.osratech.child)", "أسرة &… ( com.osratech.child)")) {
            assertEquals(name, TamperScreen.NONE, classify("طلب الاتصال", question(name), page = "ConfirmDialog", ownRequest = true))
        }
    }

    @Test
    fun `any other question is still covered`() {
        val ours = question("أسرة (com.osratech.child)")
        assertEquals("nobody asked", TamperScreen.VPN_CONSENT, classify("طلب الاتصال", ours, page = "ConfirmDialog"))
        for (other in listOf("أسرة (com.example.vpn)", "شبكة (com.osratech.child.copy)", "شبكة (org.com.osratech.child)")) {
            assertEquals(other, TamperScreen.VPN_CONSENT, classify("طلب الاتصال", question(other), page = "ConfirmDialog", ownRequest = true))
        }
    }

    @Test
    fun `our VPN page in Settings asks for the PIN`() {
        val page = arrayOf("أسرة", "الإصدار 1.0", "شبكة VPN قيد التشغيل دائمًا", "نسيان شبكة VPN")
        assertEquals(TamperScreen.SPECIAL_ACCESS, classify(*page, page = "SubSettings", packageName = "com.android.settings"))
        assertEquals(TamperScreen.NONE, classify(*page, page = "SubSettings", packageName = "com.android.settings", special = emptySet()))
    }

    @Test
    fun `the word inside a sentence, or on another page of Settings, isn't ours`() {
        val inSentence = arrayOf("مشاركة أسرة Google", "نسيان شبكة VPN")
        assertEquals(TamperScreen.NONE, classify(*inSentence, page = "SubSettings", packageName = "com.android.settings"))
        val otherPage = arrayOf("أسرة", "إلغاء التثبيت", "فرض الإيقاف")
        assertEquals(TamperScreen.NONE, classify(*otherPage, page = "SubSettings", packageName = "com.android.settings"))
    }

    @Test
    fun `the name is the phone's, also when OSRA Kids is set to English`() {
        RuntimeEnvironment.setQualifiers("en")
        assertEquals(setOf("OSRA Kids", "أسرة"), VpnServiceName.read(context, LocaleList.forLanguageTags("ar")))
        assertEquals(emptySet<String>(), VpnServiceName.onPageOf("com.example.other", context))
    }
}
