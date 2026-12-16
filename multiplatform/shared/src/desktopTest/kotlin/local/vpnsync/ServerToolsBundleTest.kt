package local.vpnsync

import java.io.ByteArrayInputStream
import java.io.File
import java.util.zip.GZIPInputStream
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertTrue
import kotlinx.coroutines.runBlocking
import local.vpnsync.model.ServerTools
import local.vpnsync.store.ServerToolsBundle

/** The server tools the app uploads are the repo's server/ folder, packed by the build into the app's resources. */
class ServerToolsBundleTest {
    private val repo = generateSequence(File("").absoluteFile) { it.parentFile }.first { File(it, "shared/Localizable.xcstrings").exists() }
    private val bytes = runBlocking { ServerToolsBundle.load() }

    /** name → (mode, content) of the files of a ustar archive. */
    private fun untar(tar: ByteArray): Map<String, Pair<Int, ByteArray>> {
        val out = linkedMapOf<String, Pair<Int, ByteArray>>()
        var at = 0
        while (at + 512 <= tar.size && tar[at].toInt() != 0) {
            fun field(from: Int, len: Int) = String(tar, at + from, len, Charsets.US_ASCII).trim { it == '\u0000' || it == ' ' }
            val name = field(0, 100)
            val mode = field(100, 8).toInt(8)
            val size = field(124, 12).toInt(8)
            val type = tar[at + 156].toInt().toChar()
            at += 512
            if (type == '0' || type == '\u0000') out[name] = Pair(mode, tar.copyOfRange(at, at + size))
            at += (size + 511) / 512 * 512
        }
        return out
    }

    private val files get() = untar(GZIPInputStream(ByteArrayInputStream(bytes)).readBytes())

    @Test fun itHasEveryFileOfTheServerFolderAsItIs() {
        val server = File(repo, "server")
        val want = server.walkTopDown().filter { it.isFile && it.name != ".DS_Store" }.associate { it.relativeTo(server).path to it.readBytes() }
        assertTrue(want.keys.containsAll(listOf("install.sh", "bin/vpn-status", "lib/common.sh", "lib/VERSION", "addons/swap.sh", "systemd/vpn-usage.timer")))
        assertEquals(want.keys.sorted(), files.keys.sorted())
        for ((name, content) in want) assertTrue(content.contentEquals(files.getValue(name).second), "$name differs")
    }

    @Test fun programsAre755AndTheRest644() {
        for ((name, f) in files) {
            val program = name == "install.sh" || name.startsWith("bin/") || name.endsWith(".exp") || name.startsWith("addons/")
            assertEquals(if (program) 493 else 420, f.first and 511, "$name: ${f.first.toString(8)}")        // 0755 and 0644
        }
    }

    /** The tools it carries are the version this app says it belongs to. */
    @Test fun itIsThisAppsVersionOfTheTools() {
        assertEquals(ServerTools.version, String(files.getValue("lib/VERSION").second).trim())
    }

    /** The same bytes on every build: the gzip header has no date and no name, and the tar none. */
    @Test fun itHasNoDatesOrOwners() {
        assertEquals(listOf(0, 0, 0, 0, 0), bytes.slice(3..7).map { it.toInt() }, "gzip flags and date")
        val tar = GZIPInputStream(ByteArrayInputStream(bytes)).readBytes()
        assertEquals(listOf("0000000", "0000000"), listOf(String(tar, 108, 7), String(tar, 116, 7)), "owner and group")
        assertTrue(String(tar, 136, 11).toLong(8) < 86_400 * 2, "date")
    }
}
