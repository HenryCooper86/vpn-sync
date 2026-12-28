package local.vpnsync.platform

import android.view.inputmethod.InputConnectionWrapper
import android.view.inputmethod.InputConnection
import android.view.inputmethod.EditorInfo
import android.view.KeyEvent
import androidx.compose.ui.platform.PlatformTextInputMethodRequest
import androidx.compose.ui.ExperimentalComposeUiApi
import android.app.Activity
import android.app.KeyguardManager
import android.content.ActivityNotFoundException
import android.content.ClipData
import android.content.ClipDescription
import android.content.ClipboardManager
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities
import android.net.Uri
import android.os.Build
import android.os.PersistableBundle
import android.provider.OpenableColumns
import android.webkit.MimeTypeMap
import androidx.biometric.BiometricManager
import androidx.biometric.BiometricPrompt
import androidx.core.content.FileProvider
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.IOException
import java.net.Inet4Address
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import local.vpnsync.tr

/**
 * Android. One for the app's process (the phone app's Phone.kt and the TV's Tv make it once, and it stays across activities): the folders and
 * files are the app's private storage, the secrets are in [KeystoreSecrets], and what needs an activity (file
 * pickers, the unlock prompt) goes through [bridge].
 */
class AndroidPlatform(context: Context, val bridge: ActivityBridge = ActivityBridge(), kind: String = "android") : Platform {
    private val app: Context = context.applicationContext

    override val os = "android"
    override val tv = kind == "android-tv"
    @OptIn(ExperimentalComposeUiApi::class)
    override fun heard(request: PlatformTextInputMethodRequest, typed: () -> Unit) = object : PlatformTextInputMethodRequest {
        override fun createInputConnection(outAttributes: EditorInfo): InputConnection = object : InputConnectionWrapper(request.createInputConnection(outAttributes), true) {
            override fun commitText(text: CharSequence?, newCursorPosition: Int): Boolean { typed(); return super.commitText(text, newCursorPosition) }
            override fun setComposingText(text: CharSequence?, newCursorPosition: Int): Boolean { typed(); return super.setComposingText(text, newCursorPosition) }
            override fun deleteSurroundingText(beforeLength: Int, afterLength: Int): Boolean { typed(); return super.deleteSurroundingText(beforeLength, afterLength) }
            override fun setSelection(start: Int, end: Int): Boolean { typed(); return super.setSelection(start, end) }
            override fun sendKeyEvent(event: KeyEvent?): Boolean { typed(); return super.sendKeyEvent(event) }
        }
    }
    override val dataDir: File = app.filesDir
    override val cacheDir: File = app.cacheDir
    override val prefs: Prefs = JsonFilePrefs(File(app.filesDir, "prefs.json"))
    override val secrets: KeystoreSecrets = KeystoreSecrets(File(app.filesDir, "secrets.json"))
    init {
        // the port checks go over the network under any VPN, as on the iPhone
        local.vpnsync.probe.Prober.physicalNetwork = { AndroidPhysicalNetwork.current(app) }
        // what was last shared (profiles hold private keys): the app that took it has had it by now
        File(app.cacheDir, SHARE_DIR).deleteRecursively()
    }

    override val deviceNet: local.vpnsync.probe.DeviceNet = AndroidDeviceNet(app)

    override val systemIsChinese: Boolean get() = app.resources.configuration.locales[0].language == "zh"

    /** The Update button: Android's package installer takes the APK (AndroidUpdate.kt). */
    override val selfUpdate: SelfUpdate = AndroidSelfUpdate(app, bridge, kind)

    /**
     * What kind of network this is and, for Wi-Fi and Ethernet, its router's address: "Wi-Fi 192.168.1.1",
     * "Ethernet 10.0.0.1", "Cellular", or "" when offline or unknown. A VPN that's on is looked through to the
     * network under it, as the iPhone does.
     *
     * The Wi-Fi's name (SSID) isn't used: Android gives it only to apps with the precise location permission (and
     * location turned on), and asking for the phone's location to tell networks apart is more than this is worth.
     * The router's address stands in for it, as on the iPhone, whose network names are its path's interface and
     * gateway (Store.networkName): two Wi-Fis with different routers are two networks, so what a hotel's Wi-Fi blocks
     * isn't held against home.
     */
    override suspend fun networkName(): String = withContext(Dispatchers.Default) {
        try { networkNow() } catch (_: Throwable) { "" }
    }

    private fun networkNow(): String {
        val cm = app.getSystemService(ConnectivityManager::class.java) ?: return ""
        fun caps(n: Network) = cm.getNetworkCapabilities(n)
        var net = cm.activeNetwork ?: return ""
        var c = caps(net) ?: return ""
        if (c.hasTransport(NetworkCapabilities.TRANSPORT_VPN)) {
            // the network under the VPN: the best of the others that reach the internet
            @Suppress("DEPRECATION")
            val under = cm.allNetworks.mapNotNull { n -> caps(n)?.let { n to it } }
                .filter { (_, k) -> !k.hasTransport(NetworkCapabilities.TRANSPORT_VPN) && k.hasCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET) }
                .minByOrNull { (_, k) -> kindOrder.indexOfFirst { k.hasTransport(it) }.let { if (it < 0) 99 else it } }
                ?: return ""
            net = under.first
            c = under.second
        }
        val kind = when {
            c.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) -> "Wi-Fi"
            c.hasTransport(NetworkCapabilities.TRANSPORT_ETHERNET) -> "Ethernet"
            c.hasTransport(NetworkCapabilities.TRANSPORT_CELLULAR) -> return "Cellular"
            else -> return ""
        }
        val gateway = cm.getLinkProperties(net)?.routes
            ?.firstOrNull { it.isDefaultRoute && it.hasGateway() && it.gateway is Inet4Address }
            ?.gateway?.hostAddress
        return if (gateway != null) "$kind $gateway" else kind
    }

    private val kindOrder = listOf(NetworkCapabilities.TRANSPORT_WIFI, NetworkCapabilities.TRANSPORT_ETHERNET, NetworkCapabilities.TRANSPORT_CELLULAR)

    /** A web page, or another app's link (a VPN app's import link); never a file or another app's content. */
    override fun openUrl(url: String) { openIfAble(url) }

    override fun openIfAble(url: String): Boolean {
        val uri = Uri.parse(url)
        val scheme = uri.scheme?.lowercase() ?: return false
        if (scheme == "file" || scheme == "content" || scheme == "intent") return false
        return start(Intent(Intent.ACTION_VIEW, uri))
    }

    override fun copy(text: String) = copy(text, false)

    override fun copy(text: String, sensitive: Boolean) {
        val cm = app.getSystemService(ClipboardManager::class.java) ?: return
        val clip = ClipData.newPlainText("VPN Sync", text)
        if (sensitive) {
            // (Android 13's constant; the same string works on the versions before it that look for it)
            clip.description.extras = PersistableBundle().apply {
                putBoolean(if (Build.VERSION.SDK_INT >= 33) ClipDescription.EXTRA_IS_SENSITIVE else "android.content.extra.IS_SENSITIVE", true)
            }
        }
        try { cm.setPrimaryClip(clip) } catch (_: Exception) { return }
        sensitiveClip = if (sensitive) Pair(text, android.os.SystemClock.elapsedRealtime() + SENSITIVE_CLIP_MS) else null
        if (sensitive) android.os.Handler(android.os.Looper.getMainLooper()).postDelayed({ clearExpiredClip() }, SENSITIVE_CLIP_MS)
    }

    /** The sensitive text last copied, and when it's to go. */
    private var sensitiveClip: Pair<String, Long>? = null

    /**
     * Takes a sensitive copy off the clipboard once its 2 minutes are up, if it's still what's there. Android lets
     * only the app in front read the clipboard, so this runs at the 2 minutes and again whenever the app comes back
     * to the front (MainActivity.onResume); a copy whose time ran out while the app was away goes then. (Android 13
     * and later also clear the clipboard themselves after a while.)
     */
    fun clearExpiredClip() {
        val (text, until) = sensitiveClip ?: return
        if (android.os.SystemClock.elapsedRealtime() < until) return
        val cm = app.getSystemService(ClipboardManager::class.java) ?: return
        try {
            val now = cm.primaryClip ?: return          // (null when Android won't say: in the background)
            if (now.getItemAt(0)?.text?.toString() == text) {
                if (Build.VERSION.SDK_INT >= 28) cm.clearPrimaryClip() else cm.setPrimaryClip(ClipData.newPlainText("", ""))
            }
            sensitiveClip = null
        } catch (_: Exception) {}
    }

    /** The share sheet, with the files (copied where only the share sheet's apps can be let at them) and the text. */
    override val sharedDir: File get() = File(app.cacheDir, SHARE_DIR)

    override suspend fun share(files: List<File>, text: String?) {
        val uris = withContext(Dispatchers.IO) {
            val dir = File(app.cacheDir, SHARE_DIR)
            dir.deleteRecursively()
            dir.mkdirs()
            files.map { f ->
                val copy = if (f.parentFile?.canonicalPath == dir.canonicalPath) f else f.copyTo(File(dir, f.name), overwrite = true)
                FileProvider.getUriForFile(app, authority, copy)
            }
        }
        val intent = when {
            uris.isEmpty() -> Intent(Intent.ACTION_SEND).setType("text/plain")
            uris.size == 1 -> Intent(Intent.ACTION_SEND).setType(mimeFor(files[0].name)).putExtra(Intent.EXTRA_STREAM, uris[0])
            else -> Intent(Intent.ACTION_SEND_MULTIPLE).setType(commonMime(files.map { mimeFor(it.name) }))
                .putParcelableArrayListExtra(Intent.EXTRA_STREAM, ArrayList(uris))
        }
        if (text != null) intent.putExtra(Intent.EXTRA_TEXT, text)
        if (uris.isNotEmpty()) {
            intent.clipData = ClipData.newRawUri(null, uris[0]).apply { uris.drop(1).forEach { addItem(ClipData.Item(it)) } }
            intent.addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
        }
        // (not to this app itself, which takes .vpnsync files shared to it)
        val chooser = Intent.createChooser(intent, null)
            .putExtra(Intent.EXTRA_EXCLUDE_COMPONENTS, arrayOf(ComponentName(app.packageName, "local.vpnsync.android.MainActivity")))
        withContext(Dispatchers.Main) { start(chooser) }
    }

    override suspend fun saveAs(name: String, bytes: ByteArray): Boolean {
        val intent = Intent(Intent.ACTION_CREATE_DOCUMENT).addCategory(Intent.CATEGORY_OPENABLE)
            .setType(mimeFor(name)).putExtra(Intent.EXTRA_TITLE, name)
        val uri = bridge.result(intent)?.takeIf { it.resultCode == Activity.RESULT_OK }?.data?.data ?: return false
        withContext(Dispatchers.IO) {
            (app.contentResolver.openOutputStream(uri, "wt") ?: throw IOException("can't write $name")).use { it.write(bytes) }
        }
        return true
    }

    /**
     * The system's file picker. It can't be limited to [extensions] (a `.vpnsync` has no type Android knows), so
     * any file can be picked and the app checks what it got. Throws an IOException (with a message to show) when
     * the file can't be read or is too big for what the app opens.
     */
    override suspend fun pickFile(extensions: List<String>): PickedFile? {
        val intent = Intent(Intent.ACTION_OPEN_DOCUMENT).addCategory(Intent.CATEGORY_OPENABLE).setType("*/*")
        val uri = bridge.result(intent)?.takeIf { it.resultCode == Activity.RESULT_OK }?.data?.data ?: return null
        return withContext(Dispatchers.IO) { read(uri) }
    }

    /** A file another app hands over (a content: address): its name and bytes. Throws when it can't be read. */
    fun read(uri: Uri): PickedFile {
        if (uri.scheme != "content") throw IOException("not a content address")
        var name = uri.lastPathSegment?.substringAfterLast('/') ?: "file"
        var size = -1L
        try {
            app.contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME, OpenableColumns.SIZE), null, null, null)?.use { c ->
                if (c.moveToFirst()) {
                    c.getColumnIndex(OpenableColumns.DISPLAY_NAME).takeIf { it >= 0 && !c.isNull(it) }?.let { name = c.getString(it) }
                    c.getColumnIndex(OpenableColumns.SIZE).takeIf { it >= 0 && !c.isNull(it) }?.let { size = c.getLong(it) }
                }
            }
        } catch (_: Exception) {}
        if (size > MAX_FILE) throw IOException(tr("The file is too large to open."))
        val input = app.contentResolver.openInputStream(uri) ?: throw IOException("can't read $name")
        val out = ByteArrayOutputStream()
        input.use {
            val buf = ByteArray(64 * 1024)
            while (true) {
                val n = it.read(buf)
                if (n < 0) break
                out.write(buf, 0, n)
                if (out.size() > MAX_FILE) throw IOException(tr("The file is too large to open."))
            }
        }
        return PickedFile(name, out.toByteArray())
    }

    /** The fingerprint, face or screen lock (BIOMETRIC_STRONG or DEVICE_CREDENTIAL); not without a screen lock. */
    override val canLock: Boolean get() {
        val bm = BiometricManager.from(app).canAuthenticate(authenticators)
        val km = app.getSystemService(KeyguardManager::class.java)
        return bm == BiometricManager.BIOMETRIC_SUCCESS || km?.isDeviceSecure == true
    }

    override suspend fun unlock(reason: String): Boolean {
        // Android 15 and later head the prompt with the app's icon and name themselves: the name isn't said twice
        val named = Build.VERSION.SDK_INT >= 35
        val info = BiometricPrompt.PromptInfo.Builder()
            .setTitle(if (named) reason else "VPN Sync")
            .apply { if (!named) setSubtitle(reason) }
            .setAllowedAuthenticators(authenticators)
            .build()
        return bridge.unlock(info)
    }

    /** Android 9 and 10 can't take strong biometrics together with the screen lock; weak there. */
    private val authenticators: Int get() = BiometricManager.Authenticators.DEVICE_CREDENTIAL or
        if (Build.VERSION.SDK_INT >= 30) BiometricManager.Authenticators.BIOMETRIC_STRONG else BiometricManager.Authenticators.BIOMETRIC_WEAK

    private val authority: String get() = app.packageName + ".files"

    /** False when nothing here takes it. */
    private fun start(intent: Intent): Boolean {
        val a = bridge.current
        return try {
            if (a != null) a.startActivity(intent) else app.startActivity(intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
            true
        } catch (_: ActivityNotFoundException) { false
        } catch (_: SecurityException) { false }
    }

    companion object {
        /** The folder in the cache the share sheet gets its files from (androidApp's res/xml/file_paths.xml). */
        const val SHARE_DIR = "share"
        /** More than any key, `.vpnsync` or profile. */
        const val MAX_FILE = 16L * 1024 * 1024

        /** A type for the file's name; files Android has no type for (.vpnsync, .conf, .ovpn) are bytes, so their name stays. */
        fun mimeFor(name: String): String {
            val ext = name.substringAfterLast('.', "").lowercase()
            return MimeTypeMap.getSingleton().getMimeTypeFromExtension(ext)?.takeIf { ext != "conf" && ext != "ovpn" }
                ?: "application/octet-stream"
        }

        private fun commonMime(types: List<String>): String = when {
            types.distinct().size == 1 -> types[0]
            types.all { it.startsWith("text/") } -> "text/*"
            types.all { it.startsWith("image/") } -> "image/*"
            else -> "*/*"
        }
    }
}

/** How long a sensitive copy stays on the clipboard. */
internal const val SENSITIVE_CLIP_MS = 120_000L
