package com.familyshield.agent.social

import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import java.security.KeyStore
import javax.crypto.KeyGenerator
import javax.crypto.Mac
import javax.crypto.SecretKey

internal fun interface CaptureHmac {
    fun sign(value: String): String
}

internal class AndroidCaptureHmac : CaptureHmac {
    private val key: SecretKey by lazy(LazyThreadSafetyMode.SYNCHRONIZED) {
        val store = KeyStore.getInstance(PROVIDER).apply { load(null) }
        store.getKey(ALIAS, null) as? SecretKey ?: KeyGenerator.getInstance(ALGORITHM, PROVIDER).run {
            init(
                KeyGenParameterSpec.Builder(ALIAS, KeyProperties.PURPOSE_SIGN or KeyProperties.PURPOSE_VERIFY)
                    .setDigests(KeyProperties.DIGEST_SHA256)
                    .build(),
            )
            generateKey()
        }
    }

    override fun sign(value: String): String {
        val mac = Mac.getInstance(ALGORITHM)
        mac.init(key)
        return mac.doFinal(value.toByteArray(Charsets.UTF_8)).joinToString("") { "%02x".format(it) }
    }

    private companion object {
        const val PROVIDER = "AndroidKeyStore"
        const val ALIAS = "osra-visible-capture-v1"
        const val ALGORITHM = "HmacSHA256"
    }
}
