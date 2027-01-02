package com.familyshield.agent.capabilities

import android.Manifest
import com.familyshield.agent.update.ChildUpdateSchedule
import android.content.Context
import android.content.pm.PackageManager
import android.os.Build
import android.provider.Settings
import android.util.Log
import androidx.core.content.ContextCompat
import com.familyshield.agent.BuildConfig
import com.familyshield.agent.data.BlocklistStore
import com.familyshield.agent.data.RuleRepository
import com.familyshield.agent.network.ClientHeader
import com.familyshield.agent.security.DeviceAdminManager
import com.familyshield.agent.security.ProfileReader
import com.familyshield.agent.services.AccessibilityMonitorService
import com.familyshield.agent.setup.GrantChecks
import com.familyshield.agent.setup.OnboardingPolicy
import com.familyshield.agent.vpn.DnsFilterPolicy
import com.familyshield.agent.vpn.VpnState
import dagger.hilt.android.qualifiers.ApplicationContext
import javax.inject.Inject
import javax.inject.Singleton

/**
 * ADR-0034 decision 1: gathers the facts [CapabilitiesPolicy] turns into the report, and nothing else.
 *
 * This class is the only Android-aware part: it asks the OS the same questions the setup screen asks, so a
 * parent who has just fixed a grant sees the report change for the same reason the checklist changed. The
 * decisions live in the policy, which is why every rule there is a JVM row and nothing here is.
 *
 * Two facts deserve their caveats:
 *
 * - **`tunnelRunning` is `VpnState.isEstablished`, not `FilterVpnService.isRunning`.** The latter means "the
 *   service object exists" — true from `onCreate`, before any tunnel (#234) — so it would report a filter that
 *   is not filtering as `ready`. `isEstablished` is a persisted flag that is cleared in `onDestroy`, so a process
 *   killed without one leaves it `true` and the report claims a tunnel that is gone **until the next start
 *   corrects it**; the alternative (asking the service) is not available from a report and would still be a
 *   snapshot. Worth revisiting if a phone is ever seen reporting `web_filter: ready` with the filter down.
 * - **`adminLocked` is `false`, deliberately.** It is the *result* of a `lockNow()` call, a per-command fact
 *   the dispatcher has and a capability check does not; `EnforceabilityPolicy.lockOutcome` does not use it in
 *   its verdict (the accessibility service is what holds the screen), so passing `false` changes nothing and
 *   pretending otherwise would be a lie in the signature.
 */
@Singleton
class CapabilityReporter @Inject constructor(
    @ApplicationContext private val context: Context,
    deviceAdmin: DeviceAdminManager,
    private val blocklist: BlocklistStore,
    private val rules: RuleRepository,
    private val secureStore: com.familyshield.agent.security.SecureStore,
) {

    private val grants = GrantChecks(context, deviceAdmin)
    private val profiles = ProfileReader(context)

    /**
     * The report, or null when this build cannot name itself (see [CapabilitiesPolicy.report]) or when Android refuses one
     * of the questions. Null leaves the server's last report alone; a check that failed is never sent as "missing". It
     * never throws, because battery, screen time, location and pairing travel in the same requests (#442).
     *
     * Also null just after OSRA started, while Android has yet to connect the accessibility service ([ReportAfterStartPolicy]).
     */
    fun report(waitAfterStart: Boolean = true): Map<String, Any?>? = try {
        if (waitAfterStart && ReportAfterStartWorker.holdsBack(context)) null else CapabilitiesPolicy.report(
            versionName = ClientHeader.wireVersionName(BuildConfig.VERSION_NAME),
            versionCode = BuildConfig.VERSION_CODE,
            flavour = if (BuildConfig.CAPTURE_CALL_SMS) ClientHeader.FLAVOUR_FULL else ClientHeader.FLAVOUR_PLAY,
            facts = facts(),
        )
    } catch (e: Exception) {
        Log.e(TAG, "a permission check failed; the upload goes without the permission report", e)
        null
    }

    /** What the phone looks like right now, re-read on every call — a cached verdict would go stale. */
    fun facts(): CapabilitiesPolicy.CapabilityFacts {
        val full = BuildConfig.CAPTURE_CALL_SMS
        val updater = ChildUpdateSchedule.reportState(context)
        return CapabilitiesPolicy.CapabilityFacts(
            versionName = ClientHeader.wireVersionName(BuildConfig.VERSION_NAME),
            versionCode = BuildConfig.VERSION_CODE,
            fullBuild = full,
            applicableGrants = CapabilitiesPolicy.applicableGrants(full, grants.batterySwitchAvailable()),
            grantedGrants = OnboardingPolicy.Grant.entries
                .filter { grants.isGranted(it) }
                .map { GrantWire.name(it) }
                .toSet(),
            accessibilityRunning = AccessibilityMonitorService.isRunning,
            canOverlay = Settings.canDrawOverlays(context),
            adminLocked = false,
            webFilterSetUp = grants.isGranted(OnboardingPolicy.Grant.WEB_FILTER),
            tunnelRunning = VpnState.isEstablished(context),
            backgroundLocation = hasBackgroundLocation(),
            callSmsGranted = full && hasPermission(Manifest.permission.READ_CALL_LOG) && hasPermission(Manifest.permission.READ_SMS),
            profiles = profiles.read(),
            installUpdates = updater?.installPermission,
            updateStale = updater?.stale == true,
            pendingUpdateBuild = updater?.pendingVersionCode,
            pendingUpdateDetectedAtMs = updater?.pendingDetectedAtMs,
            update = updater?.update,
            // #1079: the honest state of the filter, from the same facts the sinkhole builds its table from.
            // Before this, the key kept its default and a phone with no pack reported `web_filter: ready`.
            webFilter = DnsFilterPolicy.enforcement(
                categoryDomains = blocklist.domains(),
                packStored = blocklist.packStored(),
                blockedCategories = rules.cachedRules()?.webFilter?.blockedCategories ?: emptyList(),
            ),
            miuiPopupState = if (com.familyshield.agent.ui.theme.ChildUxFlags.miuiLockBackstopEnabled) {
                com.familyshield.agent.setup.MiuiBackgroundPopupPolicy.wireGrantState(context)
            } else {
                null
            },
            pinStoreWritable = !secureStore.unreadable,
        )
    }

    private fun hasPermission(permission: String): Boolean =
        ContextCompat.checkSelfPermission(context, permission) == PackageManager.PERMISSION_GRANTED

    /**
     * "Allow all the time": below Android 10 there is one location permission, so the fine grant is the whole
     * of it; from 29 the background grant is separate and is what makes the feature work with the app closed.
     */
    private fun hasBackgroundLocation(): Boolean =
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q) {
            hasPermission(Manifest.permission.ACCESS_FINE_LOCATION)
        } else {
            hasPermission(Manifest.permission.ACCESS_BACKGROUND_LOCATION)
        }

    private companion object {
        const val TAG = "CapabilityReporter"
    }
}
