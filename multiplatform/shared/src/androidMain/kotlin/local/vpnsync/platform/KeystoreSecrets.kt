package local.vpnsync.platform

import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import java.io.File
import java.security.KeyStore
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import local.vpnsync.tr

/**
 * Private keys and tokens on Android: each sealed with AES-256-GCM (a fresh IV each time) under a key that lives in
 * the Android Keystore and never leaves it (in the secure hardware where the phone has it), the results in
 * `secrets.json` in the app's private storage ([SealedSecretsFile]). The key needs no fingerprint or screen lock to
 * be used: the app lock is a separate thing, as on the iPhone. Like the iPhone's Keychain items it is this device's
 * only: the file is kept out of backups and transfers to another phone (AndroidManifest.xml), and where it gets there
 * anyway (or the Keystore was reset) the key isn't there, the secrets read as missing and [lost] says so.
 */
class KeystoreSecrets(file: File, private val alias: String = ALIAS) : Secrets {
    private val store by lazy {
        SealedSecretsFile(file, object : SealedSecretsFile.KeySource {
            override fun existing(): SecretKey? {
                val ks = KeyStore.getInstance(KEYSTORE).apply { load(null) }
                if (!ks.containsAlias(alias)) return null
                return ks.getKey(alias, null) as? SecretKey ?: throw IllegalStateException("not a secret key")
            }

            override fun create(): SecretKey = KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, KEYSTORE).run {
                init(KeyGenParameterSpec.Builder(alias, KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT)
                    .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
                    .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
                    .setKeySize(256)
                    .setRandomizedEncryptionRequired(true)
                    .build())
                generateKey()
            }
        })
    }

    override fun get(account: String): String? = store.get(account)
    override fun set(account: String, value: String) = store.set(account, value)
    override fun remove(account: String) = store.remove(account)
    override fun accounts(): Set<String> = store.accounts()
    override val where: String get() = tr("Android Keystore")
    override val lost: Boolean get() = store.lost

    companion object {
        const val ALIAS = "vpnsync.secrets"
        private const val KEYSTORE = "AndroidKeyStore"

        /** Removes a key from the Keystore (the self check; never the app's own). */
        fun deleteKey(alias: String) {
            KeyStore.getInstance(KEYSTORE).apply { load(null) }.deleteEntry(alias)
        }
    }
}
