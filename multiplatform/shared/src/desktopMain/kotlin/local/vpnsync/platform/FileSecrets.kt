package local.vpnsync.platform

import java.io.File
import java.security.SecureRandom
import javax.crypto.SecretKey
import javax.crypto.spec.SecretKeySpec
import local.vpnsync.tr

/**
 * The secrets where the system has no keyring (a Linux without a Secret Service, a headless one): sealed with
 * AES-256-GCM in `secrets.json`, under a random key in `secrets.key` next to it, both readable by this user only
 * (0600, in a 0700 folder). That is no better than ssh's own key files, and the app says so ([weaker]).
 */
class FileSecrets(dir: File) : Secrets {
    val file = File(dir, FILE)
    val keyFile = File(dir, KEY_FILE)

    private val store = SealedSecretsFile(file, object : SealedSecretsFile.KeySource {
        override fun existing(): SecretKey? {
            if (!keyFile.exists()) return null
            val raw = keyFile.readBytes()
            try {
                return if (raw.size == 32) SecretKeySpec(raw, "AES") else null
            } finally {
                raw.fill(0)
            }
        }

        override fun create(): SecretKey {
            val raw = ByteArray(32).also { SecureRandom().nextBytes(it) }
            try {
                SealedSecretsFile.writePrivately(keyFile, raw)
                return SecretKeySpec(raw, "AES")
            } finally {
                raw.fill(0)
            }
        }
    })

    override fun get(account: String): String? = store.get(account)
    override fun set(account: String, value: String) = store.set(account, value)
    override fun remove(account: String) = store.remove(account)
    override fun accounts(): Set<String> = store.accounts()
    override val where: String get() = tr("A file only you can read (no keyring found)")
    override val weaker: Boolean get() = true
    override val lost: Boolean get() = store.lost

    /** Whether secrets were saved here before. */
    val inUse: Boolean get() = file.exists()

    companion object {
        const val FILE = "secrets.json"
        const val KEY_FILE = "secrets.key"
    }
}
