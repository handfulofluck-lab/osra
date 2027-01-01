package com.familyshield.agent.setup

import android.app.LocaleManager
import android.content.Context
import android.content.Intent
import android.content.res.Configuration
import android.os.Build
import android.os.LocaleList
import android.os.SystemClock
import android.provider.Settings

/**
 * ADR-0098: what the phone says about its battery list, on which OSRA's battery setting can be taken back.
 *
 * The list looks different from version to version and from maker to maker. So the phone itself is asked which page answers
 * to "show the battery list" and what that page is called. The names come in the phone's language; OSRA keeps no words.
 *
 * Only the title of the window is compared. A row with the same words on another page doesn't count, and a search bar
 * doesn't change it. A phone that can't answer has no class and no names here, so nothing more is protected on it.
 *
 * On the page of one app the same setting has a switch ([switches]) or two choices ([choices]), from Android 12 on.
 */
data class BatteryListPage(
    val windowClass: String?,
    val names: Set<String>,
    val switches: Set<String> = emptySet(),
    val choices: Set<String> = emptySet(),
) {

    val isKnown: Boolean get() = windowClass != null || names.isNotEmpty()

    /** For a window of Android's own Settings. */
    fun isShown(windowClass: String?, windowTitle: CharSequence?): Boolean =
        windowClass != null && windowClass == this.windowClass || folded(windowTitle) in names

    /** Whether a page with these [texts] sets the battery use of one app. Which app, the caller has to know. */
    fun isOneAppsPage(texts: List<CharSequence?>): Boolean {
        val shown = texts.mapNotNullTo(HashSet()) { folded(it) }
        return switches.any { it in shown } || choices.size > 1 && shown.containsAll(choices)
    }

    companion object {
        /** What Android's Settings call the list: up to Android 13, and from Android 14 on. */
        private val NAMES = listOf("high_power_apps", "app_battery_usage_title")

        private val SWITCHES = listOf("manager_battery_usage_allow_background_usage_title", "manager_battery_usage_allow_background_usage_settings_title")
        private val CHOICES = listOf("manager_battery_usage_unrestricted_title", "manager_battery_usage_optimized_title")

        /** Pages of Settings that many lists share. */
        private val SHARED_CLASSES = setOf("Settings", "SubSettings", "SpaActivity")
        internal const val ASK_AGAIN_MS = 60_000L

        private var known: Pair<LocaleList, BatteryListPage>? = null
        private var askedAtMs = 0L

        /**
         * Asked once per language, because the guard looks at every change in Settings. A phone that couldn't answer, for
         * example in the middle of an update, is asked again after a minute.
         */
        @Synchronized
        fun of(context: Context): BatteryListPage {
            val phone = phoneLanguages(context)
            val now = SystemClock.elapsedRealtime()
            known?.takeIf { it.first == phone && (it.second.isKnown || now - askedAtMs < ASK_AGAIN_MS) }?.let { return it.second }
            askedAtMs = now
            return read(context, phone).also { known = phone to it }
        }

        /** OSRA Kids can be set to another language than the phone, and Settings are in the phone's. */
        internal fun phoneLanguages(context: Context): LocaleList {
            val phone = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                runCatching { context.getSystemService(LocaleManager::class.java)?.systemLocales }.getOrNull()
            } else {
                null
            }
            return phone?.takeUnless { it.isEmpty } ?: context.resources.configuration.locales
        }

        @Synchronized
        internal fun forget() {
            known = null
        }

        internal fun read(context: Context, languages: LocaleList): BatteryListPage {
            val nothing = BatteryListPage(null, emptySet())
            val activity = runCatching { context.packageManager.resolveActivity(BatterySwitchPolicy.listIntent(), 0)?.activityInfo }.getOrNull()
                ?: return nothing
            val app = activity.applicationInfo ?: return nothing
            val texts = runCatching {
                context.createPackageContext(activity.packageName, 0)
                    .createConfigurationContext(Configuration().apply { setLocales(languages) }).resources
            }.getOrNull()
            fun text(id: Int): CharSequence? = if (id == 0) null else runCatching { texts?.getText(id) }.getOrNull()
            fun words(ids: List<String>) = ids.map { text(texts?.getIdentifier(it, "string", activity.packageName) ?: 0) }
            val names = words(NAMES) + (activity.nonLocalizedLabel ?: text(activity.labelRes))
            // A page that is only called "Settings" would make every page of Settings look like the list.
            val general = folded(app.nonLocalizedLabel ?: text(app.labelRes))
            // The same for a class that answers for more than this list.
            val shared = activity.name.substringAfterLast('.').substringAfterLast('$') in SHARED_CLASSES ||
                listOf(Settings.ACTION_SETTINGS, Settings.ACTION_APPLICATION_SETTINGS, Settings.ACTION_MANAGE_APPLICATIONS_SETTINGS).any {
                    runCatching { context.packageManager.resolveActivity(Intent(it), 0)?.activityInfo?.name }.getOrNull() == activity.name
                }
            return BatteryListPage(
                windowClass = activity.name.takeUnless { shared },
                names = names.mapNotNull { folded(it) }.filter { it != general }.toSet(),
                switches = words(SWITCHES).mapNotNull { folded(it) }.toSet(),
                choices = words(CHOICES).mapNotNull { folded(it) }.toSet(),
            )
        }

        internal fun folded(text: CharSequence?): String? = text?.toString()?.trim()?.lowercase()?.takeIf { it.isNotEmpty() }
    }
}
