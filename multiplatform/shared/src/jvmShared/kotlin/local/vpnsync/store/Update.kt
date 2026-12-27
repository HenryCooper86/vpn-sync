package local.vpnsync.store

// The Update button (docs/updates.md; the Mac's app/Update.swift does the same): the release's SHA256SUMS and its
// signature first, checked against the app's own keys; then this app's file, to the app's own cache folder, with
// progress and Cancel; its SHA-256 has to be the signed one; then the platform's installer takes it (SelfUpdate) and
// the app opens again. Nothing is downloaded until the button is pressed, and what was downloaded is deleted however it
// ends. The sample never downloads, and a locked app has no button (the lock covers the screen).

import java.io.ByteArrayOutputStream
import java.io.File
import java.io.IOException
import kotlin.coroutines.CoroutineContext
import kotlin.time.Duration.Companion.seconds
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.NonCancellable
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import local.vpnsync.cloud.Downloads
import local.vpnsync.cloud.TooLarge
import local.vpnsync.model.SignedRelease
import local.vpnsync.platform.SelfUpdate
import local.vpnsync.platform.UpdateFailed
import local.vpnsync.tr

/** Where the Update button's work is. */
sealed class Updating {
    abstract val version: String
    /** [done] bytes of [total] (null when the size wasn't said). */
    data class Downloading(override val version: String, val done: Long, val total: Long?) : Updating()
    data class Checking(override val version: String) : Updating()
    data class Installing(override val version: String) : Updating()
    /** It stopped, and [message] says why (a failure, not ready yet, allow installing apps). */
    data class Stopped(override val version: String, val message: String) : Updating()

    /** Downloading, checking or installing. */
    val busy: Boolean get() = this !is Stopped
}

/** How this copy replaces itself, or null (the sample, the Mac, a copy that can't). */
val Store.updateWay: SelfUpdate? get() = if (demo) null else platform.selfUpdate

/** The folder an update is downloaded to (deleted however it ends). */
internal val Store.updateDir: File get() = File(platform.cacheDir, "update")

/** What a killed app left, and a failure the Windows helper left for the app that opened again. */
internal fun Store.clearUpdate() {
    updateDir.deleteRecursively()
    val failed = File(platform.cacheDir, FAILED_FILE)
    if (failed.isFile) {
        val v = failed.readText().trim()
        failed.delete()
        if (v == newVersion) updating = Updating.Stopped(v, couldNotInstall())
    }
}

/** The file the Windows helper leaves when the .msi wasn't installed: the version, for the app that opens again. */
const val FAILED_FILE = "update-failed"

private fun couldNotInstall() = tr("The update couldn't be installed. VPN Sync is as it was.")

/** Starts the update to the newer version, when there is one, this copy can replace itself, and nothing else is going on. */
fun Store.startUpdate() {
    val v = newVersion ?: return
    val way = updateWay ?: return
    if (locked || ended || updating?.busy == true) return
    val name = way.fileName(v) ?: return
    updating = Updating.Downloading(v, 0, null)
    val work = UpdateWork(way, updateDir, downloads, updateKeys, appVersion(), scope, io, { updating }, { updating = it }) {
        // a server being set up is let finish first: the app closes when it's installed
        while (setups.values.any { it.active }) delay(1.seconds)
    }
    updateJob = scope.launch { work.update(v, name) }
}

/** Stops a download or its check, and deletes what was downloaded. Once the installer has it, it goes on. */
fun Store.cancelUpdate() {
    val u = updating ?: return
    if (u !is Updating.Downloading && u !is Updating.Checking) return
    updateJob?.cancel()
    updateJob = null
    updating = null
}

private sealed class Fetched {
    class Ready(val file: File, val sha256: String) : Fetched()
    class Stop(val message: String) : Fetched()
}

/**
 * The work itself, for the app's store and for the TV app (tv/TvUpdate.kt), so there is one way an update is checked:
 * signed by one of [keys], newer than [mine], and the file is the signed one. [say] is told where it is; [settled] waits
 * for what the install mustn't cut off.
 */
internal class UpdateWork(
    private val way: SelfUpdate, private val dir: File, private val downloads: Downloads, private val keys: List<String>, private val mine: String,
    private val scope: CoroutineScope, private val io: CoroutineContext, private val now: () -> Updating?, private val say: (Updating?) -> Unit,
    private val settled: suspend () -> Unit = {},
) {
    suspend fun update(v: String, name: String) {
        try {
            way.ready()?.let { say(Updating.Stopped(v, it)); return }
            val outcome = fetchAndCheck(v, name)
            val (file, sha) = when (outcome) {
                is Fetched.Ready -> outcome.file to outcome.sha256
                is Fetched.Stop -> { say(Updating.Stopped(v, outcome.message)); return }
            }
            settled()
            say(Updating.Installing(v))
            val installed = try { way.install(file, v, sha) } catch (e: CancellationException) { throw e } catch (e: UpdateFailed) {
                say(Updating.Stopped(v, e.message ?: couldNotInstall())); return
            } catch (_: Exception) {
                say(Updating.Stopped(v, couldNotInstall())); return
            }
            // (installed: the app is being ended and opens again; not: the person said no to the system's question)
            if (!installed) say(null)
        } finally {
            withContext(NonCancellable + io) { dir.deleteRecursively() }
        }
    }

    private suspend fun fetchAndCheck(v: String, name: String): Fetched {
        val failed = Fetched.Stop(tr("The download failed. Check the connection and try again."))
        val notReady = Fetched.Stop(tr("The update to %@ isn't ready yet. Try again in a while.", v))
        val notTheRelease = Fetched.Stop(tr("The download isn't the signed release, so it wasn't installed."))

        // the signed list and its signature: small, in memory
        suspend fun small(file: String, max: Int): Pair<Int, ByteArray>? {
            val url = SignedRelease.url(v, file) ?: return null
            val out = ByteArrayOutputStream()
            return try {
                val status = withContext(io) { downloads.get(url, out, max.toLong()) }
                status to out.toByteArray()
            } catch (e: CancellationException) { throw e } catch (_: TooLarge) { -1 to ByteArray(0) } catch (_: IOException) { null }
        }
        val (sumsStatus, sums) = small("SHA256SUMS", SignedRelease.maxSums) ?: return failed
        if (sumsStatus == 404) return notReady
        val (sigStatus, sig) = small("SHA256SUMS.sig", SignedRelease.maxSig) ?: return failed
        if (sigStatus == 404) return notReady
        if (sumsStatus == -1 || sigStatus == -1) return Fetched.Stop(tr("This update isn't signed by VPN Sync, so it wasn't installed."))
        if (sumsStatus != 200 || sigStatus != 200) return failed
        val sha = when (val c = SignedRelease.check(sums, sig, v, mine, name, keys)) {
            is SignedRelease.Checked.Good -> c.sha256
            is SignedRelease.Checked.Bad -> return Fetched.Stop(when (c.why) {
                SignedRelease.Refused.Unsigned -> tr("This update isn't signed by VPN Sync, so it wasn't installed.")
                SignedRelease.Refused.NotListed, SignedRelease.Refused.NotNewer -> couldNotInstall()
            })
        }

        // the app's own file, as it comes
        val url = SignedRelease.url(v, name) ?: return failed
        val file = File(dir, name)
        val status = try {
            withContext(io) {
                dir.deleteRecursively()
                dir.mkdirs()            // (in the app's own cache, which only this user can read)
                var shown = -1L
                file.outputStream().buffered().use { out ->
                    downloads.get(url, out, SignedRelease.maxDownload) { done, total ->
                        // (a step the bar shows: each percent, or each megabyte when the size isn't known)
                        val step = if (total != null && total > 0) done * 100 / total else done / (1024 * 1024)
                        if (step != shown) {
                            shown = step
                            scope.launch { if (now() is Updating.Downloading) say(Updating.Downloading(v, done, total)) }
                        }
                    }
                }
            }
        } catch (e: CancellationException) { throw e } catch (_: TooLarge) { return notTheRelease } catch (_: IOException) { return failed }
        if (status == 404) return notReady
        if (status != 200) return failed

        say(Updating.Checking(v))
        val got = try { withContext(io) { SignedRelease.sha256(file) } } catch (e: CancellationException) { throw e } catch (_: IOException) { return failed }
        if (got != sha) return notTheRelease
        return Fetched.Ready(file, sha)
    }
}
