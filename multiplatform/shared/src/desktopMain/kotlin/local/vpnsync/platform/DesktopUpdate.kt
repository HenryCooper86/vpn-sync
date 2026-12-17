package local.vpnsync.platform

import java.io.File
import java.nio.file.Files
import java.nio.file.StandardCopyOption
import java.util.Base64
import java.util.concurrent.TimeUnit
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import local.vpnsync.model.SignedRelease
import local.vpnsync.tr

// The Update button on Windows and Linux (docs/updates.md). Which way depends on how this copy was installed, which
// the launcher jpackage made tells (the jpackage.app-path property):
//   - Windows, from the .msi (%LOCALAPPDATA%\VPN Sync): a running app can't overwrite its own files, so a helper waits
//     for it to end, checks the .msi's SHA-256 again, runs Windows Installer for this user and opens the app again;
//   - Linux, from the .deb or .rpm (/opt/vpn-sync-app, the package vpn-sync-app): one pkexec call, which asks for the
//     password, copies the file to a folder only root can write to, checks it there and installs it with apt-get, dnf
//     or zypper (else dpkg or rpm); then the app opens again;
//   - Linux, from the .tar.gz (a vpn-sync-app folder this user can write to): the new folder is unpacked beside it and
//     the two change places.
// Anything else (gradle run, the build folder, a folder that can't be written to, no pkexec, the Mac) has no Update.
// Untrusted values never go into a command's text: they are separate arguments, or the helper's environment.

/** How this copy of the desktop app was installed, when it can replace itself. */
data class DesktopInstall(val kind: Kind, val launcher: File, val folder: File) {
    enum class Kind(val file: String) { Msi("msi"), Deb("deb"), Rpm("rpm"), TarGz("tar.gz") }

    companion object {
        /** The folder the .deb and .rpm install to (jpackage's, for the package name vpn-sync-app). */
        const val PACKAGE_FOLDER = "/opt/vpn-sync-app"
        const val PACKAGE = "vpn-sync-app"

        /**
         * How this copy was installed, from its launcher's path [appPath] (null when it wasn't started by one);
         * [run] gives a command's output (null when it failed), [onPath] whether a program is on the PATH.
         */
        fun find(os: String, appPath: String?, env: Map<String, String>,
                 run: (List<String>) -> String? = ::output, onPath: (String) -> Boolean = { which(it, env) != null }): DesktopInstall? {
            if (appPath.isNullOrEmpty()) return null
            val launcher = File(appPath).absoluteFile
            if (!launcher.isFile) return null
            when (os) {
                "windows" -> {
                    // per-user .msi: the launcher is in %LOCALAPPDATA%\VPN Sync
                    val local = env["LOCALAPPDATA"]?.takeIf { it.isNotBlank() } ?: return null
                    val folder = launcher.parentFile ?: return null
                    if (!folder.path.equals(File(local, "VPN Sync").path, ignoreCase = true)) return null
                    if (!File(powershell(env)).isFile) return null
                    return DesktopInstall(Kind.Msi, launcher, folder)
                }
                "linux" -> {
                    // the launcher is <folder>/bin/<name>
                    val folder = launcher.parentFile?.takeIf { it.name == "bin" }?.parentFile ?: return null
                    if (folder.path == PACKAGE_FOLDER) {
                        if (!onPath("pkexec")) return null
                        if (onPath("dpkg-query") && run(listOf("dpkg-query", "-S", launcher.path))?.startsWith("$PACKAGE:") == true) {
                            return DesktopInstall(Kind.Deb, launcher, folder)
                        }
                        if (onPath("rpm") && run(listOf("rpm", "-qf", "--queryformat", "%{NAME}", launcher.path))?.trim() == PACKAGE) {
                            return DesktopInstall(Kind.Rpm, launcher, folder)
                        }
                        return null
                    }
                    // the .tar.gz's folder: named vpn-sync-app, with its vpn-sync-app link to the program (.github/linux-tarball.sh)
                    val parent = folder.parentFile ?: return null
                    if (folder.name == PACKAGE && Files.isSymbolicLink(File(folder, PACKAGE).toPath()) &&
                        Files.isWritable(folder.toPath()) && Files.isWritable(parent.toPath())) {
                        return DesktopInstall(Kind.TarGz, launcher, folder)
                    }
                    return null
                }
                else -> return null
            }
        }

        fun powershell(env: Map<String, String>): String =
            File(env["SystemRoot"]?.takeIf { it.isNotBlank() } ?: "C:\\Windows", "System32\\WindowsPowerShell\\v1.0\\powershell.exe").path

        /** A program's path on the PATH, or null. */
        fun which(name: String, env: Map<String, String>): File? =
            env["PATH"].orEmpty().split(File.pathSeparator).filter { it.isNotEmpty() }.map { File(it, name) }.firstOrNull { it.isFile && it.canExecute() }

        /** A short command's output, or null when it failed or took more than a few seconds. */
        fun output(cmd: List<String>): String? = try {
            val p = ProcessBuilder(cmd).redirectErrorStream(true).redirectInput(ProcessBuilder.Redirect.from(File("/dev/null"))).start()
            val text = p.inputStream.bufferedReader().use { r -> r.readText().take(64 * 1024) }
            if (!p.waitFor(5, TimeUnit.SECONDS)) { p.destroyForcibly(); null } else if (p.exitValue() == 0) text else null
        } catch (_: Exception) { null }
    }
}

/** What runs a helper; the tests see what it was given. */
fun interface Launcher {
    /** Starts [cmd] with [env] added to this app's environment, its output to [log] (or nowhere); does not wait. */
    fun start(cmd: List<String>, env: Map<String, String>, log: File?): Process
}

/** The Update button's last step on Windows and Linux. */
class DesktopSelfUpdate(
    val install: DesktopInstall,
    private val platform: DesktopPlatform,
    private val sysEnv: Map<String, String> = System.getenv(),
) : SelfUpdate {
    /**
     * What runs the .deb's or .rpm's install as root: pkexec, which asks for the password. (The tests run as root in a
     * container, where there is no password to ask for, and put a stand-in here; the app never changes it.)
     */
    internal var elevate: List<String> = listOf("pkexec")
    internal var launcher: Launcher = Launcher { cmd, env, log ->
        val pb = ProcessBuilder(cmd)
        pb.environment().putAll(env)
        if (log != null) pb.redirectErrorStream(true).redirectOutput(log) else pb.redirectOutput(ProcessBuilder.Redirect.DISCARD).redirectError(ProcessBuilder.Redirect.DISCARD)
        pb.start().also { it.outputStream.close() }      // (nothing to read from: pkexec asks in its own window)
    }

    override fun fileName(version: String): String? =
        SignedRelease.fileFor(version, platform.os, if (platform.os == "windows") "x64" else SignedRelease.arch(), install.kind.file)

    override fun note(version: String): String? = when (install.kind) {
        DesktopInstall.Kind.Msi -> tr("VPN Sync closes, installs %@ and opens again.", version)
        DesktopInstall.Kind.Deb, DesktopInstall.Kind.Rpm -> tr("The system asks for your password to install it.")
        DesktopInstall.Kind.TarGz -> null
    }

    override suspend fun install(file: File, version: String, sha256: String): Boolean {
        if (!sha.matches(sha256) || fileName(version) != file.name) throw UpdateFailed(failed())
        when (install.kind) {
            DesktopInstall.Kind.Msi -> windows(file, version, sha256)
            DesktopInstall.Kind.Deb, DesktopInstall.Kind.Rpm -> { if (!asRoot(file, sha256)) return false }
            DesktopInstall.Kind.TarGz -> unpackBeside(file)
        }
        // (the app ends before the store's own clean-up runs; the .msi has gone to the helper already)
        withContext(Dispatchers.IO) { file.delete() }
        quit()
        return true
    }

    // MARK: Windows

    private suspend fun windows(file: File, version: String, sha256: String) = withContext(Dispatchers.IO) {
        // the store deletes its folder when this returns: the .msi goes where the helper deletes it
        val dir = File(platform.cacheDir, "update-msi")
        dir.deleteRecursively()
        dir.mkdirs()
        val msi = File(dir, file.name)
        try { Files.move(file.toPath(), msi.toPath(), StandardCopyOption.REPLACE_EXISTING) } catch (_: Exception) { throw UpdateFailed(failed()) }
        val (cmd, env) = windowsHelper(msi, sha256, version, ProcessHandle.current().pid())
        try { launcher.start(cmd, env, null) } catch (_: Exception) { msi.delete(); throw UpdateFailed(failed()) }
    }

    /** The helper's command (fixed words and the script, encoded) and its environment (the paths and the rest). */
    internal fun windowsHelper(msi: File, sha256: String, version: String, pid: Long): Pair<List<String>, Map<String, String>> {
        val encoded = Base64.getEncoder().encodeToString(WINDOWS_HELPER.toByteArray(Charsets.UTF_16LE))
        val cmd = listOf(DesktopInstall.powershell(sysEnv), "-NoProfile", "-NonInteractive", "-ExecutionPolicy", "Bypass",
            "-WindowStyle", "Hidden", "-EncodedCommand", encoded)
        val env = mapOf(
            "VPNSYNC_PID" to pid.toString(),
            "VPNSYNC_MSI" to msi.path,
            "VPNSYNC_SHA256" to sha256,
            "VPNSYNC_APP" to install.launcher.path,
            "VPNSYNC_VERSION" to version,
            "VPNSYNC_FAILED" to File(platform.cacheDir, local.vpnsync.store.FAILED_FILE).path,
        )
        return cmd to env
    }

    // MARK: Linux, .deb and .rpm

    /** True when it was installed; false when the password question was cancelled. */
    private suspend fun asRoot(file: File, sha256: String): Boolean = withContext(Dispatchers.IO) {
        val log = File(platform.cacheDir, "update.log")
        val code = try {
            val p = launcher.start(rootCommand(file, sha256), emptyMap(), log)
            p.waitFor()
        } catch (_: Exception) { throw UpdateFailed(failed()) }
        when (code) {
            0 -> {}
            NOT_THE_FILE -> throw UpdateFailed(tr("The download isn't the signed release, so it wasn't installed."))
            126 -> return@withContext false          // (pkexec: the password question was dismissed)
            else -> throw UpdateFailed(failed())
        }
        reopen(null)
        true
    }

    /** pkexec, then sh with the fixed script and the file, its SHA-256 and its name as arguments. */
    internal fun rootCommand(file: File, sha256: String): List<String> =
        elevate + listOf("/bin/sh", "-c", LINUX_ROOT, "sh", file.absolutePath, sha256, file.name)

    // MARK: Linux, .tar.gz

    private suspend fun unpackBeside(file: File) = withContext(Dispatchers.IO) {
        val folder = install.folder
        val parent = folder.parentFile ?: throw UpdateFailed(failed())
        val tag = ProcessHandle.current().pid()
        val fresh = File(parent, ".${folder.name}-new-$tag")
        val old = File(parent, ".${folder.name}-old-$tag")
        fresh.deleteRecursively()
        old.deleteRecursively()
        try {
            fresh.mkdirs()
            val p = launcher.start(listOf("tar", "--no-same-owner", "-xzf", file.absolutePath, "-C", fresh.absolutePath), emptyMap(), File(platform.cacheDir, "update.log"))
            if (p.waitFor() != 0) throw UpdateFailed(failed())
            // the tarball has one folder, vpn-sync-app, with the same program in it
            val unpacked = File(fresh, DesktopInstall.PACKAGE)
            val program = File(unpacked, "bin/${install.launcher.name}")
            if (fresh.list()?.toList() != listOf(DesktopInstall.PACKAGE) || !program.isFile || !program.canExecute()) throw UpdateFailed(failed())
            Files.move(folder.toPath(), old.toPath(), StandardCopyOption.ATOMIC_MOVE)
            try {
                Files.move(unpacked.toPath(), folder.toPath(), StandardCopyOption.ATOMIC_MOVE)
            } catch (e: Exception) {
                Files.move(old.toPath(), folder.toPath(), StandardCopyOption.ATOMIC_MOVE)       // (put back)
                throw UpdateFailed(failed())
            }
        } catch (e: UpdateFailed) { fresh.deleteRecursively(); throw e } catch (_: Exception) { fresh.deleteRecursively(); throw UpdateFailed(failed()) }
        fresh.deleteRecursively()
        // (the old folder goes once this app has ended: it runs from it until then)
        reopen(old)
    }

    // MARK: both

    /** Starts the app again once this one has ended (and deletes [old] first). */
    private fun reopen(old: File?) {
        val pid = ProcessHandle.current().pid().toString()
        val cmd = reopenCommand(pid, old)
        try { launcher.start(cmd, emptyMap(), null) } catch (_: Exception) {}
    }

    internal fun reopenCommand(pid: String, old: File?): List<String> {
        val setsid = if (DesktopInstall.which("setsid", sysEnv) != null) listOf("setsid") else emptyList()
        return setsid + listOf("/bin/sh", "-c", LINUX_REOPEN, "sh", pid, install.launcher.path, old?.path ?: "")
    }

    /** Ends the app as its window's close does (Main.kt sets it). */
    private suspend fun quit() = withContext(Dispatchers.Main) {
        val q = platform.quit
        if (q != null) q() else kotlin.system.exitProcess(0)
    }

    private fun failed() = tr("The update couldn't be installed. VPN Sync is as it was.")

    companion object {
        private val sha = Regex("[0-9a-f]{64}")
        /** The root script's answer when the copy it made isn't the signed file. */
        const val NOT_THE_FILE = 65

        /**
         * Run as root by pkexec: $1 the downloaded file, $2 its signed SHA-256, $3 its name. The copy in a folder only
         * root can write to is the one checked and installed, so nothing can change it in between.
         */
        val LINUX_ROOT = """
            set -eu
            src=${'$'}1; sum=${'$'}2; name=${'$'}3
            case "${'$'}name" in VPN-Sync-*.deb|VPN-Sync-*.rpm) ;; *) exit 64 ;; esac
            dir=${'$'}(mktemp -d /tmp/vpn-sync-update.XXXXXXXX)
            trap 'rm -rf "${'$'}dir"' EXIT
            cp -- "${'$'}src" "${'$'}dir/${'$'}name"
            got=${'$'}(sha256sum "${'$'}dir/${'$'}name" | cut -d ' ' -f 1)
            [ "${'$'}got" = "${'$'}sum" ] || exit $NOT_THE_FILE
            case "${'$'}name" in
            *.deb)
                if command -v apt-get >/dev/null 2>&1; then DEBIAN_FRONTEND=noninteractive apt-get install -y "${'$'}dir/${'$'}name"
                else dpkg -i "${'$'}dir/${'$'}name"; fi ;;
            *.rpm)
                if command -v dnf >/dev/null 2>&1; then dnf install -y --nogpgcheck "${'$'}dir/${'$'}name"
                elif command -v zypper >/dev/null 2>&1; then zypper --non-interactive install --allow-unsigned-rpm "${'$'}dir/${'$'}name"
                else rpm -U "${'$'}dir/${'$'}name"; fi ;;
            esac
        """.trimIndent() + "\n"

        /** Waits for $1 (this app) to end, deletes $3 (the old folder) when there is one, and starts $2. */
        val LINUX_REOPEN = """
            while kill -0 "${'$'}1" 2>/dev/null; do sleep 0.2; done
            [ -z "${'$'}3" ] || rm -rf -- "${'$'}3"
            exec "${'$'}2"
        """.trimIndent() + "\n"

        /**
         * Windows' helper, in PowerShell; everything it is told is in its environment. It waits for the app to end,
         * checks the .msi's SHA-256 again, installs it for this user (the same upgrade code: it replaces the old
         * version) and starts the app again, also when it failed, and leaves a note then for the app to say so.
         */
        val WINDOWS_HELPER = """
            ${'$'}ErrorActionPreference = 'Stop'
            ${'$'}msi = ${'$'}env:VPNSYNC_MSI
            ${'$'}ok = ${'$'}false
            try {
                ${'$'}until = (Get-Date).AddMinutes(2)
                while (Get-Process -Id ([int]${'$'}env:VPNSYNC_PID) -ErrorAction SilentlyContinue) {
                    if ((Get-Date) -gt ${'$'}until) { throw 'VPN Sync is still open' }
                    Start-Sleep -Milliseconds 200
                }
                ${'$'}got = (Get-FileHash -Algorithm SHA256 -LiteralPath ${'$'}msi).Hash.ToLowerInvariant()
                if (${'$'}got -ne ${'$'}env:VPNSYNC_SHA256) { throw 'not the signed file' }
                ${'$'}msiexec = Join-Path ${'$'}env:SystemRoot 'System32\msiexec.exe'
                ${'$'}p = Start-Process -FilePath ${'$'}msiexec -ArgumentList @('/i', ('"' + ${'$'}msi + '"'), '/passive', '/norestart') -Wait -PassThru
                ${'$'}ok = (${'$'}p.ExitCode -eq 0) -or (${'$'}p.ExitCode -eq 3010) -or (${'$'}p.ExitCode -eq 1641)
            } catch { ${'$'}ok = ${'$'}false }
            if (-not ${'$'}ok) { Set-Content -LiteralPath ${'$'}env:VPNSYNC_FAILED -Value ${'$'}env:VPNSYNC_VERSION -Encoding ASCII -ErrorAction SilentlyContinue }
            Remove-Item -LiteralPath ${'$'}msi -Force -ErrorAction SilentlyContinue
            Start-Process -FilePath ${'$'}env:VPNSYNC_APP
        """.trimIndent() + "\n"
    }
}
