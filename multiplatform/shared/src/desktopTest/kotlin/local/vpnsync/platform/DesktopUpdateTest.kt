package local.vpnsync.platform

import java.io.File
import java.nio.file.Files
import java.util.Base64
import kotlin.test.AfterTest
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertFalse
import kotlin.test.assertNull
import kotlin.test.assertTrue
import kotlinx.coroutines.runBlocking
import local.vpnsync.Strings

/**
 * How the desktop app finds the way it was installed, and what its helpers are given. Windows' helper can't run
 * here: its command and environment are checked instead (the paths with spaces go in the environment, never into a
 * command line). The .tar.gz swap runs for real, with tar.
 */
class DesktopUpdateTest {
    init { runBlocking { Strings.load() }; Strings.language = Strings.Language.English }
    @AfterTest fun reset() { Strings.language = Strings.Language.System; tmp.deleteRecursively() }

    private val tmp: File = Files.createTempDirectory("desktop-update test").toFile()

    private fun launcherIn(folder: File, name: String = "VPN Sync"): File =
        File(folder, "bin/$name").apply { parentFile.mkdirs(); writeText("#!/bin/sh\n"); setExecutable(true) }

    private fun platform(os: String, env: Map<String, String> = emptyMap()) =
        DesktopPlatform(os = os, env = mapOf("XDG_DATA_HOME" to File(tmp, "data").path, "XDG_CACHE_HOME" to File(tmp, "cache dir").path,
            "LOCALAPPDATA" to File(tmp, "Local").path, "APPDATA" to File(tmp, "Roaming").path) + env, home = tmp, appPath = null) { null }

    @Test fun noLauncherNoUpdate() {
        assertNull(DesktopInstall.find("linux", null, emptyMap()))
        assertNull(DesktopInstall.find("windows", "", emptyMap()))
        assertNull(DesktopInstall.find("linux", File(tmp, "missing/bin/VPN Sync").path, emptyMap()))
        assertNull(platform("linux").selfUpdate, "gradle run, the tests: no jpackage launcher")
    }

    @Test fun theTarballsFolder() {
        val folder = File(tmp, "apps/vpn-sync-app")
        val launcher = launcherIn(folder)
        Files.createSymbolicLink(File(folder, "vpn-sync-app").toPath(), File("bin/VPN Sync").toPath())
        val found = DesktopInstall.find("linux", launcher.path, emptyMap(), run = { null }, onPath = { false })
        assertEquals(DesktopInstall(DesktopInstall.Kind.TarGz, launcher.absoluteFile, folder.absoluteFile), found)
        // a folder that can't be written to
        File(tmp, "apps").setWritable(false)
        try { assertNull(DesktopInstall.find("linux", launcher.path, emptyMap(), run = { null }, onPath = { false })) } finally { File(tmp, "apps").setWritable(true) }
    }

    @Test fun theBuildFolderIsNotATarball() {
        // createDistributable's folder: "VPN Sync", no vpn-sync-app link
        val launcher = launcherIn(File(tmp, "build/compose/binaries/main/app/VPN Sync"))
        assertNull(DesktopInstall.find("linux", launcher.path, emptyMap(), run = { null }, onPath = { true }))
        // nor a folder named so without the link
        val other = launcherIn(File(tmp, "x/vpn-sync-app"))
        assertNull(DesktopInstall.find("linux", other.path, emptyMap(), run = { null }, onPath = { true }))
    }

    @Test fun thePackagesFolderGoesByWhoOwnsIt() {
        val launcher = File("/opt/vpn-sync-app/bin/VPN Sync")
        if (!launcher.isFile) {
            // (only where it is installed: the paths are /opt's; the rest is the same code as find's)
            assertNull(DesktopInstall.find("linux", launcher.path, emptyMap(), run = { "vpn-sync-app: ${launcher.path}" }, onPath = { true }))
            return
        }
        val asked = mutableListOf<List<String>>()
        val deb = DesktopInstall.find("linux", launcher.path, emptyMap(), run = { asked += it; "vpn-sync-app: ${launcher.path}\n" }, onPath = { true })
        assertEquals(DesktopInstall.Kind.Deb, deb?.kind)
        assertEquals(listOf("dpkg-query", "-S", launcher.path), asked.first())
        assertNull(DesktopInstall.find("linux", launcher.path, emptyMap(), run = { it.takeIf { false }?.toString() }, onPath = { true }), "not the package's")
        assertNull(DesktopInstall.find("linux", launcher.path, emptyMap(), run = { "vpn-sync-app: x" }, onPath = { it != "pkexec" }), "no pkexec")
        val rpm = DesktopInstall.find("linux", launcher.path, emptyMap(), run = { if (it[0] == "rpm") "vpn-sync-app" else null }, onPath = { it != "dpkg-query" })
        assertEquals(DesktopInstall.Kind.Rpm, rpm?.kind)
    }

    @Test fun windowsFromTheMsiOnly() {
        val local = File(tmp, "Local")
        val launcher = File(local, "VPN Sync/VPN Sync.exe").apply { parentFile.mkdirs(); writeText("") }
        val root = File(tmp, "Windows").apply { File(this, "System32/WindowsPowerShell/v1.0/powershell.exe").also { it.parentFile.mkdirs(); it.writeText("") } }
        // (on this machine the separators are /: the Windows names are joined the same way here)
        val env = mapOf("LOCALAPPDATA" to local.path, "SystemRoot" to root.path)
        val found = DesktopInstall.find("windows", launcher.path, env)
        if (File.separatorChar == '\\') assertEquals(DesktopInstall.Kind.Msi, found?.kind)
        assertNull(DesktopInstall.find("windows", launcherIn(File(tmp, "elsewhere")).path, env), "not where the .msi installs")
        assertNull(DesktopInstall.find("macos", launcher.path, env))
    }

    private fun install(kind: DesktopInstall.Kind, folder: File, os: String = "linux", env: Map<String, String> = emptyMap()) =
        DesktopSelfUpdate(DesktopInstall(kind, File(folder, if (os == "windows") "VPN Sync.exe" else "bin/VPN Sync"), folder), platform(os, env), env)

    @Test fun whatEachSaysBeforehand() {
        val f = File(tmp, "x")
        assertEquals("VPN Sync closes, installs 1.15.0 and opens again.", install(DesktopInstall.Kind.Msi, f, "windows").note("1.15.0"))
        assertEquals("The system asks for your password to install it.", install(DesktopInstall.Kind.Deb, f).note("1.15.0"))
        assertEquals("The system asks for your password to install it.", install(DesktopInstall.Kind.Rpm, f).note("1.15.0"))
        assertNull(install(DesktopInstall.Kind.TarGz, f).note("1.15.0"))
        assertEquals("VPN-Sync-1.15.0-windows-x64.msi", install(DesktopInstall.Kind.Msi, f, "windows").fileName("1.15.0"))
        val arch = local.vpnsync.model.SignedRelease.arch()
        assertEquals("VPN-Sync-1.15.0-linux-$arch.deb", install(DesktopInstall.Kind.Deb, f).fileName("1.15.0"))
        assertEquals("VPN-Sync-1.15.0-linux-$arch.tar.gz", install(DesktopInstall.Kind.TarGz, f).fileName("1.15.0"))
    }

    @Test fun windowsHelperGetsThePathsInItsEnvironment() {
        val home = "C:\\Users\\Ann Lee\\AppData\\Local"
        val u = install(DesktopInstall.Kind.Msi, File("$home\\VPN Sync"), "windows", mapOf("SystemRoot" to "C:\\Windows"))
        val msi = File("$home\\VPN Sync Cache\\update-msi\\VPN-Sync-1.15.0-windows-x64.msi")
        val sha = "ab".repeat(32)
        val (cmd, env) = u.windowsHelper(msi, sha, "1.15.0", 4242)
        assertEquals(File("C:\\Windows", "System32\\WindowsPowerShell\\v1.0\\powershell.exe").path, cmd[0])
        assertEquals(listOf("-NoProfile", "-NonInteractive", "-ExecutionPolicy", "Bypass", "-WindowStyle", "Hidden", "-EncodedCommand"), cmd.subList(1, 8))
        assertEquals(9, cmd.size)
        // nothing on the command line but fixed words and the script: no space, no quote, nothing of the user's
        for (a in cmd.drop(1)) assertFalse(a.any { it.isWhitespace() || it == '"' || it == '\'' }, a)
        assertEquals(DesktopSelfUpdate.WINDOWS_HELPER, String(Base64.getDecoder().decode(cmd[8]), Charsets.UTF_16LE))
        assertEquals(msi.path, env["VPNSYNC_MSI"])
        assertEquals(sha, env["VPNSYNC_SHA256"])
        assertEquals("4242", env["VPNSYNC_PID"])
        assertEquals("1.15.0", env["VPNSYNC_VERSION"])
        assertEquals(File("$home\\VPN Sync", "VPN Sync.exe").path, env["VPNSYNC_APP"])
        assertTrue(env["VPNSYNC_FAILED"]!!.endsWith("update-failed"))
        // the script quotes the .msi's path for msiexec itself, and passes the rest as PowerShell values
        assertTrue("('\"' + \$msi + '\"')" in DesktopSelfUpdate.WINDOWS_HELPER)
        assertTrue("-LiteralPath \$msi" in DesktopSelfUpdate.WINDOWS_HELPER)
        assertTrue("Start-Process -FilePath \$env:VPNSYNC_APP" in DesktopSelfUpdate.WINDOWS_HELPER)
    }

    @Test fun theRootCommandPassesTheFileAsArguments() {
        val u = install(DesktopInstall.Kind.Deb, File("/opt/vpn-sync-app"))
        val file = File(tmp, "cache dir/update/VPN-Sync-1.15.0-linux-x64.deb")
        val cmd = u.rootCommand(file, "cd".repeat(32))
        assertEquals(listOf("pkexec", "/bin/sh", "-c", DesktopSelfUpdate.LINUX_ROOT, "sh", file.absolutePath, "cd".repeat(32), "VPN-Sync-1.15.0-linux-x64.deb"), cmd)
        val again = u.reopenCommand("77", null)
        assertEquals(listOf("/bin/sh", "-c", DesktopSelfUpdate.LINUX_REOPEN, "sh", "77", "/opt/vpn-sync-app/bin/VPN Sync", ""), again.dropWhile { it == "setsid" })
    }

    @Test fun theRootScriptRefusesAnotherFile() {
        if (DesktopInstall.which("sha256sum", System.getenv()) == null) return          // (Linux's coreutils)
        val f = File(tmp, "VPN-Sync-1.15.0-linux-x64.deb").apply { writeText("not it") }
        val p = ProcessBuilder(listOf("/bin/sh", "-c", DesktopSelfUpdate.LINUX_ROOT, "sh", f.path, "00".repeat(32), f.name)).redirectErrorStream(true).start()
        p.inputStream.readBytes()
        assertEquals(DesktopSelfUpdate.NOT_THE_FILE, p.waitFor())
    }

    /** The tarball's folder: the new one unpacked beside it, the two change places, and the app opens again. */
    @Test fun theTarballSwap() = runBlocking {
        val apps = File(tmp, "my apps")
        val folder = File(apps, "vpn-sync-app")
        launcherIn(folder)
        File(folder, "lib/app").mkdirs(); File(folder, "lib/app/version").writeText("1.13.0")
        // the new version's tarball, as .github/linux-tarball.sh makes it
        val made = File(tmp, "made/vpn-sync-app")
        launcherIn(made)
        File(made, "lib/app").mkdirs(); File(made, "lib/app/version").writeText("1.15.0")
        Files.createSymbolicLink(File(made, "vpn-sync-app").toPath(), File("bin/VPN Sync").toPath())
        val tarball = File(tmp, "cache dir/update/VPN-Sync-1.15.0-linux-${local.vpnsync.model.SignedRelease.arch()}.tar.gz").apply { parentFile.mkdirs() }
        assertEquals(0, ProcessBuilder("tar", "-czf", tarball.path, "-C", made.parentFile.path, "vpn-sync-app").start().waitFor())

        val p = platform("linux")
        var quit = 0
        p.quit = { quit++ }
        val u = DesktopSelfUpdate(DesktopInstall(DesktopInstall.Kind.TarGz, File(folder, "bin/VPN Sync"), folder), p, System.getenv())
        val started = mutableListOf<List<String>>()
        val real = u.launcher
        u.launcher = Launcher { cmd, env, log -> started += cmd; if (cmd[0] == "tar") real.start(cmd, env, log) else ProcessBuilder("true").start() }
        assertTrue(u.install(tarball, "1.15.0", local.vpnsync.model.SignedRelease.sha256(tarball)))
        assertEquals("1.15.0", File(folder, "lib/app/version").readText())
        assertTrue(File(folder, "bin/VPN Sync").canExecute())
        assertEquals(1, quit)
        assertFalse(tarball.exists(), "the download is deleted before the app ends")
        // the old one waits beside it until the app has ended; the helper deletes it then and opens the new one
        val old = apps.listFiles()!!.single { it.name.startsWith(".vpn-sync-app-old-") }
        assertEquals("1.13.0", File(old, "lib/app/version").readText())
        val reopen = started.last().dropWhile { it == "setsid" }
        assertEquals(listOf("/bin/sh", "-c", DesktopSelfUpdate.LINUX_REOPEN, "sh", ProcessHandle.current().pid().toString(), File(folder, "bin/VPN Sync").path, old.path), reopen)
        assertEquals(setOf("vpn-sync-app", old.name), apps.list()!!.toSet(), "nothing else left beside it")
    }

    @Test fun aTarballThatIsntTheAppLeavesItAsItWas() = runBlocking {
        val apps = File(tmp, "apps2")
        val folder = File(apps, "vpn-sync-app")
        launcherIn(folder)
        val bad = File(tmp, "bad/other").apply { mkdirs(); File(this, "x").writeText("x") }
        val tarball = File(tmp, "cache dir/update/VPN-Sync-1.15.0-linux-${local.vpnsync.model.SignedRelease.arch()}.tar.gz").apply { parentFile.mkdirs() }
        assertEquals(0, ProcessBuilder("tar", "-czf", tarball.path, "-C", bad.parentFile.path, "other").start().waitFor())
        val p = platform("linux")
        var quit = 0
        p.quit = { quit++ }
        val u = DesktopSelfUpdate(DesktopInstall(DesktopInstall.Kind.TarGz, File(folder, "bin/VPN Sync"), folder), p, System.getenv())
        val e = assertFailsWith<UpdateFailed> { u.install(tarball, "1.15.0", local.vpnsync.model.SignedRelease.sha256(tarball)) }
        assertEquals("The update couldn't be installed. VPN Sync is as it was.", e.message)
        assertEquals(listOf("vpn-sync-app"), apps.list()!!.toList())
        assertTrue(File(folder, "bin/VPN Sync").isFile)
        assertEquals(0, quit)
    }

    @Test fun aFileOfAnotherNameIsRefused() = runBlocking<Unit> {
        val u = install(DesktopInstall.Kind.TarGz, File(tmp, "vpn-sync-app"))
        val f = File(tmp, "evil.tar.gz").apply { writeText("x") }
        assertFailsWith<UpdateFailed> { u.install(f, "1.15.0", "00".repeat(32)) }
        assertFailsWith<UpdateFailed> { u.install(File(tmp, "VPN-Sync-1.15.0-linux-x64.tar.gz"), "1.15.0", "not a sha") }
    }
}
