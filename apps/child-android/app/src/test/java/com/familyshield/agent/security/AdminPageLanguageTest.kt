package com.familyshield.agent.security

import android.app.Application
import android.app.LocaleManager
import android.app.admin.DevicePolicyManager
import android.content.Context
import android.content.Intent
import android.os.LocaleList
import com.familyshield.agent.R
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotEquals
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.annotation.Config

/** The two sentences we hand to Android's device admin pages are in the language chosen for OSRA Kids. */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34], application = Application::class, qualifiers = "en")
class AdminPageLanguageTest {

    private val context: Context = RuntimeEnvironment.getApplication()

    private fun choose(tags: String) {
        context.getSystemService(LocaleManager::class.java).applicationLocales = LocaleList.forLanguageTags(tags)
    }

    private fun explanation() = DeviceAdminManager(context).requestAdminIntent()
        .getStringExtra(DevicePolicyManager.EXTRA_ADD_EXPLANATION)

    private fun warning() = GuardianAdminReceiver().onDisableRequested(context, Intent()).toString()

    private fun isArabic(text: String) = text.any { it in '\u0600'..'\u06FF' }

    @Test
    fun `both sentences follow the app's language when the application context stayed English`() {
        choose("ar")
        assertEquals("en", context.resources.configuration.locales[0].language)
        assertEquals(true, isArabic(explanation()!!))
        assertEquals(true, isArabic(warning()))
    }

    @Test
    fun `every language of the app has its own sentence`() {
        val english = context.getString(R.string.device_admin_add_explanation)
        for (tag in listOf("ar", "tr", "id", "ms", "fr", "ur")) {
            choose(tag)
            assertNotEquals(tag, english, explanation())
        }
    }

    @Test
    fun `without a choice they stay in the phone's language`() {
        assertEquals(context.getString(R.string.device_admin_add_explanation), explanation())
        assertEquals(context.getString(R.string.device_admin_disable_warning), warning())
    }
}
