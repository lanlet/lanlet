package dev.lanlet.app

import android.content.Context
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.Base64
import java.security.KeyStore
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

/** Only ciphertext is stored on disk. Keys are non-exportable Android Keystore keys. */
internal class CredentialVault(context: Context) {
    private val values = context.getSharedPreferences("node-credentials-v1", Context.MODE_PRIVATE)
    private val alias = "lanlet-node-passwords-v1"
    private fun key(): SecretKey {
        val store = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
        (store.getKey(alias, null) as? SecretKey)?.let { return it }
        return KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, "AndroidKeyStore").apply {
            init(KeyGenParameterSpec.Builder(alias, KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT)
                .setBlockModes(KeyProperties.BLOCK_MODE_GCM).setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE).build())
        }.generateKey()
    }
    private fun identifier(node: String, pack: String): String {
        require(node.matches(Regex("[a-f0-9]{64}")))
        require(pack.matches(Regex("[a-z0-9]+(?:[.-][a-z0-9]+)*")))
        return "$node/$pack"
    }
    fun get(node: String, pack: String): String? {
        val id = identifier(node, pack)
        val stored = values.getString(id, null) ?: return null
        return try {
            val parts = stored.split(":")
            val cipher = Cipher.getInstance("AES/GCM/NoPadding")
            cipher.init(Cipher.DECRYPT_MODE, key(), GCMParameterSpec(128, Base64.decode(parts[0], Base64.NO_WRAP)))
            cipher.updateAAD(id.toByteArray(Charsets.UTF_8))
            String(cipher.doFinal(Base64.decode(parts[1], Base64.NO_WRAP)), Charsets.UTF_8)
        } catch (_: Exception) { values.edit().remove(id).commit(); null }
    }
    fun put(node: String, pack: String, password: String) {
        val id = identifier(node, pack)
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.ENCRYPT_MODE, key())
        cipher.updateAAD(id.toByteArray(Charsets.UTF_8))
        val stored = Base64.encodeToString(cipher.iv, Base64.NO_WRAP) + ":" + Base64.encodeToString(cipher.doFinal(password.toByteArray(Charsets.UTF_8)), Base64.NO_WRAP)
        check(values.edit().putString(id, stored).commit())
    }
    fun forget(node: String? = null, pack: String? = null) {
        val edit = values.edit()
        if (node == null) edit.clear()
        else if (pack != null) edit.remove(identifier(node, pack))
        else values.all.keys.filter { it.startsWith("$node/") }.forEach { edit.remove(it) }
        check(edit.commit())
    }
}
