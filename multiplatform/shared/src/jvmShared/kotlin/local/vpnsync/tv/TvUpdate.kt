package local.vpnsync.tv

import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import java.io.File
import kotlin.coroutines.CoroutineContext
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.launch
import local.vpnsync.cloud.CloudTransport
import local.vpnsync.cloud.Downloads
import local.vpnsync.cloud.HttpsDownloads
import local.vpnsync.cloud.KtorTransport
import local.vpnsync.model.SignedRelease
import local.vpnsync.model.VersionCheck
import local.vpnsync.platform.Prefs
import local.vpnsync.platform.SelfUpdate
import local.vpnsync.store.UpdateWork
import local.vpnsync.store.Updating
import local.vpnsync.store.askLatest

/**
 * The TV app's own updates (docs/updates.md), checked as the other apps' are: the same signed list, the same keys. When its
 * screen opens it asks GitHub for the newest version's number, once a day at most; nothing is downloaded before Update is
 * pressed. Everything here runs on [scope]'s thread.
 */
class TvUpdate(
    private val prefs: Prefs, private val way: SelfUpdate, cacheDir: File, private val mine: String, private val scope: CoroutineScope,
    transport: CloudTransport? = null, private val io: CoroutineContext = Dispatchers.IO, private val now: () -> Long = System::currentTimeMillis,
) {
    private val dir = File(cacheDir, "update")
    private val transport by lazy { transport ?: KtorTransport() }
    /** Only the tests, and a trial on an emulator, put others here. */
    internal var keys: List<String> = SignedRelease.trustedKeys
    internal var downloads: Downloads = HttpsDownloads()
    internal var newest: String? by mutableStateOf(prefs.string(SEEN))
    /** The work under way; first of all it deletes what an ended app left. */
    private var job: Job = scope.launch(io) { dir.deleteRecursively() }

    /** The newest version when it's newer than this one. */
    val version: String? get() = newest?.takeIf { VersionCheck.isNewer(it, mine) }
    var updating: Updating? by mutableStateOf(null); private set

    /** Why the last try stopped, or what to do before the first. */
    fun note(v: String): String? = (updating as? Updating.Stopped)?.takeIf { it.version == v }?.message ?: way.note(v)

    fun check() {
        val at = prefs.string(ASKED)?.toLongOrNull()
        if (mine.isEmpty() || at != null && now() - at in 0 until DAY_MS) return
        prefs.setString(ASKED, now().toString())
        scope.launch { askLatest(transport, io)?.let { prefs.setString(SEEN, it); newest = it } }
    }

    /**
     * Update, or Cancel while it's busy. Also while installing: Android's question can go away without an answer (Home, then the
     * app again), and nothing would ever come after it. An install that Android has begun it finishes all the same.
     */
    fun press() {
        val u = updating
        if (u?.busy == true) { job.cancel(); updating = null; return }
        val v = version ?: return
        val name = way.fileName(v) ?: return
        val before = job
        updating = Updating.Downloading(v, 0, null)
        lateinit var me: Job
        // (what a cancelled one still says is of no interest, and it deletes its files before the next one starts)
        val work = UpdateWork(way, dir, downloads, keys, mine, scope, io, { updating.takeIf { me.isActive } }, { if (me.isActive) updating = it })
        me = scope.launch(start = CoroutineStart.LAZY) { before.join(); work.update(v, name) }
        job = me
        me.start()
    }

    private companion object {
        const val ASKED = "newVersionAskedAt"
        const val SEEN = "newestVersionSeen"
        const val DAY_MS = 24 * 3_600_000L
    }
}
