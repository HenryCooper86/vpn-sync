package local.vpnsync.platform

import java.awt.Desktop
import java.awt.FileDialog
import java.awt.Frame
import java.awt.Toolkit
import java.awt.datatransfer.StringSelection
import java.io.File
import java.io.IOException
import java.net.URI
import java.nio.file.FileSystems
import java.nio.file.Files
import java.nio.file.attribute.PosixFilePermissions
import java.util.Locale
import javax.swing.JFileChooser
import javax.swing.JOptionPane
import javax.swing.filechooser.FileNameExtensionFilter
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.swing.Swing
import kotlinx.coroutines.withContext
import local.vpnsync.tr

/** The app's folders on each desktop system. */
object DesktopDirs {
    fun os(name: String = System.getProperty("os.name")): String = name.lowercase().let {
        when {
            "win" in it -> "windows"
            "mac" in it || "darwin" in it -> "macos"
            else -> "linux"
        }
    }

    /**
     * Windows `%APPDATA%\VPN Sync`, Linux `$XDG_DATA_HOME/vpn-sync-app` (`~/.local/share/vpn-sync-app`), macOS
     * (for development) `~/Library/Application Support/VPN Sync App`, apart from the Mac app's own folder.
     */
    fun data(os: String, env: Map<String, String>, home: File): File = when (os) {
        "windows" -> File(env["APPDATA"]?.takeIf { it.isNotBlank() } ?: File(home, "AppData\\Roaming").path, "VPN Sync")
        "macos" -> File(home, "Library/Application Support/VPN Sync App")
        else -> File(xdg(env["XDG_DATA_HOME"]) ?: File(home, ".local/share"), "vpn-sync-app")
    }

    /**
     * Windows `%LOCALAPPDATA%\VPN Sync Cache` (not in `%LOCALAPPDATA%\VPN Sync`: the .msi installs the app there),
     * Linux `$XDG_CACHE_HOME/vpn-sync-app` (`~/.cache/…`), macOS `~/Library/Caches/VPN Sync App`.
     */
    fun cache(os: String, env: Map<String, String>, home: File): File = when (os) {
        "windows" -> File(env["LOCALAPPDATA"]?.takeIf { it.isNotBlank() } ?: File(home, "AppData\\Local").path, "VPN Sync Cache")
        "macos" -> File(home, "Library/Caches/VPN Sync App")
        else -> File(xdg(env["XDG_CACHE_HOME"]) ?: File(home, ".cache"), "vpn-sync-app")
    }

    /** (The XDG spec: a relative path is to be ignored.) */
    private fun xdg(v: String?): File? = v?.takeIf { it.isNotBlank() }?.let { File(it) }?.takeIf { it.isAbsolute }

    /** Makes [dir] (and what's missing above it) and leaves it 0700 where there are POSIX permissions. */
    fun makePrivate(dir: File): File {
        val path = dir.toPath()
        if ("posix" in FileSystems.getDefault().supportedFileAttributeViews()) {
            val mode = PosixFilePermissions.fromString("rwx------")
            if (!Files.isDirectory(path)) Files.createDirectories(path, PosixFilePermissions.asFileAttribute(mode))
            Files.setPosixFilePermissions(path, mode)
        } else {
            Files.createDirectories(path)
        }
        return dir
    }
}

/**
 * Windows, Linux (and macOS, for development). The dialogs are AWT's own on macOS and Windows and Swing's
 * JFileChooser on Linux (the same everywhere, none of GTK's file chooser quirks). Set [window] to the app's window
 * so they open over it.
 */
class DesktopPlatform(
    override val os: String = DesktopDirs.os(),
    private val env: Map<String, String> = System.getenv(),
    home: File = File(System.getProperty("user.home")),
    /** The launcher jpackage made, which started this copy (null: gradle run, the tests); how it updates itself goes by it. */
    private val appPath: String? = System.getProperty("jpackage.app-path"),
    keyring: () -> KeyringAccess? = { JavaKeyring.open() },
) : Platform {
    override val dataDir: File = DesktopDirs.makePrivate(DesktopDirs.data(os, env, home))
    override val cacheDir: File = DesktopDirs.makePrivate(DesktopDirs.cache(os, env, home))
    override val prefs: Prefs = JsonFilePrefs(File(dataDir, "prefs.json"))
    override val secrets: Secrets = DesktopSecrets.choose(dataDir, os, keyring)
    override val systemIsChinese: Boolean = Locale.getDefault().language == "zh"

    /** The window the dialogs belong to. */
    @Volatile var window: Frame? = null

    /** Ends the app as closing its window does (Main.kt sets it): the Update button's last step. */
    @Volatile var quit: (() -> Unit)? = null

    /** How this copy replaces itself (DesktopUpdate.kt), found the first time it's asked. */
    override val selfUpdate: SelfUpdate? by lazy {
        DesktopInstall.find(os, appPath, env)?.let { DesktopSelfUpdate(it, this, env) }
    }

    override suspend fun networkName(): String = DesktopNetwork.name(os)

    override val deviceNet: local.vpnsync.probe.DeviceNet = DesktopDeviceNet(os, env)

    /** Web pages and other apps' links; never a file. */
    override fun openUrl(url: String) {
        val uri = try { URI(url) } catch (_: Exception) { return }
        val scheme = uri.scheme?.lowercase() ?: return
        if (scheme == "file" || scheme == "jar") return
        // (Windows has no smb: links; its Explorer takes the folder as \\name. The name is a plain one: letters, digits, . and -)
        if (scheme == "smb" && os == "windows") {
            val host = uri.host?.takeIf { h -> h.all { it.isLetterOrDigit() || it == '.' || it == '-' } } ?: return
            runCatching { ProcessBuilder("explorer.exe", "\\\\$host").start() }
            return
        }
        Thread {
            val viaDesktop = {
                Desktop.isDesktopSupported() && Desktop.getDesktop().isSupported(Desktop.Action.BROWSE) &&
                    runCatching { Desktop.getDesktop().browse(uri) }.isSuccess
            }
            val viaCommand = {
                val cmd = when (os) {
                    "windows" -> listOf("rundll32", "url.dll,FileProtocolHandler", uri.toASCIIString())
                    "macos" -> listOf("open", uri.toASCIIString())
                    else -> listOf("xdg-open", uri.toASCIIString())
                }
                runCatching { ProcessBuilder(cmd).redirectErrorStream(true).start() }.isSuccess
            }
            // (on Linux, AWT's browse goes through GNOME's libraries, which aren't everywhere)
            if (os == "linux") { viaCommand() || viaDesktop() } else { viaDesktop() || viaCommand() }
        }.apply { isDaemon = true }.start()
    }

    override fun copy(text: String) {
        try { Toolkit.getDefaultToolkit().systemClipboard.setContents(StringSelection(text), null) } catch (_: Exception) {}
    }

    override fun copy(text: String, sensitive: Boolean) {
        copy(text)
        if (!sensitive) return
        // gone after 2 minutes, if it's still what's on the clipboard
        java.util.Timer("clipboard", true).schedule(object : java.util.TimerTask() {
            override fun run() {
                try {
                    val cb = Toolkit.getDefaultToolkit().systemClipboard
                    if (cb.getData(java.awt.datatransfer.DataFlavor.stringFlavor) == text) cb.setContents(StringSelection(""), null)
                } catch (_: Exception) {}
            }
        }, 120_000L)
    }

    /** Asks for a folder and saves the files there (beside what's there, never over it); text goes to the clipboard. */
    override suspend fun share(files: List<File>, text: String?) {
        if (text != null) copy(text)
        if (files.isEmpty()) return
        val folder = chooseFolder(tr("Choose a folder to save the files in")) ?: return
        withContext(Dispatchers.IO) {
            for (f in files) {
                var dest = File(folder, f.name)
                var n = 2
                while (dest.exists()) dest = File(folder, "${f.nameWithoutExtension} $n" + (if (f.extension.isEmpty()) "" else ".${f.extension}")).also { n++ }
                f.copyTo(dest)
            }
        }
    }

    override suspend fun saveAs(name: String, bytes: ByteArray): Boolean = save(name, bytes, secret = false)
    override suspend fun saveSecret(name: String, bytes: ByteArray): Boolean = save(name, bytes, secret = true)

    private suspend fun save(name: String, bytes: ByteArray, secret: Boolean): Boolean {
        val dest = withContext(Dispatchers.Swing) {
            if (os == "linux") {
                val chooser = JFileChooser().apply {
                    dialogTitle = tr("Save")
                    selectedFile = File(currentDirectory, name)
                }
                var picked: File? = null
                while (picked == null) {
                    if (chooser.showSaveDialog(window) != JFileChooser.APPROVE_OPTION) return@withContext null
                    val f = chooser.selectedFile ?: return@withContext null
                    if (!f.exists() || confirmReplace(f)) picked = f
                }
                picked
            } else {
                // (both systems ask before replacing a file themselves)
                val d = FileDialog(window, tr("Save"), FileDialog.SAVE).apply { file = name }
                d.isVisible = true
                val file = d.file ?: return@withContext null
                File(d.directory, file)
            }
        } ?: return false
        withContext(Dispatchers.IO) {
            if (secret) {
                // (the file is this user's only before anything is in it; Windows has no such permissions)
                if (!dest.exists()) dest.createNewFile()
                runCatching { Files.setPosixFilePermissions(dest.toPath(), PosixFilePermissions.fromString("rw-------")) }
            }
            Files.write(dest.toPath(), bytes)
        }
        return true
    }

    /** Throws an IOException (with a message to show) when the file can't be read or is too big for what the app opens. */
    override suspend fun pickFile(extensions: List<String>): PickedFile? {
        val exts = extensions.map { it.removePrefix(".").lowercase() }.filter { it.isNotEmpty() }
        val file = withContext(Dispatchers.Swing) {
            if (os == "linux") {
                val chooser = JFileChooser().apply {
                    dialogTitle = tr("Open")
                    isFileHidingEnabled = false              // (SSH keys are in ~/.ssh)
                    if (exts.isNotEmpty()) {
                        val filter = FileNameExtensionFilter(exts.joinToString(", ") { ".$it" }, *exts.toTypedArray())
                        addChoosableFileFilter(filter)
                        fileFilter = filter
                    }
                }
                if (chooser.showOpenDialog(window) == JFileChooser.APPROVE_OPTION) chooser.selectedFile else null
            } else {
                val d = FileDialog(window, tr("Open"), FileDialog.LOAD)
                if (exts.isNotEmpty()) {
                    // macOS honours the filter; Windows only a pattern in the name field
                    d.setFilenameFilter { _, n -> exts.any { n.lowercase().endsWith(".$it") } }
                    if (os == "windows") d.file = exts.joinToString(";") { "*.$it" }
                }
                d.isVisible = true
                d.file?.let { File(d.directory, it) }
            }
        } ?: return null
        return withContext(Dispatchers.IO) {
            if (file.length() > MAX_PICK) throw IOException(tr("The file is too large to open."))
            PickedFile(file.name, file.readBytes())
        }
    }

    /**
     * The app lock: Windows only, with Windows Hello (WindowsHello.kt). Linux has no dependable way to ask for the
     * user's password without a helper installed as root (polkit needs an action installed for the app; PAM from
     * the app's own user needs a service file, and a wrong password counts towards the account's own lockout), so
     * it doesn't lock rather than lock in a way that doesn't hold; Settings says so.
     */
    override val canLock: Boolean = os == "windows"
    @Volatile override var unlockProblem: String? = null
        private set

    /** Windows Hello, over the app's window; anything but a yes (a cancel, an error, another system) is a no. */
    override suspend fun unlock(reason: String): Boolean {
        unlockProblem = null
        if (!canLock) return false
        val hwnd = withContext(Dispatchers.Swing) { WindowsHello.handle(window) }
        val answer = withContext(Dispatchers.IO) { WindowsHello.verify(hwnd, reason) }
        unlockProblem = WindowsHello.problem(answer)
        return answer == WindowsHello.Answer.Verified
    }

    override suspend fun lockUnavailable(): String? = when {
        canLock -> WindowsHello.problem(withContext(Dispatchers.IO) { WindowsHello.availability() })
        os == "linux" -> linuxLockText()
        else -> tr("The app lock is for Windows here.")
    }

    private suspend fun chooseFolder(title: String): File? = withContext(Dispatchers.Swing) {
        if (os == "macos") {
            val key = "apple.awt.fileDialogForDirectories"
            val was = System.getProperty(key)
            System.setProperty(key, "true")
            try {
                val d = FileDialog(window, title, FileDialog.LOAD)
                d.isVisible = true
                d.file?.let { File(d.directory, it) }
            } finally {
                if (was == null) System.clearProperty(key) else System.setProperty(key, was)
            }
        } else {
            val chooser = JFileChooser().apply {
                dialogTitle = title
                fileSelectionMode = JFileChooser.DIRECTORIES_ONLY
            }
            if (chooser.showDialog(window, tr("Save")) == JFileChooser.APPROVE_OPTION) chooser.selectedFile else null
        }
    }

    private fun confirmReplace(f: File): Boolean {
        val options = arrayOf(tr("Replace"), tr("Cancel"))
        return JOptionPane.showOptionDialog(window, tr("“%@” already exists.", f.name), tr("Save"),
            JOptionPane.DEFAULT_OPTION, JOptionPane.WARNING_MESSAGE, null, options, options[1]) == 0
    }

    companion object {
        /** Why Linux has no app lock (Settings). */
        fun linuxLockText() = tr("VPN Sync can't lock itself on Linux: there's no dependable way for it to ask for your password without a helper installed as root. Lock your screen when you leave the computer; the files and the vpn-sync command aren't behind an app lock anyway.")

        /** More than any key or `.vpnsync` file. */
        const val MAX_PICK = 16L * 1024 * 1024
    }
}
