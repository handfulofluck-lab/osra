package com.familyshield.agent.capabilities

import android.content.Context
import android.content.pm.PackageManager
import android.os.Build
import android.util.Log
import com.familyshield.agent.BuildConfig
import java.security.MessageDigest

/**
 * Android edge for [DuplicateAgentPolicy]: queries [PackageManager] for the closed sibling IDs
 * declared in `<queries>` (no `QUERY_ALL_PACKAGES`), and verifies any installed sibling's Android
 * signing certificate via `hasSigningCertificate` (matching `FullUpdater`) before allowing Parent
 * settings to launch it. Any unexpected read failure becomes [DuplicateAgentPolicy.LookupResult.ERROR]
 * (for existence) or [DuplicateAgentPolicy.SignatureCheck.UNREADABLE] (for signature -> treated as
 * foreign -> App Info only).
 */
class DuplicateAgentDetector(private val context: Context) {

    fun detect(): DuplicateAgentPolicy.DetectionResult {
        val trustedCerts by lazy {
            DuplicateAgentPolicy.trustedCertsForBuild(
                configuredCsv = BuildConfig.KNOWN_OSRA_SIBLING_CERT_SHA256S,
                ownCertSha256 = if (BuildConfig.DEBUG) readSingleSignerSha256(context.packageName) else null,
                isDebug = BuildConfig.DEBUG,
            )
        }
        return DuplicateAgentPolicy.detect(
            ownPackage = context.packageName,
            lookup = ::lookup,
            verifySignature = { pkg -> verifySignature(pkg, trustedCerts) },
        )
    }

    /**
     * Re-verifies a single candidate package on demand (used by [DuplicateAgentRemovalGrace] only
     * when the package name already matches the active removal grant).
     */
    fun isVerifiedSibling(packageName: String): Boolean {
        if (packageName == context.packageName || packageName !in DuplicateAgentPolicy.KNOWN_PACKAGES) {
            return false
        }
        if (lookup(packageName) != DuplicateAgentPolicy.LookupResult.INSTALLED) return false
        val trustedCerts = DuplicateAgentPolicy.trustedCertsForBuild(
            configuredCsv = BuildConfig.KNOWN_OSRA_SIBLING_CERT_SHA256S,
            ownCertSha256 = if (BuildConfig.DEBUG) readSingleSignerSha256(context.packageName) else null,
            isDebug = BuildConfig.DEBUG,
        )
        return DuplicateAgentPolicy.trustOf(verifySignature(packageName, trustedCerts)) ==
            DuplicateAgentPolicy.SiblingTrust.OUR_APP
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
        logFailure("sibling check failed", e)
        DuplicateAgentPolicy.LookupResult.ERROR
    }

    private fun verifySignature(
        packageName: String,
        trustedCerts: Set<String>,
    ): DuplicateAgentPolicy.SignatureCheck {
        return try {
            val pm = context.packageManager
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
                val info = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                    pm.getPackageInfo(
                        packageName,
                        PackageManager.PackageInfoFlags.of(PackageManager.GET_SIGNING_CERTIFICATES.toLong()),
                    )
                } else {
                    @Suppress("DEPRECATION")
                    pm.getPackageInfo(packageName, PackageManager.GET_SIGNING_CERTIFICATES)
                }
                val signingInfo = info.signingInfo
                    ?: return DuplicateAgentPolicy.SignatureCheck.UNREADABLE
                if (signingInfo.hasMultipleSigners()) {
                    return DuplicateAgentPolicy.SignatureCheck.FOREIGN_KEY
                }
                val signers = signingInfo.apkContentsSigners.orEmpty()
                if (signers.size != 1) {
                    return DuplicateAgentPolicy.SignatureCheck.UNREADABLE
                }
                val matched = trustedCerts.any { hex ->
                    pm.hasSigningCertificate(
                        packageName,
                        DuplicateAgentPolicy.hexToBytes(hex),
                        PackageManager.CERT_INPUT_SHA256,
                    )
                }
                if (matched) DuplicateAgentPolicy.SignatureCheck.TRUSTED_KEY
                else DuplicateAgentPolicy.SignatureCheck.FOREIGN_KEY
            } else {
                val digest = readSingleSignerSha256(packageName)
                    ?: return DuplicateAgentPolicy.SignatureCheck.UNREADABLE
                if (digest in trustedCerts) DuplicateAgentPolicy.SignatureCheck.TRUSTED_KEY
                else DuplicateAgentPolicy.SignatureCheck.FOREIGN_KEY
            }
        } catch (e: Exception) {
            logFailure("sibling signature check failed", e)
            DuplicateAgentPolicy.SignatureCheck.UNREADABLE
        }
    }

    private fun readSingleSignerSha256(packageName: String): String? {
        return try {
            val pm = context.packageManager
            val rawCert = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
                val info = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                    pm.getPackageInfo(
                        packageName,
                        PackageManager.PackageInfoFlags.of(PackageManager.GET_SIGNING_CERTIFICATES.toLong()),
                    )
                } else {
                    @Suppress("DEPRECATION")
                    pm.getPackageInfo(packageName, PackageManager.GET_SIGNING_CERTIFICATES)
                }
                val signingInfo = info.signingInfo ?: return null
                if (signingInfo.hasMultipleSigners()) return null
                val signers = signingInfo.apkContentsSigners.orEmpty()
                if (signers.size != 1) return null
                signers[0].toByteArray()
            } else {
                @Suppress("DEPRECATION")
                val signers = pm.getPackageInfo(packageName, PackageManager.GET_SIGNATURES).signatures.orEmpty()
                if (signers.size != 1) return null
                signers[0].toByteArray()
            }
            MessageDigest.getInstance("SHA-256")
                .digest(rawCert)
                .joinToString("") { "%02x".format(it) }
        } catch (_: Exception) {
            null
        }
    }

    private fun logFailure(prefix: String, e: Exception) {
        // Release logs never include package names or raw exception messages/stack traces.
        if (BuildConfig.DEBUG) {
            Log.w(TAG, "$prefix: ${e.javaClass.simpleName}", e)
        } else {
            Log.w(TAG, "$prefix: ${e.javaClass.simpleName}")
        }
    }

    private companion object {
        const val TAG = "DuplicateAgentDetector"
    }
}
