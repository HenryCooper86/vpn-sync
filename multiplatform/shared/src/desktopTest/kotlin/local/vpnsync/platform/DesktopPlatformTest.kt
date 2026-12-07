package local.vpnsync.platform

import java.io.File
import java.nio.file.FileSystems
import java.nio.file.Files
import java.nio.file.attribute.PosixFilePermissions
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertNull

class DesktopPlatformTest {
    private val home = File("/home/me")

    @Test fun folders() {
        assertEquals(File("/home/me/.local/share/vpn-sync-app"), DesktopDirs.data("linux", emptyMap(), home))
        assertEquals(File("/x/data/vpn-sync-app"), DesktopDirs.data("linux", mapOf("XDG_DATA_HOME" to "/x/data"), home))
        assertEquals(File("/home/me/.local/share/vpn-sync-app"), DesktopDirs.data("linux", mapOf("XDG_DATA_HOME" to "relative"), home))
        assertEquals(File("/home/me/.cache/vpn-sync-app"), DesktopDirs.cache("linux", emptyMap(), home))
        assertEquals(File("/x/cache/vpn-sync-app"), DesktopDirs.cache("linux", mapOf("XDG_CACHE_HOME" to "/x/cache"), home))
        assertEquals(File("C:\\Users\\me\\AppData\\Roaming", "VPN Sync"), DesktopDirs.data("windows", mapOf("APPDATA" to "C:\\Users\\me\\AppData\\Roaming"), home))
        assertEquals(File(File("C:\\L", "VPN Sync"), "Cache"), DesktopDirs.cache("windows", mapOf("LOCALAPPDATA" to "C:\\L"), home))
        assertEquals(File("/home/me/Library/Application Support/VPN Sync App"), DesktopDirs.data("macos", emptyMap(), home))
        assertEquals("windows", DesktopDirs.os("Windows 11"))
        assertEquals("linux", DesktopDirs.os("Linux"))
        assertEquals("macos", DesktopDirs.os("Mac OS X"))
    }

    @Test fun foldersOnlyForThisUser() {
        if ("posix" !in FileSystems.getDefault().supportedFileAttributeViews()) return
        val tmp = Files.createTempDirectory("vpnsync-home").toFile()
        val p = DesktopPlatform("linux", mapOf("XDG_DATA_HOME" to File(tmp, "data").path, "XDG_CACHE_HOME" to File(tmp, "cache").path), tmp) { null }
        assertEquals(File(tmp, "data/vpn-sync-app"), p.dataDir)
        for (d in listOf(p.dataDir, p.cacheDir)) {
            assertEquals("rwx------", PosixFilePermissions.toString(Files.getPosixFilePermissions(d.toPath())))
        }
        p.prefs.setString("a", "b")
        assertEquals("b", JsonFilePrefs(File(p.dataDir, "prefs.json")).string("a"))
    }

    @Test fun wifiNames() {
        assertEquals("Home 5G: up", DesktopNetwork.nmcli("no:Neighbour\nyes:Home 5G\\: up\nno:\n"))
        assertEquals("", DesktopNetwork.nmcli("no:Neighbour\n"))
        assertEquals("Café", DesktopNetwork.netsh("""
            There is 1 interface on the system:

                Name                   : Wi-Fi
                State                  : connected
                SSID                   : Café
                BSSID                  : aa:bb:cc:dd:ee:ff
        """.trimIndent()))
        assertEquals("", DesktopNetwork.netsh("The Wireless AutoConfig Service (wlansvc) is not running."))
        assertEquals("en0", DesktopNetwork.wifiDevice("Hardware Port: Ethernet\nDevice: en1\n\nHardware Port: Wi-Fi\nDevice: en0\nEthernet Address: x\n"))
        assertNull(DesktopNetwork.wifiDevice("Hardware Port: Ethernet\nDevice: en1\n"))
        assertEquals("Home", DesktopNetwork.networksetup("Current Wi-Fi Network: Home\n"))
        assertEquals("", DesktopNetwork.networksetup("You are not associated with an AirPort network.\n"))
    }
}
