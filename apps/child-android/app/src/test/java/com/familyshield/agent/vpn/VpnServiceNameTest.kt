package com.familyshield.agent.vpn

import android.app.Application
import android.content.ComponentName
import android.content.Context
import android.content.res.Configuration
import android.os.LocaleList
import android.text.Html
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.annotation.Config

/** Android's VPN question (`ConfirmDialog` in packages/VpnDialogs) escapes the service's name and keeps 30 characters. */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34], application = Application::class)
class VpnServiceNameTest {

    private val context: Context = RuntimeEnvironment.getApplication()

    /** The text the manifest gives the service, read in one language: Android does the same with the phone's. */
    private fun nameIn(language: String): String {
        val service = context.packageManager.getServiceInfo(ComponentName(context, FilterVpnService::class.java), 0)
        val chosen = Configuration().apply { setLocales(LocaleList.forLanguageTags(language)) }
        return context.createConfigurationContext(chosen).getString(service.labelRes)
    }

    @Test
    fun `the name fits Android's VPN question in every language`() {
        for (language in listOf("en", "ar", "tr", "id", "ms", "fr", "ur")) {
            val asAndroidCountsIt = Html.escapeHtml(nameIn(language))
            assertTrue("$language: ${asAndroidCountsIt.length} characters", asAndroidCountsIt.length <= 30)
        }
    }

    @Test
    fun `Arabic has its short name and the others keep OSRA Kids`() {
        assertEquals("أسرة", nameIn("ar"))
        for (language in listOf("en", "tr", "id", "ms", "fr", "ur")) assertEquals(language, "OSRA Kids", nameIn(language))
    }
}
