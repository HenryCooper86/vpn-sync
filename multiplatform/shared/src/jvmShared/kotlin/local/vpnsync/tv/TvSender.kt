package local.vpnsync.tv

import java.io.IOException
import java.net.InetSocketAddress
import java.net.Socket
import local.vpnsync.link.LinkType

/** Hands one device's profile, or servers, to a TV that shows its code (docs/tv-app.md). Blocks: on a background thread. */
object TvSender {
    enum class Result { Sent, NoTV, WrongCode, Disguised, NotTaken, TooOld, Unknown }

    fun send(
        to: TvAddress, p: TvHandOver, connectMs: Int = 6_000, answerMs: Long = 30_000,
        /** The type of the profile in [p]. A TV from before there were types refuses any but WireGuard as if it were broken. */
        type: LinkType = LinkType.WireGuard,
    ): Result {
        val m = TvSeal.seal(p, to.code)
        val (status, body) = try {
            Socket().use { s ->
                try { s.connect(InetSocketAddress(to.host, to.port), connectMs) } catch (_: IOException) { return Result.NoTV }
                s.getOutputStream().run {
                    write("POST ${TvReceiver.PATH} HTTP/1.1\r\nHost: ${to.at}\r\nContent-Type: application/octet-stream\r\nContent-Length: ${m.size}\r\nConnection: close\r\n\r\n".encodeToByteArray() + m)
                    flush()
                }
                Http.readAnswer(s, TvReceiver.MAX, answerMs)
            }
        } catch (_: IOException) { return Result.Unknown }          // (it may have it: the answer is what's missing)
        return when (status) {
            200 -> when (TvSeal.answer(body, m, to.code)) {
                null -> Result.Unknown
                TvReceiver.OK -> Result.Sent
                WireGuardConf.Problem.Disguised.name -> if (type == LinkType.WireGuard) Result.Disguised else Result.TooOld
                TvReceiver.NOT_A_PROFILE -> if (p is TvServerKeys || type != LinkType.WireGuard) Result.TooOld else Result.NotTaken
                else -> Result.NotTaken
            }
            403 -> Result.WrongCode
            else -> Result.NoTV
        }
    }
}
