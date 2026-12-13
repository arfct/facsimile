package com.artifact.facsimile

import android.content.Context
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.Base64
import java.security.KeyStore
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

/**
 * Encrypts the machine token with an AES key held in the Android Keystore,
 * so the token is never in a plain file. (EncryptedSharedPreferences is
 * deprecated; this is the same idea with no library.)
 */
object TokenVault {
    // The old name, kept so tokens sealed before the rename still open.
    private const val ALIAS = "facsimile-station-token"
    private const val PROVIDER = "AndroidKeyStore"

    private fun key(): SecretKey {
        val store = KeyStore.getInstance(PROVIDER).apply { load(null) }
        (store.getKey(ALIAS, null) as? SecretKey)?.let { return it }
        val generator = KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, PROVIDER)
        generator.init(
            KeyGenParameterSpec.Builder(ALIAS, KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT)
                .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
                .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
                .setKeySize(256)
                .build(),
        )
        return generator.generateKey()
    }

    fun seal(plain: String): String {
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.ENCRYPT_MODE, key())
        val sealed = cipher.iv + cipher.doFinal(plain.toByteArray())
        return Base64.encodeToString(sealed, Base64.NO_WRAP)
    }

    fun open(sealed: String): String? = runCatching {
        val bytes = Base64.decode(sealed, Base64.NO_WRAP)
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.DECRYPT_MODE, key(), GCMParameterSpec(128, bytes, 0, 12))
        String(cipher.doFinal(bytes, 12, bytes.size - 12))
    }.getOrNull()
}

/** The machine's config in shared preferences; the token sealed by [TokenVault]. */
class MachinePrefs(context: Context) {
    // The file and key names are the old ones, kept so configs saved before
    // the rename still load.
    private val prefs = context.getSharedPreferences("station", Context.MODE_PRIVATE)

    fun load(): MachineConfig? {
        val number = prefs.getString("number", null) ?: return null
        return MachineConfig(
            server = prefs.getString("server", null) ?: Servers.default,
            name = prefs.getString("name", "").orEmpty(),
            number = number,
            machineId = prefs.getString("stationId", null),
            token = prefs.getString("token", null)?.let { TokenVault.open(it) },
            width = prefs.getInt("width", 384),
            handle = prefs.getString("handle", null),
        )
    }

    fun save(config: MachineConfig) {
        prefs.edit()
            .putString("server", config.server)
            .putString("name", config.name)
            .putString("number", config.number)
            .putString("stationId", config.machineId)
            .putString("token", config.token?.let { TokenVault.seal(it) })
            .putInt("width", config.width)
            .putString("handle", config.handle)
            .commit()
    }

    fun clear() {
        prefs.edit().clear().commit()
    }
}
