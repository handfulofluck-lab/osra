package com.familyshield.agent.receivers

import android.content.Context
import android.content.pm.PackageInfo
import android.content.pm.PackageManager
import com.familyshield.agent.data.AgentSettings
import com.familyshield.agent.network.ApiService
import com.familyshield.agent.network.dto.AlertDto
import kotlinx.coroutines.runBlocking
import org.junit.Test
import org.mockito.ArgumentMatchers.any
import org.mockito.ArgumentMatchers.anyLong
import org.mockito.ArgumentMatchers.anyString
import org.mockito.Mockito.`when`
import org.mockito.Mockito.mock
import org.mockito.Mockito.never
import org.mockito.Mockito.verify

/**
 * #1638 review (Codex, Claude 12:30): the Android edge, not just the policy.
 *
 * Two seams make this testable without a device: `sdkInt` (because `Build.VERSION.SDK_INT` is 0 in a
 * JVM test, so `scan()` would return at the API gate) and `feed` (the platform call, expressed in
 * plain data). The properties below are the ones that cost a parent an alert if they regress.
 */
class InstallCatchUpTest {

    private val now = 1_000_000_000_000L
    private val context: Context = mock(Context::class.java)
    private val pm: PackageManager = mock(PackageManager::class.java)
    private val api: ApiService = mock(ApiService::class.java)
    private val settings: AgentSettings = mock(AgentSettings::class.java)

    private suspend fun seededCatchUp(feed: InstallCatchUp.FeedSnapshot): InstallCatchUp {
        `when`(context.packageName).thenReturn(SELF)
        `when`(context.packageManager).thenReturn(pm)
        `when`(settings.childId()).thenReturn("child-1")
        `when`(settings.installScanAtMs()).thenReturn(now - 60_000L)
        `when`(settings.installScanSequence()).thenReturn(5L)
        `when`(settings.installScanBoot()).thenReturn(3)
        `when`(settings.installAlertTimestamp(anyString())).thenReturn(null)
        return InstallCatchUp(
            context = context,
            api = api,
            settings = settings,
            nowMs = { now },
            bootCount = { 3 },
            sdkInt = 33,
            feed = { feed },
        )
    }

    @Test
    fun `a metadata read that failed holds the watermark instead of passing the package`() = runBlocking {
        val catchUp = seededCatchUp(InstallCatchUp.FeedSnapshot.Changed(6L, listOf(CANDIDATE)))
        `when`(pm.getPackageInfo(CANDIDATE, 0)).thenThrow(SecurityException("transient"))

        catchUp.scan()

        // Mutant: treat an unreadable package as handled and the cursor moves past an app that may be
        // installed — the alert is then lost for good, because the feed never reports it again.
        verify(settings, never()).recordInstallScan(anyLong(), any(), any())
    }

    @Test
    fun `a package that is genuinely gone lets the tick finish`() = runBlocking {
        val catchUp = seededCatchUp(InstallCatchUp.FeedSnapshot.Changed(6L, listOf(CANDIDATE)))
        val missing: PackageManager.NameNotFoundException = mock(PackageManager.NameNotFoundException::class.java)
        `when`(pm.getPackageInfo(CANDIDATE, 0)).thenThrow(missing)

        catchUp.scan()

        // The feed's report is stale. Holding here would re-read the same dead package every tick and
        // never advance, which is a silent catch-up outage for every later install.
        verify(settings).recordInstallScan(anyLong(), any(), any())
    }

    @Test
    fun `a feed that threw holds the watermark`() = runBlocking {
        val catchUp = seededCatchUp(InstallCatchUp.FeedSnapshot.Failed)

        catchUp.scan()

        verify(settings, never()).recordInstallScan(anyLong(), any(), any())
    }

    @Test
    fun `an install after the last scan posts with the shared key and records the throttle`() = runBlocking {
        val catchUp = seededCatchUp(InstallCatchUp.FeedSnapshot.Changed(6L, listOf(CANDIDATE)))
        val info: PackageInfo = mock(PackageInfo::class.java)
        info.firstInstallTime = now - 1_000L
        info.lastUpdateTime = now - 1_000L
        `when`(pm.getPackageInfo(CANDIDATE, 0)).thenReturn(info)

        catchUp.scan()

        verify(api).postInternalAlert(any(AlertDto::class.java))
        verify(settings).recordInstallAlert(CANDIDATE, now)
        verify(settings).recordInstallScan(anyLong(), any(), any())
    }

    @Test
    fun `an update of an app installed before the scan posts nothing`() = runBlocking {
        val catchUp = seededCatchUp(InstallCatchUp.FeedSnapshot.Changed(6L, listOf(CANDIDATE)))
        val info: PackageInfo = mock(PackageInfo::class.java)
        info.firstInstallTime = now - 86_400_000L
        info.lastUpdateTime = now - 1_000L
        `when`(pm.getPackageInfo(CANDIDATE, 0)).thenReturn(info)

        catchUp.scan()

        verify(api, never()).postInternalAlert(any(AlertDto::class.java))
        verify(settings).recordInstallScan(anyLong(), any(), any())
    }

    private companion object {
        const val SELF = "com.familyshield.agent"
        const val CANDIDATE = "com.example.chat"
    }
}
