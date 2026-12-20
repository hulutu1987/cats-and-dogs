package com.example.catsdogs

import android.content.Context
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.Base64
import java.security.KeyStore
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec
import org.json.JSONObject

internal fun obj(vararg fields: Pair<String, Any?>): JSONObject = JSONObject().apply {
    fields.forEach { (key, value) -> put(key, value ?: JSONObject.NULL) }
}

internal class Vault(context: Context) {
    private val storage = context.getSharedPreferences("catsdogs_private_v1", Context.MODE_PRIVATE)
    private val photoStorage = context.getSharedPreferences("catsdogs_private_draft_photo", Context.MODE_PRIVATE)
    private fun prefs(name: String) = if (name == "draftPhoto" || name.startsWith("draftPhoto.")) photoStorage else storage
    internal val key: SecretKey by lazy {
        val ks = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
        (ks.getKey("catsdogs_local_v1", null) as? SecretKey) ?: KeyGenerator.getInstance("AES", "AndroidKeyStore").run {
            init(KeyGenParameterSpec.Builder("catsdogs_local_v1", KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT)
                .setBlockModes(KeyProperties.BLOCK_MODE_GCM).setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE).build())
            generateKey()
        }
    }
    fun set(name: String, value: String) { changes(name, value).apply() }

    // Before deleting a referenced file, wait for its replacement manifest.
    fun commit(name: String, value: String) = changes(name, value).commit()

    private fun changes(name: String, value: String): android.content.SharedPreferences.Editor {
        if (value.isBlank()) return prefs(name).edit().remove(name)
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.ENCRYPT_MODE, key)
        val b64 = { b: ByteArray -> Base64.encodeToString(b, Base64.NO_WRAP) }
        return prefs(name).edit().putString(name, b64(cipher.iv) + "." + b64(cipher.doFinal(value.toByteArray(Charsets.UTF_8))))
    }
    fun get(name: String): String = runCatching {
        val parts = prefs(name).getString(name, null)?.split('.') ?: return ""
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.DECRYPT_MODE, key, GCMParameterSpec(128, Base64.decode(parts[0], Base64.NO_WRAP)))
        cipher.doFinal(Base64.decode(parts[1], Base64.NO_WRAP)).toString(Charsets.UTF_8)
    }.getOrDefault("")
    fun names(prefix: String): List<String> = storage.all.keys.filter { it.startsWith(prefix) }
    fun clearSessionData() {
        val session = storage.edit()
        for (key in storage.all.keys) {
            if (!key.startsWith("studio.") && !key.startsWith("replyDraft.") &&
                !key.startsWith("pendingRepost.") && !key.startsWith("homeUpdates.")) session.remove(key)
        }
        session.apply()
        photoStorage.edit().remove("draftPhoto").apply()
    }
}
