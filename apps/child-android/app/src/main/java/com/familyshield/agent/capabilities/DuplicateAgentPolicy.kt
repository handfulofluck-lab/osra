package com.familyshield.agent.capabilities

/**
 * ADR-0039 D1: detects when another OSRA Kids edition is installed on the same Android phone.
 *
 * Pure and Android-free: [DuplicateAgentDetector] wraps `PackageManager` and hands each lookup and
 * signing-certificate check here, so every edge case (all six ordered sibling pairs, self-only,
 * spoofed prefixes, read failures, signing-key verification, and the paired/PIN-only guard) is
 * pinned in JVM unit tests.
 */
object DuplicateAgentPolicy {

    /** Closed exact-match set of OSRA Kids Android application IDs (never a prefix match). */
    val KNOWN_PACKAGES: List<String> = listOf(
        "com.osratech.child",
        "com.osratech.osrakids",
        "com.osratech.child.full",
    )

    private val SHA256_HEX = Regex("^[0-9a-f]{64}$")

    enum class LookupResult {
        INSTALLED,
        NOT_FOUND,
        ERROR,
    }

    /** Outcome of verifying a sibling package's Android signing certificate against our known keys. */
    enum class SignatureCheck {
        TRUSTED_KEY,
        FOREIGN_KEY,
        UNREADABLE,
    }

    /**
     * Whether a detected sibling is confirmed signed by one of our own known keys ([OUR_APP]) or
     * must be treated as unverified ([UNVERIFIED]: foreign key, unreadable signature, or no known
     * keys configured in this build).
     */
    enum class SiblingTrust {
        OUR_APP,
        UNVERIFIED,
    }

    sealed class DetectionResult {
        data class Installed(
            val siblingPackage: String,
            val trust: SiblingTrust = SiblingTrust.UNVERIFIED,
        ) : DetectionResult()

        object NotInstalled : DetectionResult()
        object Unknown : DetectionResult()
    }

    /** Target package and verified trust level for the PIN-gated Parent Settings action. */
    data class ParentSettingsTarget(
        val siblingPackage: String,
        val trust: SiblingTrust,
    )

    /** Sibling OSRA Kids package IDs that are not [ownPackage]. */
    fun siblingPackages(ownPackage: String): List<String> =
        KNOWN_PACKAGES.filter { it != ownPackage }

    /** Unreadable signatures always count as [SiblingTrust.UNVERIFIED] (fail closed). */
    fun trustOf(check: SignatureCheck): SiblingTrust = when (check) {
        SignatureCheck.TRUSTED_KEY -> SiblingTrust.OUR_APP
        SignatureCheck.FOREIGN_KEY, SignatureCheck.UNREADABLE -> SiblingTrust.UNVERIFIED
    }

    /** Parses a comma-separated list of 64-hex SHA-256 certificate digests; malformed tokens are dropped. */
    fun parseKnownCertDigests(csv: String): Set<String> = csv
        .split(",")
        .asSequence()
        .map { it.trim().lowercase() }
        .filter { SHA256_HEX.matches(it) }
        .toSet()

    /**
     * Returns the SHA-256 signing certificate set trusted as our own OSRA Kids editions.
     *
     * Release builds (`isDebug == false`) trust ONLY the explicitly configured release certificates
     * (empty when unconfigured -> fail-safe to Android App Info). Only debug builds may additionally
     * trust their own debug/test signing certificate.
     */
    fun trustedCertsForBuild(
        configuredCsv: String,
        ownCertSha256: String?,
        isDebug: Boolean,
    ): Set<String> {
        val base = parseKnownCertDigests(configuredCsv)
        if (!isDebug) return base
        val own = ownCertSha256?.trim()?.lowercase()
        return if (own != null && SHA256_HEX.matches(own)) base + own else base
    }

    /** Decodes a valid 64-character lowercase hex SHA-256 string into its 32 raw bytes. */
    fun hexToBytes(hex: String): ByteArray {
        val normalized = hex.trim().lowercase()
        require(SHA256_HEX.matches(normalized)) { "invalid SHA-256 hex digest" }
        return ByteArray(32) { i ->
            ((Character.digit(normalized[i * 2], 16) shl 4) or Character.digit(normalized[i * 2 + 1], 16)).toByte()
        }
    }

    /**
     * Evaluates whether another OSRA Kids package is installed alongside [ownPackage] and whether
     * its signing certificate matches one of our known keys.
     *
     * - Scans every sibling candidate so an unverified package can never be masked by a genuine
     *   sibling on a 3-app phone: if any installed sibling is [SiblingTrust.UNVERIFIED], returns
     *   that sibling first; otherwise returns the first installed [SiblingTrust.OUR_APP] sibling.
     * - If no sibling is confirmed installed and any lookup returned [LookupResult.ERROR], returns
     *   [DetectionResult.Unknown] so the caller omits `duplicateAgent` from the report and shows
     *   neither "all fine" nor a warning.
     * - Otherwise returns [DetectionResult.NotInstalled].
     */
    fun detect(
        ownPackage: String,
        lookup: (String) -> LookupResult,
        verifySignature: (String) -> SignatureCheck = { SignatureCheck.UNREADABLE },
    ): DetectionResult {
        var sawError = false
        var firstVerified: DetectionResult.Installed? = null
        for (candidate in siblingPackages(ownPackage)) {
            when (lookup(candidate)) {
                LookupResult.INSTALLED -> {
                    val trust = trustOf(verifySignature(candidate))
                    if (trust == SiblingTrust.UNVERIFIED) {
                        return DetectionResult.Installed(candidate, SiblingTrust.UNVERIFIED)
                    }
                    if (firstVerified == null) {
                        firstVerified = DetectionResult.Installed(candidate, SiblingTrust.OUR_APP)
                    }
                }
                LookupResult.NOT_FOUND -> Unit
                LookupResult.ERROR -> sawError = true
            }
        }
        return firstVerified ?: if (sawError) DetectionResult.Unknown else DetectionResult.NotInstalled
    }

    /**
     * Value for `capabilities.duplicateAgent`.
     *
     * Stays `true` for any installed sibling (whether signed by our key or unverified).
     * [DetectionResult.Unknown] maps to `null` so the key is omitted from the wire report instead
     * of claiming `false` ("all fine") or `true` (a false warning).
     */
    fun wireValue(result: DetectionResult): Boolean? = when (result) {
        is DetectionResult.Installed -> true
        DetectionResult.NotInstalled -> false
        DetectionResult.Unknown -> null
    }

    /**
     * Whether to show the calm, button-free notice during unpaired onboarding.
     * Never shown when paired, when no sibling is present, or when the check failed ([DetectionResult.Unknown]).
     */
    fun showUnpairedNotice(result: DetectionResult, selfPaired: Boolean): Boolean =
        !selfPaired && result is DetectionResult.Installed

    /**
     * How the PIN-gated Parent Settings button hands off to the other app.
     *
     * Only a sibling confirmed signed by one of our own known keys ([SiblingTrust.OUR_APP]) may be
     * launched directly; any foreign or unreadable signature ([SiblingTrust.UNVERIFIED]) or missing
     * launch intent opens Android's App Info page instead so the parent is never sent into an
     * unverified look-alike app. Never reads `DevicePolicyManager.activeAdmins`.
     */
    enum class SiblingOpenRoute {
        LAUNCH_OTHER_APP,
        APP_INFO_FALLBACK,
    }

    fun openRoute(trust: SiblingTrust, hasLaunchIntent: Boolean): SiblingOpenRoute =
        if (trust == SiblingTrust.OUR_APP && hasLaunchIntent) {
            SiblingOpenRoute.LAUNCH_OTHER_APP
        } else {
            SiblingOpenRoute.APP_INFO_FALLBACK
        }

    /**
     * Target package + signature trust for the PIN-gated Parent Settings action, or `null` when no
     * action may be offered.
     *
     * Guards:
     * - Never offered while this app is unpaired (`!selfPaired`).
     * - Never targets [ownPackage] (self-uninstall stays behind Remove protection).
     * - Never targets any package outside [KNOWN_PACKAGES].
     * - Never offered on [DetectionResult.NotInstalled] or [DetectionResult.Unknown].
     */
    fun parentSettingsTarget(
        ownPackage: String,
        result: DetectionResult,
        selfPaired: Boolean,
    ): ParentSettingsTarget? {
        if (!selfPaired) return null
        val installed = result as? DetectionResult.Installed ?: return null
        if (installed.siblingPackage == ownPackage) return null
        if (installed.siblingPackage !in KNOWN_PACKAGES) return null
        return ParentSettingsTarget(installed.siblingPackage, installed.trust)
    }

    /** Package ID for the PIN-gated Parent Settings action, or `null` when refused. */
    fun uninstallTarget(
        ownPackage: String,
        result: DetectionResult,
        selfPaired: Boolean,
    ): String? = parentSettingsTarget(ownPackage, result, selfPaired)?.siblingPackage
}

/**
 * Pure JVM, in-memory-only exception window that lets a parent who just passed the PIN gate in
 * Parent Settings open the **verified** sibling OSRA Kids app without the staying app's
 * `BlockActivity` (VPN protection, bedtime, daily limit, or routine) immediately covering it.
 *
 * Security invariants (Ahmed 8302127414):
 * 1. **Lock and SOS always win:** when [lockActive] or [sosShowing] is true, returns `false`
 *    immediately without consulting the grant or calling [verifySibling].
 * 2. **Only that verified sibling package:** Settings, App Info, Package Installer, and every
 *    other package return `false` with zero signature cost.
 * 3. **In-memory only, early end:** never persisted; ends on screen off, pairing change,
 *    app restart, or removal/replacement of the sibling package.
 * 4. **Monotonic running clock:** expires [IDLE_TIMEOUT_MS] (120 s) after the last moment the
 *    verified sibling was in front, and at most [MAX_DURATION_MS] (10 min) after grant.
 * 5. **Live signature re-check on use:** [verifySibling] runs ONLY when the package name matches
 *    and the window is active; a failed re-check clears the window immediately.
 */
class DuplicateAgentRemovalWindow {

    data class ActiveGrant(
        val siblingPackage: String,
        val grantedAtElapsedMs: Long,
        val lastForegroundElapsedMs: Long,
        val pairingDeviceId: String,
    )

    @Volatile
    private var active: ActiveGrant? = null

    fun grant(
        ownPackage: String,
        siblingPackage: String,
        trust: DuplicateAgentPolicy.SiblingTrust,
        pairingDeviceId: String,
        nowElapsedMs: Long,
    ): Boolean {
        if (trust != DuplicateAgentPolicy.SiblingTrust.OUR_APP) return false
        if (siblingPackage == ownPackage || siblingPackage !in DuplicateAgentPolicy.KNOWN_PACKAGES) return false
        if (pairingDeviceId.isBlank()) return false
        active = ActiveGrant(
            siblingPackage = siblingPackage,
            grantedAtElapsedMs = nowElapsedMs,
            lastForegroundElapsedMs = nowElapsedMs,
            pairingDeviceId = pairingDeviceId,
        )
        return true
    }

    fun clear() {
        active = null
    }

    fun onPackageRemovedOrReplaced(packageId: String?) {
        val current = active ?: return
        if (packageId == null || packageId == current.siblingPackage || packageId in DuplicateAgentPolicy.KNOWN_PACKAGES) {
            active = null
        }
    }

    fun isGrantedFor(packageId: String): Boolean = active?.siblingPackage == packageId

    fun shouldExemptBlockOverlay(
        packageId: String,
        inForeground: Boolean,
        lockActive: Boolean,
        sosShowing: Boolean,
        currentPairingDeviceId: String?,
        nowElapsedMs: Long,
        verifySibling: (String) -> Boolean,
    ): Boolean {
        if (lockActive || sosShowing) return false
        val current = active ?: return false
        if (packageId != current.siblingPackage) return false
        if (currentPairingDeviceId.isNullOrBlank() || currentPairingDeviceId != current.pairingDeviceId) {
            active = null
            return false
        }
        val sinceGrant = nowElapsedMs - current.grantedAtElapsedMs
        val sinceFront = nowElapsedMs - current.lastForegroundElapsedMs
        if (sinceGrant < 0L || sinceFront < 0L || sinceGrant >= MAX_DURATION_MS || sinceFront >= IDLE_TIMEOUT_MS) {
            active = null
            return false
        }
        if (!verifySibling(packageId)) {
            active = null
            return false
        }
        if (inForeground) {
            active = current.copy(lastForegroundElapsedMs = nowElapsedMs)
        }
        return true
    }

    companion object {
        const val IDLE_TIMEOUT_MS: Long = 120_000L
        const val MAX_DURATION_MS: Long = 600_000L
    }
}

/** Process-local in-memory holder; cleared automatically on process restart (zero persistence). */
object DuplicateAgentRemovalGrace {
    private val window = DuplicateAgentRemovalWindow()

    fun grant(
        ownPackage: String,
        siblingPackage: String,
        trust: DuplicateAgentPolicy.SiblingTrust,
        pairingDeviceId: String,
        nowElapsedMs: Long,
    ): Boolean = window.grant(ownPackage, siblingPackage, trust, pairingDeviceId, nowElapsedMs)

    fun clear() = window.clear()

    fun onPackageRemovedOrReplaced(packageId: String?) = window.onPackageRemovedOrReplaced(packageId)

    fun isGrantedFor(packageId: String): Boolean = window.isGrantedFor(packageId)

    fun shouldExemptBlockOverlay(
        packageId: String,
        inForeground: Boolean,
        lockActive: Boolean,
        sosShowing: Boolean,
        currentPairingDeviceId: String?,
        nowElapsedMs: Long,
        verifySibling: (String) -> Boolean,
    ): Boolean = window.shouldExemptBlockOverlay(
        packageId = packageId,
        inForeground = inForeground,
        lockActive = lockActive,
        sosShowing = sosShowing,
        currentPairingDeviceId = currentPairingDeviceId,
        nowElapsedMs = nowElapsedMs,
        verifySibling = verifySibling,
    )
}
