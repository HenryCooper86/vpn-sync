package local.vpnsync.cloud

import java.net.URI
import java.time.Instant
import kotlin.test.assertEquals
import kotlinx.coroutines.runBlocking
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonObject

/**
 * A stand-in for the network: answers from a table by "METHOD /path?query" (the API's version left off), a path asked
 * again gets the next answer (the last one stays), and every request is written down.
 */
class Stub(table: Map<String, List<Pair<Int, String>>>, val token: String) : CloudTransport {
    data class Req(val method: String, val path: String, val auth: String?, val body: String?)

    private val table = table.toMutableMap()
    val reqs = mutableListOf<Req>()
    val lines: List<String> get() = reqs.map { "${it.method} ${it.path}" }

    override suspend fun send(request: CloudRequest): CloudResponse {
        val url = URI(request.url)
        val path = "/" + url.rawPath.split("/").filter { it.isNotEmpty() }.drop(1).joinToString("/") + (url.rawQuery?.let { "?$it" } ?: "")
        val auth = request.headers["Authorization"]
        val body = request.body?.let { canon(it.decodeToString()) }
        reqs.add(Req(request.method, path, auth, body))
        total++
        if (request.url.contains(token) || (body ?: "").contains(token) ||
            request.headers.any { (k, v) -> k != "Authorization" && v.contains(token) }) tokenLeaks++
        if (auth != "Bearer $token") wrongAuth++
        var answer = Pair(404, "{\"message\":\"no stub\"}")
        val key = "${request.method} $path"
        val seq = table[key]
        if (seq != null && seq.isNotEmpty()) {
            answer = seq.first()
            if (seq.size > 1) table[key] = seq.drop(1)
        } else unexpected++
        return CloudResponse(answer.first, answer.second.toByteArray())
    }

    companion object {
        /** across all stubs: requests with the token anywhere but in the Authorization header, with another Authorization header, or that no table had an answer for */
        var tokenLeaks = 0
        var wrongAuth = 0
        var unexpected = 0
        var total = 0
    }
}

/** JSON text in a fixed form (sorted keys), for comparing a body with what was expected. */
fun canon(text: String): String {
    fun sorted(e: JsonElement): JsonElement = when (e) {
        is JsonObject -> JsonObject(e.entries.sortedBy { it.key }.associate { it.key to sorted(it.value) })
        is JsonArray -> JsonArray(e.map { sorted(it) })
        else -> e
    }
    return try { sorted(Json.parseToJsonElement(text)).toString() } catch (e: Exception) { "?$text" }
}

/** JSON text of maps, lists, strings, numbers and nulls. */
fun j(x: Any?): String = jsonOf(x).toString()

val Null: Any = JsonNull

/** A suspending call from a test, as a Result. */
fun <T> go(f: suspend () -> T): Result<T> = runBlocking { runCatching { f() } }
fun <T> ok(r: Result<T>): T? = r.getOrNull()
fun err(r: Result<*>): CloudError? = r.exceptionOrNull() as? CloudError

val now: Instant = Instant.parse("2026-12-10T12:00:00Z")
val world = listOf("0.0.0.0/0", "::/0")

fun <T> check(name: String, actual: T, expected: T) = assertEquals(expected, actual, name)

/** What every provider does with an answer that is an error, a 429, or not as documented: asked with state(). */
fun errors(name: String, p: CloudProvider, token: String, getKey: String, good: String, error: (String) -> String, make: (Stub) -> CloudServer) {
    fun state(answers: List<Pair<Int, String>>): Pair<Result<CloudInstance>, Stub> {
        val s = Stub(mapOf(getKey to answers), token)
        val c = make(s)
        return Pair(go { c.state() }, s)
    }
    check("$name: 401 is refused", err(state(listOf(401 to error("bad token"))).first), CloudError.Refused(p))
    check("$name: 403 says why", err(state(listOf(403 to error("no write\nnow"))).first), CloudError.NotAllowed(p, "no write now"))
    check("$name: 404", err(state(listOf(404 to error("gone"))).first), CloudError.NotFound(p, "gone"))
    check("$name: 500 in its own format", err(state(listOf(500 to error("boom"))).first), CloudError.Api(p, "boom"))
    check("$name: 500 with no message", err(state(listOf(502 to "<html>")).first), CloudError.Api(p, "HTTP 502"))
    val (r, s) = state(listOf(429 to error("slow"), 200 to good))
    check("$name: 429 then 200 is retried", ok(r)?.state, "running"); check("$name: asked twice", s.reqs.size, 2)
    val (r3, s3) = state(listOf(429 to error("slow")))
    check("$name: 429 three times", err(r3), CloudError.RateLimited(p)); check("$name: asked three times", s3.reqs.size, 3)
    check("$name: an answer of another shape", err(state(listOf(200 to "[]")).first), CloudError.Unreadable(p))
    check("$name: and an object without it", err(state(listOf(200 to "{}")).first), CloudError.Unreadable(p))
    check("$name: the message is shown", CloudError.Api(p, "boom").errorDescription, "${p.label}: boom")
}
