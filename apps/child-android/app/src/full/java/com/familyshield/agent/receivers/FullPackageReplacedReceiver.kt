package com.familyshield.agent.receivers

import android.content.Context
import com.familyshield.agent.BuildConfig
import com.familyshield.agent.data.AgentSettings
import com.familyshield.agent.di.WorkerEntryPoint
import com.familyshield.agent.network.ApiService
import com.familyshield.agent.update.FullUpdateConfig
import com.familyshield.agent.update.FullUpdateState
import com.familyshield.agent.update.UpdateRecordResult
import com.familyshield.agent.update.UpdateReportPolicy
import dagger.hilt.android.EntryPointAccessors

open class FullPackageReplacedReceiver : PackageReplacedReceiver() {
    override suspend fun alert(context: Context, api: ApiService, settings: AgentSettings) {
        super.alert(context, api, settings)
        val state = FullUpdateState(context)
        val previous = state.updateReport()
        val useStagingTestChannel = BuildConfig.STAGING_UPDATE_ROUTING && settings.usesStagingTestUpdateChannel()
        val channel = previous?.channel ?: FullUpdateConfig.channelForBuild(useStagingTestChannel) ?: return
        val record = state.recordCheckResult(channel, System.currentTimeMillis(), "installed")
        if (record != UpdateRecordResult.WRITTEN) return
        val next = state.updateReport() ?: return
        if (UpdateReportPolicy.shouldReportImmediately(previous, next)) {
            EntryPointAccessors.fromApplication(context, WorkerEntryPoint::class.java)
                .usageReporter().reportCapabilitiesIfChanged()
        }
    }
}
