package local.vpnsync.platform

import com.github.javakeyring.Keyring
import com.github.javakeyring.KeyringStorageType
import com.github.javakeyring.PasswordAccessException
import java.io.File
import local.vpnsync.tr

/** What the secrets need from a keyring; java-keyring's, or one in memory for the tests. */
interface KeyringAccess {
    /** Null when there is no such item. */
    fun get(service: String, account: String): String?
    fun set(service: String, account: String, value: String)
    fun delete(service: String, account: String)
    /** "Windows Credential Manager", …, for Settings. */
    val where: String
}

/** java-keyring: Windows Credential Manager, the Secret Service (GNOME Keyring, KWallet's), the macOS Keychain. */
class JavaKeyring private constructor(private val keyring: Keyring) : KeyringAccess {
    override fun get(service: String, account: String): String? = try {
        keyring.getPassword(service, account)
    } catch (_: PasswordAccessException) {
        null                                    // (not there; java-keyring doesn't tell this from other failures)
    }

    override fun set(service: String, account: String, value: String) = keyring.setPassword(service, account, value)

    override fun delete(service: String, account: String) {
        try { keyring.deletePassword(service, account) } catch (_: PasswordAccessException) {}
    }

    override val where: String get() = when (keyring.keyringStorageType) {
        KeyringStorageType.WINDOWS_CREDENTIAL_STORE -> tr("Windows Credential Manager")
        KeyringStorageType.OSX_KEYCHAIN, KeyringStorageType.LEGACY_OSX_KEYCHAIN -> tr("The macOS Keychain")
        KeyringStorageType.KWALLET -> tr("KWallet")
        else -> tr("The desktop's keyring (Secret Service)")
        }

    companion object {
        /** The system's keyring, or null when there is none (no Secret Service on this Linux, …). */
        fun open(): JavaKeyring? = try { JavaKeyring(Keyring.create()) } catch (_: Throwable) { null }
    }
}

/**
 * The secrets in the system's keyring, under the service "VPN Sync" and the iPhone's account names. Windows keeps
 * at most 2,560 bytes in a credential (1,280 characters, as java-keyring writes UTF-16), less than an RSA key:
 * there a longer value is kept in parts ("account#1", "account#2", …, under a service of their own, so no account's
 * own name can be one: a server may be called "Tokyo#1") and the account's own item says how many.
 */
class KeyringSecrets(
    private val keyring: KeyringAccess,
    /** Values longer than this are kept in parts (Windows); null keeps every value whole. */
    private val partSize: Int? = null,
    /** Called after the first value is saved, to record that the secrets are in the keyring from now on. */
    private val onSave: () -> Unit = {},
) : Secrets {
    private val lock = Any()

    override fun get(account: String): String? = synchronized(lock) {
        val v = keyring.get(SERVICE, account) ?: return null
        val n = parts(v) ?: return v
        val sb = StringBuilder()
        for (i in 1..n) sb.append(keyring.get(PART_SERVICE, "$account#$i") ?: return null)
        return sb.toString()
    }

    override fun set(account: String, value: String) = synchronized(lock) {
        val old = keyring.get(SERVICE, account)?.let { parts(it) } ?: 0
        val size = partSize
        if (size == null || value.length <= size) {
            keyring.set(SERVICE, account, value)
            for (i in 1..old) keyring.delete(PART_SERVICE, "$account#$i")
        } else {
            val chunks = value.chunked(size)
            chunks.forEachIndexed { i, c -> keyring.set(PART_SERVICE, "$account#${i + 1}", c) }
            keyring.set(SERVICE, account, PARTS + chunks.size)
            for (i in chunks.size + 1..old) keyring.delete(PART_SERVICE, "$account#$i")
        }
        onSave()
    }

    override fun remove(account: String) = synchronized(lock) {
        val n = keyring.get(SERVICE, account)?.let { parts(it) } ?: 0
        keyring.delete(SERVICE, account)
        for (i in 1..n) keyring.delete(PART_SERVICE, "$account#$i")
    }

    override val where: String get() = keyring.where

    private fun parts(v: String): Int? = if (v.startsWith(PARTS)) v.removePrefix(PARTS).toIntOrNull()?.takeIf { it in 1..64 } else null

    companion object {
        const val SERVICE = "VPN Sync"
        /** Where the parts of a long value are. */
        const val PART_SERVICE = "VPN Sync parts"
        /** (A key, a token or AWS JSON never starts with a NUL.) */
        private const val PARTS = "\u0000vpnsync-parts:"
        const val WINDOWS_PART = 1200
    }
}

/**
 * Which store the desktop's secrets are in, decided once at start: the keyring when one answers, else a file
 * ([FileSecrets]). Once secrets are saved, the choice holds: secrets already in the file stay there, and once one is
 * saved in the keyring (recorded in `secret-store`), a keyring that doesn't answer later is an error, never a quiet
 * turn to the file (as the `vpn-sync` command does it).
 */
object DesktopSecrets {
    const val RECORD = "secret-store"

    fun choose(dataDir: File, os: String, keyring: () -> KeyringAccess? = { JavaKeyring.open() }): Secrets {
        val record = File(dataDir, RECORD)
        val recorded = try { record.readText().trim() } catch (_: Exception) { "" }
        val file = FileSecrets(dataDir)
        if (recorded == "file" || (recorded != "keyring" && file.inUse)) return file
        val k = keyring()
        if (recorded == "keyring") return KeyringSecrets(if (k != null) k else Reopening(keyring), partSize(os))
        // nothing saved yet: the keyring if it works now
        if (k == null || !works(k)) return file
        return KeyringSecrets(k, partSize(os)) {
            if (!record.exists()) SealedSecretsFile.writePrivately(record, "keyring\n".encodeToByteArray())
        }
    }

    private fun partSize(os: String) = if (os == "windows") KeyringSecrets.WINDOWS_PART else null

    /** A value saved and read back (a keyring can be there and still not answer: locked, no session bus). */
    private fun works(k: KeyringAccess): Boolean = try {
        val probe = "probe.${System.nanoTime()}"
        k.set(KeyringSecrets.SERVICE, probe, "ok")
        val ok = k.get(KeyringSecrets.SERVICE, probe) == "ok"
        k.delete(KeyringSecrets.SERVICE, probe)
        ok
    } catch (_: Throwable) {
        false
    }

    /**
     * The recorded keyring didn't open at start (a session bus that isn't up yet, a wallet that's locked). Reading and
     * saving say so ([SecretsUnavailable]), not "missing", and open it again when asked, at most every few seconds.
     */
    internal class Reopening(
        private val open: () -> KeyringAccess?,
        private val pause: Long = 5_000,
        private val clock: () -> Long = { System.nanoTime() / 1_000_000 },
    ) : KeyringAccess {
        private var keyring: KeyringAccess? = null
        private var tried = Long.MIN_VALUE

        @Synchronized private fun now(): KeyringAccess {
            keyring?.let { return it }
            val t = clock()
            if (tried == Long.MIN_VALUE || t - tried >= pause) {
                tried = t
                open()?.let { keyring = it; return it }
            }
            throw SecretsUnavailable()
        }

        override fun get(service: String, account: String): String? = now().get(service, account)
        override fun set(service: String, account: String, value: String) = now().set(service, account, value)
        override fun delete(service: String, account: String) = now().delete(service, account)
        override val where: String get() = keyring?.where ?: tr("The desktop's keyring (Secret Service)")
    }
}
