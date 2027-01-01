package com.familyshield.agent.security

import android.app.LocaleManager
import android.content.Context
import android.content.res.Configuration
import android.os.Build

/**
 * OSRA Kids can be set to another language than the phone (Android 13 and later). The application's own
 * context doesn't always follow that choice, so a text that is handed to a page of Android reads the
 * choice itself: on an Arabic setup, Android's "Activate device admin app" page showed our sentence in English.
 */
internal fun Context.inAppLanguage(): Context {
    if (Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU) return this
    val chosen = runCatching { getSystemService(LocaleManager::class.java)?.applicationLocales }.getOrNull()
    if (chosen == null || chosen.isEmpty) return this
    return createConfigurationContext(Configuration().apply { setLocales(chosen) })
}
