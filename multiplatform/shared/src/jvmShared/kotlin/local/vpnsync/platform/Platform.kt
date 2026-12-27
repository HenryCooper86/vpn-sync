// What the app needs from the system it runs on: settings, a safe place for keys and tokens, the network it's
// on, files, sharing, links and the app lock. Android and the desktop each implement it (androidMain,
// desktopMain); the tests use MemoryPlatform.
package local.vpnsync.platform

import androidx.compose.ui.platform.PlatformTextInputMethodRequest
import androidx.compose.ui.ExperimentalComposeUiApi
import java.io.File
import kotlinx.coroutines.flow.MutableStateFlow
import local.vpnsync.tr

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

/** The store the secrets are in can't be reached now (a desktop keyring that doesn't answer): not that they're missing. */
class SecretsUnavailable : IllegalStateException() {
    override val message: String get() = tr("The system's keyring isn't answering.")
}

/**
 * Private keys and cloud tokens (the iPhone's Keychain, this device only). Accounts are named as the iPhone
 * names them: `key.<server>` (OpenSSH private key text), `aws` (the Lightsail key as JSON),
 * `cloud.<provider>` (a Hetzner, DigitalOcean or Vultr token, or a Tencent, Alibaba or Huawei "KEYID:SECRET").
 */
interface Secrets {
    fun get(account: String): String?
    /** Throws when the store refuses (locked keyring, no Keystore); the caller says so. */
    fun set(account: String, value: String)
    fun remove(account: String)
    /** The accounts that have a value, where the store can list them. */
    fun accounts(): Set<String> = emptySet()
    /** Where the secrets are kept, for Settings ("Android Keystore", "Windows Credential Manager", …). */
    val where: String
    /** Set when the system had no keyring and the secrets are in a file only this user can read. */
    val weaker: Boolean get() = false
    /**
     * Set when secrets saved earlier couldn't be read: the key that locked them is gone (Android: the app's data
     * was restored onto another device, or the Keystore was reset; desktop: the file store's key file or secrets
     * file is damaged or missing). They count as missing ([get] gives null), so the app can say the keys and tokens
     * have to be imported again. Saving a secret works as before.
     */
    val lost: Boolean get() = false
}

/** The system: one per app, set at start ([Platforms.current]). */
interface Platform {
    val prefs: Prefs
    val secrets: Secrets
    /** "android", "windows", "linux" or "macos". */
    val os: String
    /** Used with a remote, from across the room: nothing to paste or share to there (Android TV; [os] is "android"). */
    val tv: Boolean get() = false
    /** [request] all the same, but [typed] hears of every letter: a keyboard on the screen has the keys to itself (Android TV). */
    @OptIn(ExperimentalComposeUiApi::class)
    fun heard(request: PlatformTextInputMethodRequest, typed: () -> Unit): PlatformTextInputMethodRequest = request
    /** The app's own folders (created). */
    val dataDir: File
    val cacheDir: File
    /** Where [share] puts its copies, when it makes any that stay. */
    val sharedDir: File? get() = null
    /** Whether the system's language is Chinese, for Strings.systemIsChinese. */
    val systemIsChinese: Boolean

    /**
     * A name for the network this device is on now, to remember what works where (which SSH port, Networks):
     * the Wi-Fi's name when the system tells it (desktop), else "Wi-Fi", "Ethernet", "Cellular" or "" when unknown.
     * Android adds the router's address to Wi-Fi and Ethernet ("Wi-Fi 192.168.1.1"), since it gives the Wi-Fi's
     * name only with the location permission. A key to remember things by, in English; not for showing as it is.
     */
    suspend fun networkName(): String

    /** What the system says about this device's way out, for "Am I Protected?". */
    val deviceNet: local.vpnsync.probe.DeviceNet get() = local.vpnsync.probe.DeviceNet.None

    fun openUrl(url: String)
    /** [openUrl], false when the system says nothing here opens it (a shared folder on a phone without a file app). */
    fun openIfAble(url: String): Boolean { openUrl(url); return true }
    fun copy(text: String)
    /**
     * Copies [text]; [sensitive] text (a private key, a passphrase, a setup link) is marked so: Android doesn't show
     * it in the clipboard preview (ClipDescription.EXTRA_IS_SENSITIVE). Either way sensitive text goes from the
     * clipboard after 2 minutes, as on the iPhone, if it's still what's there.
     */
    fun copy(text: String, sensitive: Boolean) = copy(text)
    /** Hands files (or text) to the system's share sheet; on the desktop, saves them where the user picks. */
    suspend fun share(files: List<File>, text: String? = null)
    /** Asks where to save [bytes] as [name]; false when the user cancels. */
    suspend fun saveAs(name: String, bytes: ByteArray): Boolean
    /** [saveAs] for a file with a key in it: where the system can say so, only this user reads it. */
    suspend fun saveSecret(name: String, bytes: ByteArray): Boolean = saveAs(name, bytes)
    /** Asks for a file; its name and bytes, or null when the user cancels. Throws (an IOException with a message to show) when it can't be read. */
    suspend fun pickFile(extensions: List<String> = emptyList()): PickedFile?

    /** Whether the app lock can be used here (biometrics or the screen lock on Android). */
    val canLock: Boolean
    /** Asks the user to unlock (fingerprint, face, PIN); true when they did. */
    suspend fun unlock(reason: String): Boolean
    /** Why the last [unlock] didn't, to show under the lock (Windows Hello isn't set up); null after a cancel. */
    val unlockProblem: String? get() = null
    /** Why the lock can't be turned on here now (Windows Hello isn't set up for this account), or null. */
    suspend fun lockUnavailable(): String? = null

    /**
     * How this copy of the app puts a newer release in its own place (docs/updates.md): Android's package installer,
     * the .msi on Windows, the .deb, .rpm or .tar.gz on Linux. Null where it can't (a copy run from the build folder,
     * a Linux app that came some other way, the Mac): there the line has only Release Page.
     */
    val selfUpdate: SelfUpdate? get() = null
}

/** What a platform does for the Update button; the store downloads and checks the file first (store/Update.kt). */
interface SelfUpdate {
    /** This copy's file in release [version] ("VPN-Sync-1.15.0.apk"), or null when there is none for it. */
    fun fileName(version: String): String?
    /** What to say beside Update before it is pressed (Windows: the app closes; Linux: the password), or null. */
    fun note(version: String): String? = null
    /** Before anything is downloaded: null to go on, or what to say instead (Android: allow installing apps). */
    suspend fun ready(): String? = null
    /**
     * Installs [file], release [version] whose SHA-256 is [sha256] (checked already), and opens the app again: this
     * app is ended on the way. False when the person said no to the system's own question. Throws [UpdateFailed] when
     * it couldn't be installed. The file may be moved away from where it is (the Windows helper takes it along).
     */
    suspend fun install(file: File, version: String, sha256: String): Boolean
}

/** The update wasn't installed; [message] says so, to be shown as it is. */
class UpdateFailed(message: String) : Exception(message)

class PickedFile(val name: String, val bytes: ByteArray)

object Platforms {
    lateinit var current: Platform
    val isSet: Boolean get() = ::current.isInitialized

    /**
     * A file the system handed to the app: a `.vpnsync` opened from Files or shared to the app (Android), or
     * dropped on the window (desktop). The app takes it and sets this back to null.
     */
    val incoming = MutableStateFlow<PickedFile?>(null)

    /** The link of a TV's QR code that opened the app (Android), taken as [incoming] is. */
    val incomingLink = MutableStateFlow<String?>(null)
}
