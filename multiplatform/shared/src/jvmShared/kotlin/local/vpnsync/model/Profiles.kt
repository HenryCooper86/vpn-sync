package local.vpnsync.model

import java.io.File
import java.nio.file.Files
import java.nio.file.attribute.PosixFilePermissions

// A device's profile files, fetched from its server (vpn-export-profiles --device NAME, a plain
// tar) into a private temporary folder, ready to share or show as a QR code.
//
// Only the part that needs no connection is here: the app runs the command itself (or, in the demo, takes
// DemoData.profiles and DemoAnswers.profiles) and hands the files to `save`.

object Profiles {
    /** The command that prints one device's files, as a tar. */
    fun command(device: String): String = "/usr/local/sbin/vpn-export-profiles --device ${shellQuoted(device)}"

    /** Where downloads are kept. */
    val directory: File get() = File(System.getProperty("java.io.tmpdir"), "profiles")

    /** The demo's files: the WireGuard and OpenVPN ones, and an AmneziaWG one on the first server. */
    fun demoFiles(device: String, server: String): List<Pair<String, ByteArray>> =
        (DemoData.profiles(device, server) + DemoAnswers.profiles(device, server)).map { Pair(it.file, it.text.toByteArray(Charsets.UTF_8)) }

    /** Writes one device's files (as read from the tar). Old downloads are removed first. */
    fun save(files: List<Pair<String, ByteArray>>, dir: File = directory): List<ProfileFile> {
        dir.deleteRecursively()
        dir.mkdirs()
        ownerOnly(dir, "rwx------")
        val out = mutableListOf<ProfileFile>()
        for ((path, data) in files) {
            if (path.endsWith("/") || path.endsWith(".png")) continue
            val (addon, file) = ProfileFile.place(path)
            if (file.isEmpty()) continue
            val url = File(dir, file)
            // (and, whatever the name, only ever a file directly in this folder)
            if (url.canonicalFile.parentFile != dir.canonicalFile) continue
            url.writeBytes(data)
            ownerOnly(url, "rw-------")
            val text = if (addon != null) data.decodeToString() else ""
            out.add(ProfileFile(url, addon, stronger = ServerDisguise.isStronger(text), old = ServerDisguise.isOld(text)))
        }
        return ProfileFile.sorted(out)
    }

    /** Deletes downloaded profiles (they hold private keys). */
    fun clear(dir: File = directory) {
        dir.deleteRecursively()
    }

    private fun ownerOnly(f: File, mode: String) {
        try { Files.setPosixFilePermissions(f.toPath(), PosixFilePermissions.fromString(mode)) } catch (e: Exception) {}   // (not on Windows)
    }
}
