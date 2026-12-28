package com.familyshield.agent.security

import java.security.MessageDigest
import java.security.SecureRandom
import javax.crypto.SecretKeyFactory
import javax.crypto.spec.PBEKeySpec

/**
 * Pure, dependency-free parent-PIN hashing and verification (ADR-0010). Kept free of Android types
 * so the whole policy is unit-tested on the JVM. The PIN gates every protection-removal action on
 * the device — disabling Device Admin, re-pairing, stopping the lock overlay — so it must never be
 * stored or compared in the clear.
 *
 * Storage format: `pbkdf2$<iterations>$<saltB64>$<hashB64>`. Verification is constant-time.
 */
object ParentPin {
    private const val ITERATIONS = 120_000
    private const val KEY_BITS = 256
    private const val SALT_BYTES = 16
    const val MIN_LENGTH = 4
    const val MAX_LENGTH = 8

    /**
     * Structured validation failure reasons (#1148) so UI callers localize the error message via
     * Android string resources while JVM callers/vectors keep [validationError] unchanged.
     */
    enum class ValidationReason {
        TOO_SHORT,
        TOO_LONG,
        DIGITS_ONLY,
        ALL_SAME_DIGIT,
        WEAK_PIN,
    }

    fun validationReason(pin: String): ValidationReason? {
        val normalized = Digits.normalize(pin)
        return when {
            normalized.length < MIN_LENGTH -> ValidationReason.TOO_SHORT
            normalized.length > MAX_LENGTH -> ValidationReason.TOO_LONG
            !Digits.isAsciiDigits(normalized) -> ValidationReason.DIGITS_ONLY
            normalized.toSet().size == 1 -> ValidationReason.ALL_SAME_DIGIT
            normalized in WEAK_PINS -> ValidationReason.WEAK_PIN
            else -> null
        }
    }

    /**
     * A PIN is 4–8 digits. Returns null when acceptable, else an English reason (kept for shared
     * cross-platform JVM vectors; Android UI callers use [validationReason] + `R.string.pin_error_*`).
     *
     * `٠–٩` and `۰–۹` are accepted as the digits they are (#771): the value is normalised before the
     * length, digit and weak-PIN checks, and [hash]/[verify] normalise the same way, so a PIN typed on
     * an Arabic keyboard is the same PIN typed on any other.
     */
    fun validationError(pin: String): String? = when (validationReason(pin)) {
        ValidationReason.TOO_SHORT -> "PIN must be at least $MIN_LENGTH digits."
        ValidationReason.TOO_LONG -> "PIN must be at most $MAX_LENGTH digits."
        ValidationReason.DIGITS_ONLY -> "PIN must be digits only."
        ValidationReason.ALL_SAME_DIGIT -> "Choose a PIN that is not all the same digit."
        ValidationReason.WEAK_PIN -> "Choose a less predictable PIN."
        null -> null
    }

    /**
     * True when [pin] has a length a stored PIN can have. Named and public because the guard is the part
     * that can be pinned on the JVM: Android's PBKDF2 provider **throws** on an empty password while the
     * JDK's computes a hash, so a unit test that only calls [verify] passes for the wrong reason — the
     * hash simply does not match. osra-security#17 is the device half of that difference.
     */
    fun hasAcceptedLength(pin: String): Boolean = Digits.normalize(pin).length in MIN_LENGTH..MAX_LENGTH

    /**
     * #1108 (Ahmed's R3, condition 6): true only for the exact value this class writes,
     * `pbkdf2$120000$<base64 of 16 bytes>$<base64 of 32 bytes>`. A PIN set from the parent app arrives
     * already hashed (the API derives it, option A); anything else (another iteration count, a short salt,
     * a plain PIN) is refused rather than stored.
     */
    fun isPrehashed(value: String?): Boolean {
        if (value == null) return false
        val m = PREHASHED.matchEntire(value) ?: return false
        val salt = runCatching { unb64(m.groupValues[1]) }.getOrNull() ?: return false
        val hash = runCatching { unb64(m.groupValues[2]) }.getOrNull() ?: return false
        return salt.size == SALT_BYTES && hash.size == KEY_BITS / 8
    }

    private val PREHASHED = Regex("^pbkdf2\\$" + ITERATIONS + "\\$([A-Za-z0-9+/]{22}==)\\$([A-Za-z0-9+/]{43}=)$")

    /** Hashes [pin] with a fresh random salt into the storable string. */
    fun hash(pin: String, random: SecureRandom = SecureRandom()): String {
        val salt = ByteArray(SALT_BYTES).also { random.nextBytes(it) }
        val hash = pbkdf2(Digits.normalize(pin), salt, ITERATIONS)
        return "pbkdf2\$$ITERATIONS\$${b64(salt)}\$${b64(hash)}"
    }

    /**
     * Constant-time check of [pin] against a [stored] hash; false on any malformed input.
     *
     * osra-security#17: an **empty** PIN used to reach PBKDF2, which can throw `IllegalArgumentException`
     * on Android. The throw crossed into the UI and took the agent process down, and enforcement stopped
     * with it. Every path out of here is now a boolean: a blank, too-short or too-long input is a wrong
     * PIN, and the key derivation is wrapped so nothing it throws reaches a caller.
     */
    /**
     * The same check with the key-derivation function as a parameter, so a JVM test can see what [verify]
     * actually does. Claude's fault m1 — the pre-fix `verify`, with neither the length guard nor the
     * `runCatching` — came back **green** against a suite that only called `verify`: Android's PBKDF2
     * provider throws on an empty password while the JDK's returns a hash, so the broken version answered
     * `false` too, for the wrong reason. The two rows in `ParentPinTest` use a throwing KDF and a
     * recording one, which is the only way to pin the guard and the catch on this side of the device.
     */
    /** Which form a stored value matched, so a legacy value can be upgraded on first use. */
    enum class Match { NONE, NORMALIZED, LEGACY_FORM }

    internal fun verify(
        pin: String,
        stored: String?,
        kdf: (String, ByteArray, Int) -> ByteArray = ::pbkdf2,
    ): Boolean = verifyMatch(pin, stored, kdf) != Match.NONE

    /**
     * The check with a report. `NORMALIZED` is every PIN set from #771 on. `LEGACY_FORM` is a PIN that was
     * stored before #771 from an Arabic keyboard: `validationError` accepted those digits, so `hash` wrote
     * the PBKDF2 of the string **as typed**. The second path accepts only that exact string, so it weakens
     * nothing; [ParentPinStore] re-hashes the normalised PIN when it sees this match, and the legacy value
     * is gone on first use (Fable, R3 on #797/#818).
     */
    internal fun verifyMatch(
        pin: String,
        stored: String?,
        kdf: (String, ByteArray, Int) -> ByteArray = ::pbkdf2,
    ): Match {
        if (stored.isNullOrBlank()) return Match.NONE
        val normalized = Digits.normalize(pin)
        // A PIN outside the accepted length cannot match one that was hashed, and PBKDF2 refuses some
        // of those inputs outright. Reject before the KDF rather than after it throws.
        if (!hasAcceptedLength(normalized)) return Match.NONE
        val parts = stored.split("$")
        if (parts.size != 4 || parts[0] != "pbkdf2") return Match.NONE
        val iterations = parts[1].toIntOrNull() ?: return Match.NONE
        val salt = runCatching { unb64(parts[2]) }.getOrNull() ?: return Match.NONE
        val expected = runCatching { unb64(parts[3]) }.getOrNull() ?: return Match.NONE
        fun matches(candidate: String): Boolean {
            val actual = runCatching { kdf(candidate, salt, iterations) }.getOrNull() ?: return false
            return constantTimeEquals(expected, actual)
        }
        if (matches(normalized)) return Match.NORMALIZED
        if (pin != normalized && matches(pin)) return Match.LEGACY_FORM
        return Match.NONE
    }

    /**
     * The pre-#771 writer, which hashed the string exactly as typed. Kept so a test can build the value an
     * Arabic-keyboard install stored; production only reads such a value, never writes a new one.
     */
    internal fun hashAsTyped(pin: String, random: SecureRandom = SecureRandom()): String {
        val salt = ByteArray(SALT_BYTES).also { random.nextBytes(it) }
        val hash = pbkdf2(pin, salt, ITERATIONS)
        return "pbkdf2\$$ITERATIONS\$${b64(salt)}\$${b64(hash)}"
    }

    /** The hash that replaces a legacy value on first successful use, or null when no upgrade is due. */
    internal fun upgradedStoredHashOnUse(match: Match, pin: String): String? =
        if (match == Match.LEGACY_FORM) hash(pin) else null

    private fun pbkdf2(pin: String, salt: ByteArray, iterations: Int): ByteArray {
        val spec = PBEKeySpec(pin.toCharArray(), salt, iterations, KEY_BITS)
        return SecretKeyFactory.getInstance("PBKDF2WithHmacSHA256").generateSecret(spec).encoded
    }

    private fun constantTimeEquals(a: ByteArray, b: ByteArray): Boolean = MessageDigest.isEqual(a, b)

    private fun b64(bytes: ByteArray): String = java.util.Base64.getEncoder().encodeToString(bytes)
    private fun unb64(s: String): ByteArray = java.util.Base64.getDecoder().decode(s)

    private val WEAK_PINS = setOf("1234", "0000", "1111", "1212", "12345", "123456", "111111", "654321")
}
