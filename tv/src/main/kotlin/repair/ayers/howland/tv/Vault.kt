// Copyright Ayers Electronics Inc. All rights reserved.
package repair.ayers.howland.tv

import android.content.Context
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.AtomicFile
import android.util.Log
import java.io.File
import java.io.IOException
import java.security.GeneralSecurityException
import java.security.KeyStore
import java.security.ProviderException
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

/**
 * Keeps the paired computer, encrypted with a key that never leaves this TV's Android Keystore. The
 * file is in the folder Android leaves out of every backup and transfer.
 */
class Vault(context: Context) {
    private val file = AtomicFile(File(context.noBackupFilesDir, "computer"))

    val isPaired: Boolean get() = file.baseFile.exists()

    fun save(computer: Paired) {
        val cipher = Cipher.getInstance(CIPHER)
        cipher.init(Cipher.ENCRYPT_MODE, newKey())
        val sealed = cipher.iv + cipher.doFinal(computer.write().toByteArray())
        val out = file.startWrite()
        try {
            out.write(sealed)
            file.finishWrite(out)
        } catch (e: IOException) {
            file.failWrite(out)
            throw e
        }
    }

    /** The paired computer, or null when there is none or the TV cannot open what it kept. */
    fun load(): Paired? {
        if (!isPaired) return null
        return try {
            val sealed = file.readFully()
            val key = keys().getKey(ALIAS, null) as? SecretKey ?: return null
            val cipher = Cipher.getInstance(CIPHER)
            cipher.init(Cipher.DECRYPT_MODE, key, GCMParameterSpec(128, sealed, 0, IV_BYTES))
            Paired.read(String(cipher.doFinal(sealed, IV_BYTES, sealed.size - IV_BYTES)))
        } catch (e: IOException) {
            unreadable(e)
        } catch (e: GeneralSecurityException) {
            unreadable(e)
        } catch (e: IllegalArgumentException) {
            unreadable(e)
        } catch (e: ProviderException) {
            unreadable(e)
        }
    }

    fun forget() {
        file.delete()
        try {
            keys().deleteEntry(ALIAS)
        } catch (e: GeneralSecurityException) {
            unreadable(e) // without its file the key opens nothing
        }
    }

    private fun unreadable(e: Exception): Paired? {
        Log.w("Howland", "The saved computer cannot be opened: ${e.javaClass.simpleName}")
        return null
    }

    private fun keys() = KeyStore.getInstance(STORE).apply { load(null) }

    private fun newKey(): SecretKey = KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, STORE).run {
        init(
            KeyGenParameterSpec.Builder(ALIAS, KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT)
                .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
                .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
                .setKeySize(256)
                .build(),
        )
        generateKey()
    }

    private companion object {
        const val STORE = "AndroidKeyStore"
        const val ALIAS = "paired-computer"
        const val CIPHER = "AES/GCM/NoPadding"
        const val IV_BYTES = 12
    }
}
