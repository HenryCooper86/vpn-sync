package local.vpnsync.cloud

import java.net.URI
import java.net.URLDecoder
import kotlin.test.assertEquals
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive

/** A key pair that is nobody's: shaped as keyed_key_ok wants (the Tencent page's example key, for one). */
val tencentKey: APIKeyPair = APIKeyPair.parse("VPNSYNCTESTKEYID0000000001:TestSecretKey0000000000000000000001")!!
val alibabaKey: APIKeyPair = APIKeyPair.parse("TEST5tFakeKeyIdForTests01:aBcDeFgHiJkLmNoPqRsTuVwXyZ012345")!!

/**
 * A stand-in for the network of Tencent and Alibaba: answers from a table by the action's name (a path asked again gets
 * the next answer, the last one stays), and writes every request down. It counts what must never happen: the secret
 * anywhere in a request (the Authorization header too), a request that isn't signed with this key's id, one that
 * has no answer in the table.
 */
class KeyedStub(table: Map<String, List<Pair<Int, String>>>, val key: APIKeyPair) : CloudTransport {
    class Req(val action: String, val host: String, val region: String?, val query: Map<String, String>, val rawQuery: String?,
              val headers: Map<String, String>, val body: String?, val method: String = "POST", val path: String = "/") {
        /** The request as a JSON object's canonical text: Tencent's body, Alibaba's parameters (a list or an object in its JSON). */
        val params: String get() = if (body != null) canon(body) else
            canon(JsonObject(query.mapValues { (_, v) -> if (v.startsWith("[") || v.startsWith("{")) Json.parseToJsonElement(v) else JsonPrimitive(v) }).toString())
    }

    private val table = table.toMutableMap()
    val reqs = mutableListOf<Req>()
    val lines: List<String> get() = reqs.map { "${it.region ?: "-"} ${it.action}" }
    var leaks = 0
    var unsigned = 0
    var unexpected = 0

    override suspend fun send(request: CloudRequest): CloudResponse {
        val url = URI(request.url)
        val h = request.headers
        val huawei = url.host.endsWith(".myhuaweicloud.com")
        // (Huawei's requests have no action: the table has "GET ecs /v1/PROJECT/cloudservers/ID", the service and the path)
        val action = h["X-TC-Action"] ?: h["x-acs-action"] ?: if (huawei) "${request.method} ${url.host.substringBefore('.')} ${url.rawPath}" else ""
        val raw = url.rawQuery
        val query = raw?.split("&")?.associate { p -> p.substringBefore("=").let { URLDecoder.decode(it, "UTF-8") } to URLDecoder.decode(p.substringAfter("="), "UTF-8") } ?: emptyMap()
        val body = request.body?.decodeToString()
        reqs.add(Req(action, url.host, if (huawei) url.host.split(".")[1] else h["X-TC-Region"], query, raw, h, body, request.method, url.rawPath))
        val secret = key.secret
        if (request.url.contains(secret) || (body ?: "").contains(secret) || h.any { (_, v) -> v.contains(secret) }) leaks++
        val auth = h["Authorization"] ?: ""
        if (!(auth.startsWith("TC3-HMAC-SHA256 Credential=${key.id}/") || auth.startsWith("ACS3-HMAC-SHA256 Credential=${key.id},") ||
                auth.startsWith("SDK-HMAC-SHA256 Access=${key.id}, "))) unsigned++
        if (url.scheme != "https" || (!huawei && request.method != "POST")) unsigned++
        if (huawei && h["Content-Type"] != "application/json") unsigned++
        var answer = Pair(404, "{}")
        val seq = table[action]
        if (seq != null && seq.isNotEmpty()) {
            answer = seq.first()
            if (seq.size > 1) table[action] = seq.drop(1)
        } else unexpected++
        return CloudResponse(answer.first, answer.second.toByteArray())
    }

    /** Nothing leaked, nothing unsigned, nothing unexpected. */
    fun clean(name: String) { assertEquals(listOf(0, 0, 0), listOf(leaks, unsigned, unexpected), "$name: leaks, unsigned, unexpected") }
}

/** Tencent's answers: what is inside "Response", or its error. */
fun tc(inside: Map<String, Any?> = emptyMap()): Pair<Int, String> = 200 to j(mapOf("Response" to (inside + ("RequestId" to "r-1"))))
fun tcError(code: String, msg: String = "something"): Pair<Int, String> = 200 to j(mapOf("Response" to mapOf("Error" to mapOf("Code" to code, "Message" to msg), "RequestId" to "r-1")))
