package com.familyshield.agent.capabilities

import android.content.Context
import android.content.pm.PackageManager
import android.os.Build
import android.util.Log
import com.familyshield.agent.BuildConfig

/**
 * Android edge for [DuplicateAgentPolicy]: queries [PackageManager] for the closed sibling IDs
 * declared in `<queries>` (no `QUERY_ALL_PACKAGES`). Any unexpected failure becomes
 * [DuplicateAgentPolicy.LookupResult.ERROR] so the report omits `duplicateAgent` instead of
 * guessing.
 */
class DuplicateAgentDetector(private val context: Context) {

    fun detect(): DuplicateAgentPolicy.DetectionResult =
        DuplicateAgentPolicy.detect(ownPackage = context.packageName) { pkg ->
            lookup(pkg)
        }

    private fun lookup(packageName: String): DuplicateAgentPolicy.LookupResult = try {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            context.packageManager.getPackageInfo(packageName, PackageManager.PackageInfoFlags.of(0L))
        } else {
            @Suppress("DEPRECATION")
            context.packageManager.getPackageInfo(packageName, 0)
        }
        DuplicateAgentPolicy.LookupResult.INSTALLED
    } catch (_: PackageManager.NameNotFoundException) {
        DuplicateAgentPolicy.LookupResult.NOT_FOUND
    } catch (e: Exception) {
        // Release logs never include package names or raw exception messages/stack traces.
        if (BuildConfig.DEBUG) {
            Log.w(TAG, "sibling check failed: ${e.javaClass.simpleName}", e)
        } else {
            Log.w(TAG, "sibling check failed: ${e.javaClass.simpleName}")
        }
        DuplicateAgentPolicy.LookupResult.ERROR
    }

    private companion object {
        const val TAG = "DuplicateAgentDetector"
    }
}
