package com.example.hw

import android.content.Context
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.Base64
import java.nio.charset.StandardCharsets
import java.security.KeyStore
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

internal object PushCredentialStore {
    private const val PREFS = "groupim_push_credentials"
    private const val KEY_ALIAS = "groupim_push_token_key"

    fun save(
        context: Context,
        token: String,
        deviceId: String,
        userId: String,
        nickname: String,
        pushUrl: String
    ) {
        require(token.isNotBlank() && deviceId.length in 8..128)
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.ENCRYPT_MODE, getOrCreateKey())
        val encrypted = cipher.doFinal(token.toByteArray(StandardCharsets.UTF_8))
        context.getSharedPreferences(PREFS, Context.MODE_PRIVATE).edit()
            .putString("token_iv", Base64.encodeToString(cipher.iv, Base64.NO_WRAP))
            .putString("token_data", Base64.encodeToString(encrypted, Base64.NO_WRAP))
            .putString("device_id", deviceId)
            .putString("user_id", userId)
            .putString("nickname", nickname)
            .putString("push_url", pushUrl)
            .apply()
    }

    fun read(context: Context): Map<String, String>? {
        val prefs = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
        val ivText = prefs.getString("token_iv", null) ?: return null
        val dataText = prefs.getString("token_data", null) ?: return null
        return try {
            val cipher = Cipher.getInstance("AES/GCM/NoPadding")
            cipher.init(
                Cipher.DECRYPT_MODE,
                getOrCreateKey(),
                GCMParameterSpec(128, Base64.decode(ivText, Base64.NO_WRAP))
            )
            val token = String(
                cipher.doFinal(Base64.decode(dataText, Base64.NO_WRAP)),
                StandardCharsets.UTF_8
            )
            val deviceId = prefs.getString("device_id", null) ?: return null
            val pushUrl = prefs.getString("push_url", null) ?: return null
            if (token.isBlank() || deviceId.length !in 8..128 ||
                !(pushUrl.startsWith("ws://") || pushUrl.startsWith("wss://"))) {
                clear(context)
                return null
            }
            mapOf(
                "token" to token,
                "deviceId" to deviceId,
                "userId" to (prefs.getString("user_id", "") ?: ""),
                "nickname" to (prefs.getString("nickname", "") ?: ""),
                "pushUrl" to pushUrl
            )
        } catch (_: Exception) {
            clear(context)
            null
        }
    }

    fun clear(context: Context) {
        context.getSharedPreferences(PREFS, Context.MODE_PRIVATE).edit().clear().apply()
    }

    private fun getOrCreateKey(): SecretKey {
        val keyStore = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
        (keyStore.getKey(KEY_ALIAS, null) as? SecretKey)?.let { return it }
        val generator = KeyGenerator.getInstance(
            KeyProperties.KEY_ALGORITHM_AES,
            "AndroidKeyStore"
        )
        generator.init(
            KeyGenParameterSpec.Builder(
                KEY_ALIAS,
                KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT
            )
                .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
                .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
                .setRandomizedEncryptionRequired(true)
                .build()
        )
        return generator.generateKey()
    }
}
