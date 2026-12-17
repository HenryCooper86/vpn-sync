package local.vpnsync.cloud

import java.io.IOException
import java.io.OutputStream
import java.net.HttpURLConnection
import java.net.URI
import java.net.URL
import javax.net.ssl.HttpsURLConnection
import java.util.concurrent.atomic.AtomicBoolean
import kotlin.concurrent.thread
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CompletableDeferred

/** More came than the caller would take: what was written so far isn't the file. */
class TooLarge : IOException("too large")

/**
 * Downloads a file as it comes, for the Update button (docs/updates.md). The tests give their own; the app's is
 * [HttpsDownloads].
 */
interface Downloads {
    /**
     * GETs [url] and writes its body to [out] as it comes, when the answer is 200; more than [max] bytes throws
     * [TooLarge]. [progress] gets the bytes so far and the whole size when it was said. Gives the HTTP status; throws
     * an IOException when the network fails.
     */
    suspend fun get(url: String, out: OutputStream, max: Long, progress: (done: Long, total: Long?) -> Unit = { _, _ -> }): Int
}

/**
 * Over HTTPS only, redirects too (GitHub sends a release's files from another host), with no header but a plain
 * User-Agent. A cancel returns at once: the read goes on a thread of its own, which writes nothing more after it.
 */
class HttpsDownloads : Downloads {
    private class Answer(val status: Int, val location: String?)

    override suspend fun get(url: String, out: OutputStream, max: Long, progress: (Long, Long?) -> Unit): Int {
        var at = url
        repeat(MAX_REDIRECTS + 1) {
            val c = open(at)
            val a = blocking(c) { stopped ->
                val s = c.responseCode
                if (s in REDIRECTS) Answer(s, c.getHeaderField("Location"))
                else { if (s == 200) read(c, out, max, progress, stopped); Answer(s, null) }
            }
            if (a.status !in REDIRECTS) return a.status
            at = next(at, a.location) ?: throw IOException("a redirect that isn't to HTTPS")
        }
        throw IOException("too many redirects")
    }

    /**
     * Runs [work] on a thread of its own and waits for it. A cancel doesn't wait: Java's HTTP streams hold a lock while
     * a read waits for the network, so even closing the connection would wait as long (up to the read's 30 seconds).
     * The thread is told to stop and ends by itself, and the connection is closed on another one.
     */
    private suspend fun <T> blocking(c: HttpURLConnection, work: (stopped: AtomicBoolean) -> T): T {
        val stopped = AtomicBoolean(false)
        val done = CompletableDeferred<T>()
        thread(isDaemon = true, name = "VPN Sync download") {
            try { done.complete(work(stopped)) } catch (t: Throwable) { done.completeExceptionally(t) } finally { runCatching { c.disconnect() } }
        }
        try {
            return done.await()
        } catch (e: CancellationException) {
            stopped.set(true)
            thread(isDaemon = true, name = "VPN Sync download closing") { runCatching { c.disconnect() } }
            throw e
        }
    }

    private fun open(url: String): HttpsURLConnection {
        val u = URL(https(url) ?: throw IOException("not HTTPS"))
        val c = u.openConnection() as? HttpsURLConnection ?: throw IOException("not HTTPS")
        c.instanceFollowRedirects = false
        c.connectTimeout = 15_000
        c.readTimeout = 30_000
        c.useCaches = false
        c.setRequestProperty("User-Agent", "VPN Sync")
        c.setRequestProperty("Accept-Encoding", "identity")
        return c
    }

    private fun read(c: HttpURLConnection, out: OutputStream, max: Long, progress: (Long, Long?) -> Unit, stopped: AtomicBoolean) {
        val total = c.contentLengthLong.takeIf { it >= 0 }
        if (total != null && total > max) throw TooLarge()
        var done = 0L
        c.inputStream.use { input ->
            val buf = ByteArray(64 * 1024)
            while (true) {
                val n = input.read(buf)
                if (n < 0) break
                if (stopped.get()) throw IOException("cancelled")
                done += n
                if (done > max) throw TooLarge()
                out.write(buf, 0, n)
                progress(done, total)
            }
        }
    }

    companion object {
        const val MAX_REDIRECTS = 5
        private val REDIRECTS = setOf(301, 302, 303, 307, 308)

        /** [url] when it is an https: address with a host, else null. */
        fun https(url: String): String? {
            val u = try { URI(url) } catch (_: Exception) { return null }
            return url.takeIf { u.scheme?.lowercase() == "https" && !u.host.isNullOrEmpty() && u.rawUserInfo == null }
        }

        /** Where a redirect from [from] to [location] goes: only to another HTTPS address. */
        fun next(from: String, location: String?): String? {
            if (location.isNullOrEmpty()) return null
            val to = try { URI(from).resolve(URI(location)).toString() } catch (_: Exception) { return null }
            return https(to)
        }
    }
}
