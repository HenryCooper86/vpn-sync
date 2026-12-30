package local.vpnsync.tv

import java.io.ByteArrayOutputStream
import java.io.IOException
import java.io.InputStream
import java.io.OutputStream
import java.net.InetAddress
import java.net.InetSocketAddress
import java.net.ServerSocket
import java.net.Socket
import java.net.SocketTimeoutException
import kotlin.concurrent.thread
import local.vpnsync.link.LinkType
import local.vpnsync.link.ProfileCheck
import local.vpnsync.link.TypedProfile
import local.vpnsync.model.BackupSeal

/**
 * The TV's side of a hand-over (docs/tv-app.md): listens on the home network while its code is on the screen, takes one
 * profile, or servers, sealed with it, and closes. One connection at a time; [taken] says whether it is kept (its answer goes
 * back to the sender) and [ended] that nothing more is taken with this code.
 */
class TvReceiver(
    private val host: InetAddress,
    val code: String = TvCode.make(),
    private val taken: (TvHandOver) -> String,
    private val ended: (End) -> Unit,
    /** The kinds of VPN this TV can connect with: a profile of another is refused. */
    private val types: Set<LinkType> = setOf(LinkType.WireGuard),
) {
    enum class End { Taken, TooManyTries, Failed }

    private var server: ServerSocket? = null
    @Volatile private var closed = false
    private var wrong = 0

    /** Starts to listen: where. Throws an IOException when the network doesn't let it. */
    fun start(): TvAddress {
        // (the usual port, else any that's free: the code on the screen says which)
        val s = try { bound(TvAddress.PORT) } catch (_: IOException) { bound(0) }
        server = s
        thread(name = "tv-receiver", isDaemon = true) { listen(s) }
        return TvAddress(host.hostAddress!!, s.localPort, code)
    }

    private fun bound(port: Int): ServerSocket {
        val s = ServerSocket()
        try { s.reuseAddress = true; s.bind(InetSocketAddress(host, port), 4) } catch (e: IOException) { s.close(); throw e }
        return s
    }

    fun close() {
        closed = true
        try { server?.close() } catch (_: IOException) {}
    }

    private fun listen(s: ServerSocket) {
        var end: End? = null
        try {
            while (!closed && end == null) s.accept().use { end = try { serve(it) } catch (_: IOException) { null } }
        } catch (_: IOException) {
            if (!closed) end = End.Failed
        }
        val byUs = closed
        close()
        if (!byUs) end?.let(ended)
    }

    /** One request; why listening is over, or null to go on. */
    private fun serve(c: Socket): End? {
        val body = when (val r = Http.read(c, MAX) { it == "POST $PATH" }) {
            is Http.Read.Body -> r.bytes
            is Http.Read.No -> { Http.answer(c.getOutputStream(), r.status, ByteArray(0)); return null }
        }
        val p = try { TvSeal.open(body, code) } catch (e: BackupSeal.Failure) {
            Http.answer(c.getOutputStream(), 403, ByteArray(0))
            return if (e == BackupSeal.Failure.WrongPassphrase && ++wrong >= TRIES) End.TooManyTries else null
        } catch (_: IllegalArgumentException) { null }
        // (someone with the code sent it: the answer is for them. A code closed meanwhile takes nothing)
        if (closed) return null
        val answer = when {
            p == null -> NOT_A_PROFILE
            p is TvProfile -> refusal(p.conf) ?: taken(p)
            else -> taken(p)
        }
        try { Http.answer(c.getOutputStream(), 200, TvSeal.reply(body, answer, code)) } catch (e: IOException) { if (answer != OK) throw e }
        return if (answer == OK) End.Taken else null
    }

    /**
     * Why this TV doesn't take [conf], or null. Looked at before anything of it is kept. Its type is told from the text
     * itself, so a sender says nothing about it.
     */
    private fun refusal(conf: String): String? {
        val type = ProfileCheck.typeOf(conf) ?: return NOT_A_PROFILE
        // (the answers a sender from before there were types knows)
        if (type !in types) return if (type == LinkType.AmneziaWG) WireGuardConf.Problem.Disguised.name else NOT_A_PROFILE
        return ProfileCheck.problemFromOutside(TypedProfile(type, conf))?.name
    }

    companion object {
        const val PATH = "/vpnsync-tv"
        const val OK = "ok"
        /** What [taken] says when the TV couldn't keep it. */
        const val NOT_KEPT = "NotKept"
        /** Neither a profile nor servers; what 1.20 says to servers. */
        const val NOT_A_PROFILE = "NotAProfile"
        const val TRIES = 10
        const val MAX = 256 * 1024
        /** How long a code is good for. */
        const val MINUTES = 10
    }
}

/** As much of HTTP as one sealed message needs, on both sides. */
internal object Http {
    sealed class Read {
        class Body(val bytes: ByteArray) : Read()
        class No(val status: Int) : Read()
    }
    private const val WITHIN_MS = 10_000L

    /** A message whose first line's method and path [wanted] takes, at most [max] bytes, all of it within 10 seconds. */
    fun read(c: Socket, max: Int, wanted: (String) -> Boolean): Read {
        val until = System.nanoTime() + WITHIN_MS * 1_000_000
        val i = c.getInputStream()
        val head = head(c, i, until) ?: return Read.No(400)
        val first = head[0].split(" ")
        if (first.size != 3 || !first[2].startsWith("HTTP/1.")) return Read.No(400)
        if (!wanted("${first[0]} ${first[1]}")) return Read.No(404)
        val n = length(head) ?: return Read.No(411)
        if (n > max) return Read.No(413)
        return Read.Body(body(c, i, n, until))
    }

    /** The answer to a request: its status and body. */
    fun readAnswer(c: Socket, max: Int, within: Long): Pair<Int, ByteArray> {
        val until = System.nanoTime() + within * 1_000_000
        val i = c.getInputStream()
        val head = head(c, i, until) ?: throw IOException("not an answer")
        val status = head[0].split(" ").getOrNull(1)?.toIntOrNull() ?: throw IOException("not an answer")
        val n = length(head) ?: 0
        if (n > max) throw IOException("too long an answer")
        return status to body(c, i, n, until)
    }

    fun answer(o: OutputStream, status: Int, body: ByteArray) {
        val word = mapOf(200 to "OK", 400 to "Bad Request", 403 to "Forbidden", 404 to "Not Found", 411 to "Length Required", 413 to "Content Too Large")[status]
        o.write("HTTP/1.1 $status $word\r\nContent-Type: application/octet-stream\r\nContent-Length: ${body.size}\r\nConnection: close\r\n\r\n".encodeToByteArray() + body)
        o.flush()
    }

    private fun length(head: List<String>): Int? =
        head.drop(1).firstOrNull { it.substringBefore(':').trim().equals("content-length", true) }?.substringAfter(':')?.trim()?.takeIf { it.matches(Regex("""\d{1,9}""")) }?.toInt()

    private fun head(c: Socket, i: InputStream, until: Long): List<String>? {
        val b = ByteArrayOutputStream()
        while (b.size() < 8192) {
            b.write(one(c, i, until) ?: return null)
            val t = b.toByteArray(); val n = t.size
            if (n >= 4 && t[n - 1] == 10.toByte() && t[n - 2] == 13.toByte() && t[n - 3] == 10.toByte() && t[n - 4] == 13.toByte())
                return t.decodeToString().trimEnd().split("\r\n").takeIf { it[0].isNotEmpty() }
        }
        return null
    }

    private fun one(c: Socket, i: InputStream, until: Long): Int? { left(c, until); return i.read().takeIf { it >= 0 } }

    private fun body(c: Socket, i: InputStream, n: Int, until: Long): ByteArray {
        val b = ByteArray(n)
        var at = 0
        while (at < n) { left(c, until); val r = i.read(b, at, n - at); if (r < 0) throw IOException("cut off"); at += r }
        return b
    }

    private fun left(c: Socket, until: Long) {
        val ms = (until - System.nanoTime()) / 1_000_000
        if (ms <= 0) throw SocketTimeoutException()
        c.soTimeout = ms.toInt().coerceAtLeast(1)
    }
}
