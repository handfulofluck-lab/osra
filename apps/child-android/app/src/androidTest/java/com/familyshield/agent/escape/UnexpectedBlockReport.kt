package com.familyshield.agent.escape

import android.app.Activity
import android.app.Application
import android.app.Instrumentation
import android.os.Bundle
import androidx.test.runner.lifecycle.ActivityLifecycleMonitorRegistry
import androidx.test.runner.lifecycle.Stage
import com.familyshield.agent.enforcement.BlockActivity
import java.io.Closeable
import java.time.Instant
import java.util.Collections
import java.util.concurrent.CopyOnWriteArrayList

/**
 * #2453 (8148193115): records any unexpected [BlockActivity] that appears during a test that blocks
 * nothing, naming the blocked app package, block reason, when the block began (ISO-8601 UTC and
 * signed offset from test start), lifecycle phase, and cached rules version.
 */
internal object UnexpectedBlockReport {

    data class Sighting(
        val packageId: String?,
        val reason: String?,
        val beganAtMs: Long,
        val phase: String,
    )

    fun format(
        sightings: List<Sighting>,
        testStartedAtMs: Long,
        rulesVersion: Int?,
    ): String {
        val rulesPart = "rulesVersion=${rulesVersion ?: "null"}"
        if (sightings.isEmpty()) {
            return "block=none $rulesPart"
        }
        val rendered = sightings.joinToString("; ") { s ->
            val app = s.packageId?.trim()?.ifEmpty { null } ?: "unknown"
            val reason = s.reason?.trim()?.ifEmpty { null } ?: "unknown"
            val delta = s.beganAtMs - testStartedAtMs
            val sign = if (delta >= 0L) "+" else ""
            val iso = Instant.ofEpochMilli(s.beganAtMs).toString()
            "app=$app reason=$reason began=$iso (${sign}${delta}ms) phase=${s.phase}"
        }
        return "block=[$rendered] $rulesPart"
    }
}

/**
 * Lightweight test-only lifecycle recorder for unexpected [BlockActivity] appearances.
 * Zero production code changes.
 */
internal class UnexpectedBlockRecorder(
    private val app: Application,
    private val instrumentation: Instrumentation,
    private val rulesVersionProvider: () -> Int?,
    private val clock: () -> Long = { System.currentTimeMillis() },
) : Closeable {

    private var testStartedAtMs: Long = 0L
    private var registered = false
    private val sightings = CopyOnWriteArrayList<UnexpectedBlockReport.Sighting>()
    private val freshlyCreatedIds = Collections.synchronizedSet(HashSet<Int>())

    private val callbacks = object : SimpleActivityLifecycleCallbacks() {
        override fun onActivityCreated(activity: Activity, savedInstanceState: Bundle?) {
            if (activity !is BlockActivity) return
            val pkg = activity.intent?.getStringExtra(BlockActivity.EXTRA_PACKAGE)
            val reason = activity.intent?.getStringExtra(BlockActivity.EXTRA_REASON)
            freshlyCreatedIds.add(System.identityHashCode(activity))
            sightings.add(UnexpectedBlockReport.Sighting(pkg, reason, clock(), "created"))
        }

        override fun onActivityResumed(activity: Activity) {
            if (activity !is BlockActivity) return
            val pkg = activity.intent?.getStringExtra(BlockActivity.EXTRA_PACKAGE)
            val reason = activity.intent?.getStringExtra(BlockActivity.EXTRA_REASON)
            val wasJustCreated = freshlyCreatedIds.remove(System.identityHashCode(activity))
            val last = sightings.lastOrNull()
            if (wasJustCreated && last != null && last.phase == "created" && last.packageId == pkg && last.reason == reason) {
                return
            }
            sightings.add(UnexpectedBlockReport.Sighting(pkg, reason, clock(), "resumed"))
        }

        override fun onActivityDestroyed(activity: Activity) {
            if (activity is BlockActivity) {
                freshlyCreatedIds.remove(System.identityHashCode(activity))
            }
        }
    }

    fun start() {
        testStartedAtMs = clock()
        sightings.clear()
        freshlyCreatedIds.clear()
        snapshotExistingBlocks()
        app.registerActivityLifecycleCallbacks(callbacks)
        registered = true
    }

    private fun snapshotExistingBlocks() {
        val stages = listOf(
            Stage.PRE_ON_CREATE,
            Stage.CREATED,
            Stage.STARTED,
            Stage.RESUMED,
            Stage.PAUSED,
            Stage.STOPPED,
        )
        runCatching {
            instrumentation.runOnMainSync {
                val monitor = ActivityLifecycleMonitorRegistry.getInstance()
                val existing = stages
                    .flatMap { stage -> monitor.getActivitiesInStage(stage) }
                    .filterIsInstance<BlockActivity>()
                    .distinct()
                for (block in existing) {
                    if (!block.isFinishing && !block.isDestroyed) {
                        val pkg = block.intent?.getStringExtra(BlockActivity.EXTRA_PACKAGE)
                        val reason = block.intent?.getStringExtra(BlockActivity.EXTRA_REASON)
                        sightings.add(UnexpectedBlockReport.Sighting(pkg, reason, testStartedAtMs, "preexisting"))
                    }
                }
            }
        }
    }

    fun hasSightings(): Boolean = sightings.isNotEmpty()

    fun describe(): String = runCatching {
        UnexpectedBlockReport.format(
            sightings = sightings.toList(),
            testStartedAtMs = testStartedAtMs,
            rulesVersion = runCatching { rulesVersionProvider() }.getOrNull(),
        )
    }.getOrElse { "block=unavailable(${it.javaClass.simpleName})" }

    override fun close() {
        if (registered) {
            runCatching { app.unregisterActivityLifecycleCallbacks(callbacks) }
            registered = false
        }
    }
}
