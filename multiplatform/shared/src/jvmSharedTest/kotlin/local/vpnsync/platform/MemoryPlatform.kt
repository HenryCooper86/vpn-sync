package local.vpnsync.platform

import java.io.File
import java.nio.file.Files

/** A platform for the tests: everything in memory or in a temporary folder; what the app asked for is recorded. */
class MemoryPlatform(var network: String = "Wi-Fi", override val os: String = "test") : Platform {
    override var tv = false
    override val prefs = MemoryPrefs()
    override val secrets = MemorySecrets()
    override val dataDir: File = Files.createTempDirectory("vpnsync-data").toFile()
    override val cacheDir: File = Files.createTempDirectory("vpnsync-cache").toFile()
    override val systemIsChinese = false
    val opened = mutableListOf<String>()
    val copied = mutableListOf<String>()
    val shared = mutableListOf<List<File>>()
    /** Where a share's copies would stay, when a test gives one. */
    override var sharedDir: File? = null
    var nextPick: PickedFile? = null
    var unlockAnswer = true
    override suspend fun networkName() = network
    override fun openUrl(url: String) { opened += url }
    override fun copy(text: String) { copied += text }
    override suspend fun share(files: List<File>, text: String?) { shared += files }
    override suspend fun saveAs(name: String, bytes: ByteArray) = true
    override suspend fun pickFile(extensions: List<String>) = nextPick
    override val canLock = true
    /** Set, the unlock prompt stays up until the test answers it. */
    var unlockPrompt: kotlinx.coroutines.CompletableDeferred<Boolean>? = null
    var unlockAsked = 0
    override suspend fun unlock(reason: String): Boolean { unlockAsked += 1; return unlockPrompt?.await() ?: unlockAnswer }
    /** How the Update button installs here; none unless the test gives one. */
    var update: SelfUpdate? = null
    override val selfUpdate: SelfUpdate? get() = update
}
