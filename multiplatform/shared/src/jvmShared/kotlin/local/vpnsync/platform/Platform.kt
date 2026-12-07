// What the app needs from the system it runs on: settings, a safe place for keys and tokens, the network it's
// on, files, sharing, links and the app lock. Android and the desktop each implement it (androidMain,
// desktopMain); the tests use MemoryPlatform.
package local.vpnsync.platform

import java.io.File

/** Settings and small cached data (the iPhone's UserDefaults). Not for secrets. */
interface Prefs {
    fun string(key: String): String?
    fun setString(key: String, value: String?)
    fun remove(key: String) = setString(key, null)
    fun keys(): Set<String>

    fun int(key: String): Int? = string(key)?.toIntOrNull()
    fun setInt(key: String, value: Int?) = setString(key, value?.toString())
    fun bool(key: String): Boolean? = string(key)?.toBooleanStrictOrNull()
    fun setBool(key: String, value: Boolean?) = setString(key, value?.toString())
    fun double(key: String): Double? = string(key)?.toDoubleOrNull()
    fun setDouble(key: String, value: Double?) = setString(key, value?.toString())
}

/**
 * Private keys and cloud tokens (the iPhone's Keychain, this device only). Accounts are named as the iPhone
 * names them: `key.<server>` (OpenSSH private key text), `aws` (the Lightsail key as JSON),
 * `cloud.<provider>` (a Hetzner, DigitalOcean or Vultr token).
 */
interface Secrets {
    fun get(account: String): String?
    /** Throws when the store refuses (locked keyring, no Keystore); the caller says so. */
    fun set(account: String, value: String)
    fun remove(account: String)
    /** Where the secrets are kept, for Settings ("Android Keystore", "Windows Credential Manager", …). */
    val where: String
    /** Set when the system had no keyring and the secrets are in a file only this user can read. */
    val weaker: Boolean get() = false
}

/** The system: one per app, set at start ([Platforms.current]). */
interface Platform {
    val prefs: Prefs
    val secrets: Secrets
    /** "android", "windows", "linux" or "macos". */
    val os: String
    /** The app's own folders (created). */
    val dataDir: File
    val cacheDir: File
    /** Whether the system's language is Chinese, for Strings.systemIsChinese. */
    val systemIsChinese: Boolean

    /**
     * A name for the network this device is on now, to remember what works where (which SSH port, Networks):
     * the Wi-Fi's name when the system tells it, else "Wi-Fi", "Ethernet", "Cellular" or "" when unknown.
     */
    suspend fun networkName(): String

    fun openUrl(url: String)
    fun copy(text: String)
    /** Hands files (or text) to the system's share sheet; on the desktop, saves them where the user picks. */
    suspend fun share(files: List<File>, text: String? = null)
    /** Asks where to save [bytes] as [name]; false when the user cancels. */
    suspend fun saveAs(name: String, bytes: ByteArray): Boolean
    /** Asks for a file; its name and bytes, or null when the user cancels. */
    suspend fun pickFile(extensions: List<String> = emptyList()): PickedFile?

    /** Whether the app lock can be used here (biometrics or the screen lock on Android). */
    val canLock: Boolean
    /** Asks the user to unlock (fingerprint, face, PIN); true when they did. */
    suspend fun unlock(reason: String): Boolean
}

class PickedFile(val name: String, val bytes: ByteArray)

object Platforms {
    lateinit var current: Platform
    val isSet: Boolean get() = ::current.isInitialized
}
