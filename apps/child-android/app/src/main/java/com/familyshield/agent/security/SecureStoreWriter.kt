package com.familyshield.agent.security

/**
 * osra-security#8 F2 follow-up: the secure pairing writes, free of Android types so the failure modes are JVM-testable.
 * Every write is verified by reading it back before the caller may touch plaintext storage or in-memory caches — a
 * fail-closed store drops a write silently, so "returned without throwing" is not "persisted".
 */
class SecureStoreWriter(
    private val unreadable: () -> Boolean,
    private val putString: (String, String?) -> Unit,
    private val getString: (String) -> String?,
    private val putPairingEntries: ((Map<String, String>) -> Boolean)? = null,
    private val putStringCommitted: ((String, String?) -> Boolean)? = null,
) {

    /**
     * Persists [tokenKey]=[deviceJwt] (and [hmacKey] when [hmacSecret] is not null) via a synchronous
     * commit, then verifies all three C1 conditions: `commit() == true`, `!unreadable()`, and exact
     * read-back equality for every written key.
     */
    fun writePairing(tokenKey: String, deviceJwt: String, hmacKey: String, hmacSecret: String?): Boolean {
        if (unreadable()) return false
        val entries = buildMap {
            put(tokenKey, deviceJwt)
            if (hmacSecret != null) put(hmacKey, hmacSecret)
        }
        val committed = if (putPairingEntries != null) {
            putPairingEntries.invoke(entries)
        } else {
            val tokenOk = putStringCommitted?.invoke(tokenKey, deviceJwt) ?: run {
                putString(tokenKey, deviceJwt)
                true
            }
            val hmacOk = if (hmacSecret != null) {
                putStringCommitted?.invoke(hmacKey, hmacSecret) ?: run {
                    putString(hmacKey, hmacSecret)
                    true
                }
            } else {
                true
            }
            tokenOk && hmacOk
        }
        if (!committed || unreadable()) return false
        if (getString(tokenKey) != deviceJwt) return false
        if (hmacSecret != null && getString(hmacKey) != hmacSecret) return false
        return !unreadable()
    }

    /**
     * Moves a legacy plaintext [value] into the secure store. @return the value only when it now reads back from the
     * secure store; null when the store is unreadable or the write was dropped — the caller must then keep the
     * plaintext copy rather than deleting the only credential it holds.
     */
    fun migrate(secureKey: String, value: String): String? {
        if (unreadable()) return null
        val committed = putStringCommitted?.invoke(secureKey, value) ?: run {
            putString(secureKey, value)
            true
        }
        if (!committed || unreadable()) return null
        val readBack = getString(secureKey)
        if (unreadable() || readBack != value) return null
        return value
    }
}
