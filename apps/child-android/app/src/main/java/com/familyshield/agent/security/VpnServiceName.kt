package com.familyshield.agent.security

import android.content.ComponentName
import android.content.Context
import android.content.res.Configuration
import android.os.LocaleList
import com.familyshield.agent.setup.BatteryListPage
import com.familyshield.agent.vpn.FilterVpnService

/** The name Android's own VPN pages show for us. It is the VPN service's label, not the app's. */
object VpnServiceName {
    private var known: Pair<LocaleList, Set<String>>? = null

    /** Empty for every package that shows no VPN page, so that nothing else is compared with this name. */
    fun onPageOf(packageName: String?, context: Context): Set<String> =
        if (packageName == TamperScreenPolicy.VPN_DIALOG_PACKAGE || packageName == "com.android.settings") of(context) else emptySet()

    /**
     * Android reads the label in the phone's language, and [android.content.pm.ServiceInfo.loadLabel] in our own
     * process may read it in the language chosen for OSRA Kids. So both are ours.
     */
    @Synchronized
    fun of(context: Context): Set<String> {
        val phone = BatteryListPage.phoneLanguages(context)
        known?.takeIf { it.first == phone }?.let { return it.second }
        return read(context, phone).also { if (it.isNotEmpty()) known = phone to it }
    }

    internal fun read(context: Context, phone: LocaleList): Set<String> = runCatching {
        val service = context.packageManager.getServiceInfo(ComponentName(context, FilterVpnService::class.java), 0)
        val inPhoneLanguage = service.labelRes.takeIf { it != 0 }?.let {
            context.createConfigurationContext(Configuration().apply { setLocales(phone) }).getString(it)
        }
        setOfNotNull(service.loadLabel(context.packageManager).toString(), inPhoneLanguage)
    }.getOrDefault(emptySet())
}
