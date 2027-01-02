package com.familyshield.agent.location

import android.content.Context
import android.content.Intent
import android.content.res.Configuration
import android.os.LocaleList
import android.os.SystemClock
import android.provider.Settings
import com.familyshield.agent.setup.BatteryListPage

/**
 * #1438: what the phone itself calls the page on which Location is switched on, in the phone's own language.
 *
 * Most pages of Android's Settings share one window class, so the class doesn't always say which page it is. The title
 * of the window does. OSRA asks the phone for it and keeps no words, as for the battery list ([BatteryListPage]).
 *
 * Only the title of the window is compared. A row called "Location" on another page doesn't count.
 */
data class LocationSettingsPage(val names: Set<String>) {

    fun isTitle(windowTitle: CharSequence?): Boolean = BatteryListPage.folded(windowTitle) in names

    companion object {
        /** Android's own name for the title, for a maker whose page has no title in the manifest. */
        private const val TITLE = "location_settings_title"

        private var known: Pair<LocaleList, LocationSettingsPage>? = null
        private var askedAtMs = 0L

        /** Asked once per language. A phone that couldn't answer is asked again after a minute. */
        @Synchronized
        fun of(context: Context): LocationSettingsPage {
            val phone = BatteryListPage.phoneLanguages(context)
            val now = SystemClock.elapsedRealtime()
            known?.takeIf {
                it.first == phone && (it.second.names.isNotEmpty() || now - askedAtMs < BatteryListPage.ASK_AGAIN_MS)
            }?.let { return it.second }
            askedAtMs = now
            return read(context, phone).also { known = phone to it }
        }

        @Synchronized
        internal fun forget() {
            known = null
        }

        internal fun read(context: Context, languages: LocaleList): LocationSettingsPage {
            val nothing = LocationSettingsPage(emptySet())
            val activity = runCatching {
                context.packageManager.resolveActivity(Intent(Settings.ACTION_LOCATION_SOURCE_SETTINGS), 0)?.activityInfo
            }.getOrNull() ?: return nothing
            if (activity.packageName !in LocationOffPolicy.LOCATION_SETTINGS_PACKAGES) return nothing
            val app = activity.applicationInfo ?: return nothing
            val texts = runCatching {
                context.createPackageContext(activity.packageName, 0)
                    .createConfigurationContext(Configuration().apply { setLocales(languages) }).resources
            }.getOrNull()
            fun text(id: Int): CharSequence? = if (id == 0) null else runCatching { texts?.getText(id) }.getOrNull()
            // A page that is only called "Settings" would make every page of Settings look like this one.
            val general = BatteryListPage.folded(app.nonLocalizedLabel ?: text(app.labelRes))
            val names = listOf(
                activity.nonLocalizedLabel ?: text(activity.labelRes),
                text(texts?.getIdentifier(TITLE, "string", activity.packageName) ?: 0),
            )
            return LocationSettingsPage(names.mapNotNull { BatteryListPage.folded(it) }.filter { it != general }.toSet())
        }
    }
}
