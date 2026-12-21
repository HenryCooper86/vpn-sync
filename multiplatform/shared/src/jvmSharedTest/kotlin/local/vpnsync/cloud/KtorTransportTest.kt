package local.vpnsync.cloud

import com.sun.net.httpserver.HttpServer
import java.net.InetSocketAddress
import kotlin.test.Test
import kotlinx.coroutines.runBlocking

/**
 * What the real transport (Ktor on OkHttp) puts on the wire, against a server of this machine's own (nothing leaves it):
 * Huawei signs the Content-Type it sends, a body or not, so it must go out exactly as signed.
 */
class KtorTransportTest {
    private class Seen(val method: String, val headers: Map<String, List<String>>, val body: String)

    private fun ask(request: (String) -> CloudRequest): Seen {
        var seen: Seen? = null
        val server = HttpServer.create(InetSocketAddress("127.0.0.1", 0), 0)
        server.createContext("/") { x ->
            seen = Seen(x.requestMethod, x.requestHeaders.entries.associate { it.key.lowercase() to it.value.toList() }, x.requestBody.readBytes().decodeToString())
            x.sendResponseHeaders(204, -1); x.close()
        }
        server.start()
        try {
            val r = runBlocking { KtorTransport().send(request("http://127.0.0.1:${server.address.port}/v1/x?a=b")) }
            check("answered", r.status, 204)
        } finally { server.stop(0) }
        return seen!!
    }

    @Test fun theContentTypeThatIsSignedIsTheOneSent() {
        val json = mapOf("Content-Type" to "application/json", "X-Sdk-Date" to "20191115T033655Z")
        val post = ask { CloudRequest("POST", it, json, """{"a":"é"}""".toByteArray(), 5.0) }
        check("POST with a body: its type, no charset added", post.headers["content-type"], listOf("application/json"))
        check("POST: the body as sent", post.body, """{"a":"é"}""")
        val get = ask { CloudRequest("GET", it, json, null, 5.0) }
        check("GET with no body: the type is sent all the same", get.headers["content-type"], listOf("application/json"))
        val del = ask { CloudRequest("DELETE", it, json, null, 5.0) }
        check("DELETE with no body: the same", listOf(del.method, del.headers["content-type"], del.body), listOf("DELETE", listOf("application/json"), ""))
        check("its other headers", get.headers["x-sdk-date"], listOf("20191115T033655Z"))
        val tc = ask { CloudRequest("POST", it, mapOf("Content-Type" to "application/json; charset=utf-8"), "{}".toByteArray(), 5.0) }
        check("Tencent's type as signed", tc.headers["content-type"], listOf("application/json; charset=utf-8"))
        val al = ask { CloudRequest("POST", it, mapOf("x-acs-action" to "ListInstances"), null, 5.0) }
        check("Alibaba: no body, and no type", listOf(al.headers["content-type"], al.body), listOf(null, ""))
    }
}
