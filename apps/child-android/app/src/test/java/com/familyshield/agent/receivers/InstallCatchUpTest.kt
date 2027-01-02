package com.familyshield.agent.receivers

import android.content.Context
import android.content.pm.PackageInfo
import android.content.pm.PackageManager
import com.familyshield.agent.data.InstallAlertState
import com.familyshield.agent.network.ApiService
import com.familyshield.agent.telemetry.CapturedAt
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test
import org.mockito.Mockito.`when`
import org.mockito.Mockito.mock
import org.mockito.Mockito.verifyNoInteractions
import org.mockito.Mockito.withSettings

/**
 * #1638 review (Codex, Claude 12:30): the Android edge, not just the policy.
 *
 * Two seams make this testable without a device: `sdkInt` (because `Build.VERSION.SDK_INT` is 0 in a
 * JVM test, so `scan()` would return at the API gate) and `feed` (the platform call, expressed in
 * plain data). The state is a plain fake rather than a mock: [InstallAlertState] exists so a stubbed
 * `suspend` call cannot hang the fixture the way Mockito does on a final DataStore class.
 *
 * The properties below are the ones that cost a parent an alert if they regress.
 */
class InstallCatchUpTest {

    private val now = 1_000_000_000_000L
    private val context: Context = mock(Context::class.java)
    private val pm: PackageManager = mock(PackageManager::class.java)
    private val api: ApiService = mock(ApiService::class.java)
    private val state = FakeInstallAlertState()

    private fun seededCatchUp(feed: InstallCatchUp.FeedSnapshot, api: ApiService = this.api): InstallCatchUp {
        `when`(context.packageName).thenReturn(SELF)
        `when`(context.packageManager).thenReturn(pm)
        state.pairedChildId = "child-1"
        state.scanAt = now - 60_000L
        state.sequence = 5L
        state.boot = 3
        return InstallCatchUp(
            context = context,
            api = api,
            settings = state,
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
        assertNull("watermark must not move", state.recordedScanAt)
    }

    @Test
    fun `a package that is genuinely gone lets the tick finish`() = runBlocking {
        val catchUp = seededCatchUp(InstallCatchUp.FeedSnapshot.Changed(6L, listOf(CANDIDATE)))
        val missing: PackageManager.NameNotFoundException = mock(PackageManager.NameNotFoundException::class.java)
        `when`(pm.getPackageInfo(CANDIDATE, 0)).thenThrow(missing)

        catchUp.scan()

        // The feed's report is stale. Holding here would re-read the same dead package every tick and
        // never advance, which is a silent catch-up outage for every later install.
        assertEquals(now, state.recordedScanAt ?: -1L)
        assertEquals(6L, state.recordedSequence ?: -1L)
    }

    @Test
    fun `a feed that threw holds the watermark`() = runBlocking {
        val catchUp = seededCatchUp(InstallCatchUp.FeedSnapshot.Failed)

        catchUp.scan()

        assertNull(state.recordedScanAt)
    }

    @Test
    fun `an install after the last scan posts with the shared key and records the throttle`() = runBlocking {
        val catchUp = seededCatchUp(InstallCatchUp.FeedSnapshot.Changed(6L, listOf(CANDIDATE)))
        val info: PackageInfo = mock(PackageInfo::class.java)
        info.firstInstallTime = now - 1_000L
        info.lastUpdateTime = now - 1_000L
        `when`(pm.getPackageInfo(CANDIDATE, 0)).thenReturn(info)

        catchUp.scan()

        // recordInstallAlert runs only after the POST is accepted, so this is also the proof it was made.
        assertEquals(now, state.alertAt(CANDIDATE) ?: -1L)
        assertEquals(now, state.recordedScanAt ?: -1L)
    }

    /** Mutant: drop the `appInfoShared()` line in `InstallAlertDelivery.deliver`, and the alert goes out. */
    @Test
    fun `without Agree an install is neither posted nor kept for later`() = runBlocking {
        val catchUp = seededCatchUp(InstallCatchUp.FeedSnapshot.Changed(6L, listOf(CANDIDATE)))
        state.shared = false
        val info: PackageInfo = mock(PackageInfo::class.java)
        info.firstInstallTime = now - 1_000L
        info.lastUpdateTime = now - 1_000L
        `when`(pm.getPackageInfo(CANDIDATE, 0)).thenReturn(info)

        catchUp.scan()

        verifyNoInteractions(api)
        assertNull(state.alertAt(CANDIDATE))
        assertEquals("the scan moves on", now, state.recordedScanAt ?: -1L)
    }

    @Test
    fun `an update of an app installed before the scan posts nothing`() = runBlocking {
        val catchUp = seededCatchUp(InstallCatchUp.FeedSnapshot.Changed(6L, listOf(CANDIDATE)))
        val info: PackageInfo = mock(PackageInfo::class.java)
        info.firstInstallTime = now - 86_400_000L
        info.lastUpdateTime = now - 1_000L
        `when`(pm.getPackageInfo(CANDIDATE, 0)).thenReturn(info)

        catchUp.scan()

        assertNull("an update is not an install", state.alertAt(CANDIDATE))
        assertEquals(now, state.recordedScanAt ?: -1L)
    }

    // Mutants: no number on the alert; the number of the present in the catch-up.
    @Test
    fun `an install names the plan number of the moment it was seen, also on a later try`() = runBlocking {
        val numbers = mutableListOf<Any?>()
        var offline = true
        val api = mock(ApiService::class.java, withSettings().defaultAnswer {
            if (it.method.name == "postInternalAlert") { numbers += it.arguments[1]; if (offline) throw java.io.IOException("offline") }
            Unit
        })
        val catchUp = seededCatchUp(InstallCatchUp.FeedSnapshot.Changed(6L, listOf(CANDIDATE, "com.example.found")), api)
        val info: PackageInfo = mock(PackageInfo::class.java)
        info.firstInstallTime = now - 1_000L
        info.lastUpdateTime = now - 1_000L
        for (app in listOf(CANDIDATE, "com.example.found")) `when`(pm.getPackageInfo(app, 0)).thenReturn(info)
        state.plan = 4
        InstallAlertDelivery(context, api, state, nowMs = { now }, clock = { CapturedAt(0, null) }).deliverFromBroadcast(CANDIDATE, replacing = false)
        state.plan = 6
        offline = false
        catchUp.scan()
        assertEquals("heard while 4 ran; heard while 4 ran; only found", listOf(4, 4, null), numbers)
    }

    @Test
    fun `an unpaired phone makes no POST from broadcast delivery`() = runBlocking {
        `when`(context.packageName).thenReturn(SELF)
        `when`(context.packageManager).thenReturn(pm)
        state.pairedChildId = null
        val info: PackageInfo = mock(PackageInfo::class.java)
        info.firstInstallTime = now - 1_000L
        info.lastUpdateTime = now - 1_000L
        `when`(pm.getPackageInfo(CANDIDATE, 0)).thenReturn(info)

        val outcome = InstallAlertDelivery(context, api, state, nowMs = { now }, clock = { CapturedAt(0, null) })
            .deliverFromBroadcast(CANDIDATE, replacing = false)

        // Mutant: drop the `settings.childId() ?: return Outcome.SETTLED` guard in
        // InstallAlertDelivery.deliver() and an unpaired broadcast path calls postInternalAlert
        // with childId = null, tripping SignatureInterceptor and sending an unsigned POST.
        assertEquals(InstallAlertDelivery.Outcome.SETTLED, outcome)
        verifyNoInteractions(api)
        assertNull("unpaired phone must not record an install alert", state.alertAt(CANDIDATE))
    }

    private class FakeInstallAlertState : InstallAlertState {
        var pairedChildId: String? = null
        var scanAt: Long? = null
        var sequence: Long? = null
        var boot: Int? = null
        var recordedScanAt: Long? = null
        var recordedSequence: Long? = null
        private val alertTimes = mutableMapOf<String, Long>()

        override suspend fun childId(): String? = pairedChildId
        var shared = true
        override suspend fun appInfoShared(): Boolean = shared
        override suspend fun deviceId(): String? = "device-1"
        override suspend fun installAlertTimestamp(packageId: String): Long? = alertTimes[packageId]
        override suspend fun recordInstallAlert(packageId: String, nowMs: Long) {
            alertTimes[packageId] = nowMs
        }
        override suspend fun installScanAtMs(): Long? = scanAt
        override suspend fun installScanSequence(): Long? = sequence
        override suspend fun installScanBoot(): Int? = boot
        var plan: Int? = null
        override fun consentPeriodSync(): String? = null
        override fun planVersionSync(): Int? = plan
        override suspend fun installScanPeriod(): String? = null
        override suspend fun recordInstallScan(scanAtMs: Long, sequence: Long?, bootCount: Int?, period: String?) {
            recordedScanAt = scanAtMs
            recordedSequence = sequence
            boot = bootCount
        }

        fun alertAt(packageId: String): Long? = alertTimes[packageId]
    }

    private companion object {
        const val SELF = "com.familyshield.agent"
        const val CANDIDATE = "com.example.chat"
    }
}
