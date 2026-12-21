package local.vpnsync.cloud

import java.net.URLDecoder
import java.time.Instant
import java.time.OffsetDateTime
import java.time.ZoneOffset
import java.time.format.DateTimeFormatter
import java.util.UUID
import kotlinx.coroutines.delay
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive

// What Tencent Cloud and Alibaba Cloud share (and Huawei Cloud): a key pair in place of a token, a request
// signed the provider's own way, and an answer told from a refusal. As vpn-sync's KEYED_SIGN_PY, KEYED_ANSWER_PY and
// keyed_call. The secret is only ever an HMAC key here: what goes out is the signature, in the Authorization header.

/**
 * A key pair as the apps keep it, one string "KEYID:SECRET" (the secret has no colon, so the first one splits it; the
 * shapes are vpn-sync's keyed_key_ok). Never printed: toString names the id alone.
 */
class APIKeyPair internal constructor(val id: String, val secret: String) {
    override fun toString(): String = "APIKeyPair($id)"

    /** "KEYID:SECRET" */
    val text: String get() = "$id:$secret"

    companion object {
        private val idShape = Regex("[A-Za-z0-9]{16,64}")
        private val secretShape = Regex("[A-Za-z0-9/+=_-]{20,100}")

        fun parse(text: String?): APIKeyPair? {
            val at = text?.indexOf(':') ?: return null
            if (at < 0) return null
            val id = text.substring(0, at)
            val secret = text.substring(at + 1)
            return if (idShape.matches(id) && secretShape.matches(secret)) APIKeyPair(id, secret) else null
        }
    }
}

/** A signed request: where it goes, what it carries (null: nothing) and its headers (not Host: the address gives that). */
class SignedRequest(val url: String, val body: ByteArray?, val headers: Map<String, String>)

object KeyedSign {
    private fun sha256(d: ByteArray): String = SigV4.sha256(d)
    private fun hmac(key: ByteArray, msg: String): ByteArray = SigV4.hmac(key, msg)
    private val dayFormat = DateTimeFormatter.ofPattern("yyyy-MM-dd").withZone(ZoneOffset.UTC)
    private val dateFormat = DateTimeFormatter.ofPattern("yyyy-MM-dd'T'HH:mm:ss'Z'").withZone(ZoneOffset.UTC)

    /**
     * Tencent's TC3-HMAC-SHA256: POST / with the JSON `body` as it is sent; signed are content-type and host, the day,
     * the service (the host's first word) and the body's SHA-256; the key is HMAC'd from "TC3" + secret through the day,
     * the service and "tc3_request". `region` may be empty (DescribeRegions needs none).
     */
    fun tencent(host: String, region: String, action: String, body: String, key: APIKeyPair, epoch: Long, version: String = "2020-03-24"): SignedRequest {
        val bytes = body.toByteArray()
        val day = dayFormat.format(Instant.ofEpochSecond(epoch))
        val type = "application/json; charset=utf-8"
        val service = host.substringBefore('.')
        val canonical = "POST\n/\n\ncontent-type:$type\nhost:$host\n\ncontent-type;host\n${sha256(bytes)}"
        val scope = "$day/$service/tc3_request"
        var k = hmac("TC3${key.secret}".toByteArray(), day)
        k = hmac(k, service); k = hmac(k, "tc3_request")
        val signature = SigV4.hex(hmac(k, "TC3-HMAC-SHA256\n$epoch\n$scope\n${sha256(canonical.toByteArray())}"))
        val headers = linkedMapOf("Authorization" to "TC3-HMAC-SHA256 Credential=${key.id}/$scope, SignedHeaders=content-type;host, Signature=$signature",
            "Content-Type" to type, "X-TC-Action" to action, "X-TC-Version" to version, "X-TC-Timestamp" to epoch.toString())
        if (region.isNotEmpty()) headers["X-TC-Region"] = region
        return SignedRequest("https://$host/", bytes, headers)
    }

    /**
     * Alibaba's ACS3-HMAC-SHA256 (V3): POST /?parameters with no body; signed are the sorted parameters, host and every
     * x-acs- header (action, version, date, a nonce, the body's SHA-256), with the secret as the HMAC key. Parameters
     * that aren't text (lists) go in as their JSON. No body and no Content-Type: only what is signed is sent.
     */
    fun alibaba(host: String, action: String, params: Map<String, Any?>, key: APIKeyPair, epoch: Long, nonce: String,
                version: String = "2020-06-01"): SignedRequest {
        val empty = sha256(ByteArray(0))
        val query = params.keys.sorted().joinToString("&") { "${encode(it)}=${encode(text(params[it]))}" }
        val signed = sortedMapOf("host" to host, "x-acs-action" to action, "x-acs-content-sha256" to empty,
            "x-acs-date" to dateFormat.format(Instant.ofEpochSecond(epoch)), "x-acs-signature-nonce" to nonce, "x-acs-version" to version)
        val names = signed.keys.joinToString(";")
        val canonical = "POST\n/\n$query\n${signed.entries.joinToString("") { "${it.key}:${it.value}\n" }}\n$names\n$empty"
        val signature = SigV4.hex(hmac(key.secret.toByteArray(), "ACS3-HMAC-SHA256\n" + sha256(canonical.toByteArray())))
        val headers = linkedMapOf("Authorization" to "ACS3-HMAC-SHA256 Credential=${key.id},SignedHeaders=$names,Signature=$signature")
        for ((k, v) in signed) if (k != "host") headers[k] = v
        return SignedRequest("https://$host/" + (if (query.isEmpty()) "" else "?$query"), null, headers)
    }

    /**
     * Huawei's SDK-HMAC-SHA256, for a request `method` to `path` (with its query, if any) at `host`; `body` is the compact
     * JSON text as it is sent (empty: none) and `project` the id of the region's project when the request is for one.
     * Signed are content-type (always application/json, a body or not), host, x-sdk-date and x-project-id; the path is
     * signed with a / at its end (the address sent has none added), and the secret itself is the HMAC key.
     */
    fun huawei(method: String, host: String, path: String, project: String?, body: String, key: APIKeyPair, epoch: Long): SignedRequest {
        val bytes = body.toByteArray()
        val uri = path.substringBefore('?').split("/").joinToString("/") { encode(it) }
        val pairs = (if ('?' in path) path.substringAfter('?') else "").split("&").filter { it.isNotEmpty() }.map {
            Pair(URLDecoder.decode(it.substringBefore('='), "UTF-8"), URLDecoder.decode(it.substringAfter('=', ""), "UTF-8"))
        }.sortedWith(compareBy({ it.first }, { it.second }))
        val query = pairs.joinToString("&") { "${encode(it.first)}=${encode(it.second)}" }
        val stamp = huaweiFormat.format(Instant.ofEpochSecond(epoch))
        val signed = sortedMapOf("content-type" to "application/json", "host" to host, "x-sdk-date" to stamp)
        if (project != null) signed["x-project-id"] = project
        val names = signed.keys.joinToString(";")
        val canonical = listOf(method, if (uri.endsWith("/")) uri else "$uri/", query, signed.entries.joinToString("") { "${it.key}:${it.value}\n" },
            names, sha256(bytes)).joinToString("\n")
        val signature = SigV4.hex(hmac(key.secret.toByteArray(), "SDK-HMAC-SHA256\n$stamp\n${sha256(canonical.toByteArray())}"))
        val headers = linkedMapOf("Authorization" to "SDK-HMAC-SHA256 Access=${key.id}, SignedHeaders=$names, Signature=$signature",
            "Content-Type" to "application/json", "X-Sdk-Date" to stamp)
        if (project != null) headers["X-Project-Id"] = project
        return SignedRequest("https://$host$uri" + (if (query.isEmpty()) "" else "?$query"), if (bytes.isEmpty()) null else bytes, headers)
    }

    private val huaweiFormat = DateTimeFormatter.ofPattern("yyyyMMdd'T'HHmmss'Z'").withZone(ZoneOffset.UTC)

    private fun text(v: Any?): String = when (v) {
        is String -> v
        is JsonPrimitive -> if (v.isString) v.content else v.toString()
        else -> jsonOf(v).toString()
    }

    /** Percent-encoded but for letters, digits and - . _ ~ (RFC 3986, as the provider's page says: a space is %20, * is %2A) */
    fun encode(s: String): String = buildString {
        for (b in s.toByteArray()) {
            val c = (b.toInt() and 0xff).toChar()
            if (c in 'a'..'z' || c in 'A'..'Z' || c in '0'..'9' || c in "-._~") append(c) else append("%%%02X".format(b))
        }
    }
}

/**
 * One keyed provider's API. `call` signs a request, sends it, and tells the answer from a refusal as vpn-sync's
 * keyed_call does; the same way as CloudHTTP, it asks again twice (after a wait) when the provider says it is busy.
 */
class KeyedHTTP(
    val provider: CloudProvider,
    val key: APIKeyPair,
    val transport: CloudTransport,
    /** Seconds to wait before asking again (twice: this, then twice this). The tests make it 0. */
    val retryWait: Double = 2.0,
    /** The time and the nonce of a request (the tests fix them). */
    val epoch: () -> Long = { Instant.now().epochSecond },
    val nonce: () -> String = { UUID.randomUUID().toString().replace("-", "") },
) {
    private val unreadable get() = CloudError.Unreadable(provider)

    /** Where its API is for that region (as vpn-sync's keyed_host). */
    fun host(region: String): String = when (provider) {
        CloudProvider.tencent -> "lighthouse.tencentcloudapi.com"
        CloudProvider.alibaba -> "swas.$region.aliyuncs.com"
        else -> throw unreadable
    }

    /** Huawei has a host for each of its services: ecs (servers), vpc (security groups), iam (projects), in the region's own. */
    fun huaweiHost(service: String, region: String): String {
        if (service != "ecs" && service != "vpc" && service != "iam") throw unreadable
        if (!CloudProvider.isKeyedRegion(region)) throw unreadable
        return "$service.$region.myhuaweicloud.com"
    }

    /**
     * The answer: for Tencent what is inside its "Response", for Alibaba the object. `region` is checked before it goes
     * into a host or a header (empty: none); so is the action's name.
     */
    suspend fun call(region: String, action: String, request: JsonObject = JsonObject(emptyMap())): JsonObject {
        if (region.isNotEmpty() && !CloudProvider.isKeyedRegion(region)) throw unreadable
        if (!actionShape.matches(action)) throw unreadable
        if (provider == CloudProvider.alibaba && region.isEmpty()) throw unreadable
        val host = host(region)
        return run("POST") {
            if (provider == CloudProvider.tencent) KeyedSign.tencent(host, region, action, request.toString(), key, epoch())
            else KeyedSign.alibaba(host, action, request.toMap(), key, epoch(), nonce())
        }
    }

    /**
     * Huawei: a request by its method (GET, POST, DELETE) and `path` (with its query) at the `service`'s host in the
     * region, with a JSON body or none; `project` is the id of the region's project, when the path is for one (32 hex,
     * checked, and sent as X-Project-Id too). Its answer is the object (an empty one for no body: a DELETE gives 204).
     */
    suspend fun huawei(service: String, region: String, method: String, path: String, request: JsonObject? = null, project: String? = null): JsonObject {
        if (provider != CloudProvider.huawei) throw unreadable
        if (method != "GET" && method != "POST" && method != "DELETE") throw unreadable
        if (!pathShape.matches(path) || path.length > 300) throw unreadable
        if (project != null && !projectShape.matches(project)) throw unreadable
        val host = huaweiHost(service, region)
        return run(method) { KeyedSign.huawei(method, host, path, project, request?.toString() ?: "", key, epoch()) }
    }

    private suspend fun run(method: String, sign: () -> SignedRequest): JsonObject {
        var tries = 0
        while (true) {
            val signed = sign()
            val headers = linkedMapOf("Accept" to "application/json")
            headers.putAll(signed.headers)
            val resp = transport.send(CloudRequest(method, signed.url, headers, signed.body, 30.0))
            val a = answer(resp)
            if (a.kind == Kind.ok) return a.body!!
            if ((a.kind == Kind.rate || a.kind == Kind.busy) && tries < 2) {
                tries++
                if (retryWait > 0) delay(((CloudHTTP.retryAfter(resp) ?: (retryWait * tries)) * 1000).toLong())
                continue
            }
            val what = listOf(a.code, a.msg).filter { it.isNotEmpty() }.joinToString(": ")
            throw when (a.kind) {
                Kind.refused -> CloudError.Refused(provider)
                Kind.denied -> CloudError.NotAllowed(provider, what)
                Kind.notfound -> CloudError.NotFound(provider, what)
                Kind.rate -> CloudError.RateLimited(provider)
                else -> CloudError.Api(provider, what.ifEmpty { "HTTP ${resp.status}" })
            }
        }
    }

    private enum class Kind { ok, refused, denied, notfound, rate, busy, error }
    private class Answer(val kind: Kind, val code: String = "", val msg: String = "", val body: JsonObject? = null)

    /** A line of what the provider said: printable characters only, 200 at most, and never the secret (nor anything of the key). */
    private fun clean(v: Any?): String {
        var t = (v as? String) ?: return ""
        for (s in listOf(key.secret, key.text)) if (s.isNotEmpty()) t = t.replace(s, "…")
        return t.filter { it.isWhitespace() || !Character.isISOControl(it) }.split(Regex("\\s+")).filter { it.isNotEmpty() }.joinToString(" ").take(200)
    }

    /** As KEYED_ANSWER_PY. Tencent: always 200, a failure is {"Response": {"Error": {"Code", "Message"}}}; Alibaba: the HTTP status, and {"Code", "Message"}. */
    private fun answer(resp: CloudResponse): Answer {
        val good = resp.status in 200..299
        val d = if (resp.body.isEmpty() && provider != CloudProvider.tencent) JsonObject(emptyMap()) else CloudHTTP.parseObject(resp.body)
        if (provider == CloudProvider.huawei) return huaweiAnswer(resp, d ?: if (good) throw unreadable else JsonObject(emptyMap()))
        if (d == null) return if (good) throw unreadable else Answer(Kind.error, "HTTP ${resp.status}")
        if (provider == CloudProvider.tencent) {
            val r = d["Response"].obj
            val e = r?.get("Error").obj
            val code = clean(e?.get("Code").str)
            val msg = clean(e?.get("Message").str)
            if (e == null) {
                if (good && r != null) return Answer(Kind.ok, body = r)
                if (good) throw unreadable
                return Answer(Kind.error, "HTTP ${resp.status}")
            }
            val kind = when {
                "UnauthorizedOperation" in code -> Kind.denied
                code.startsWith("AuthFailure") -> Kind.refused
                code.startsWith("ResourceNotFound") -> Kind.notfound
                code.startsWith("RequestLimitExceeded") -> Kind.rate
                code in busyCodes -> Kind.busy
                else -> Kind.error
            }
            return Answer(kind, code.ifEmpty { "HTTP ${resp.status}" }, msg)
        }
        val code = clean(d["Code"].str)
        val msg = clean(d["Message"].str)
        if (good && code.isEmpty()) return Answer(Kind.ok, body = d)
        val kind = when {
            code.startsWith("InvalidAccessKeyId") || code.startsWith("SignatureDoesNotMatch") || code.startsWith("IncompleteSignature") ||
                code.startsWith("InvalidAccessKeySecret") || code.startsWith("InactiveAccessKey") || code == "InvalidTimeStamp.Expired" -> Kind.refused
            code.startsWith("Forbidden.RAM") || code.startsWith("NoPermission") || code.startsWith("Forbidden.Unauthorized") ||
                code.startsWith("Forbidden.NotSupportRAM") || code == "Forbidden" -> Kind.denied
            code.endsWith(".NotFound") -> Kind.notfound
            code.startsWith("Throttling") || resp.status == 429 -> Kind.rate
            else -> Kind.error
        }
        return Answer(kind, code.ifEmpty { "HTTP ${resp.status}" }, msg)
    }

    /**
     * Huawei: the HTTP status, and {"error_code", "error_msg"}, {"error": {"code", "message"}} or {"code", "message"}
     * (for the code and message, whichever is there; any error_code or error object in a 2xx answer is an error too).
     */
    private fun huaweiAnswer(resp: CloudResponse, d: JsonObject): Answer {
        val good = resp.status in 200..299
        val e = d["error"].obj ?: JsonObject(emptyMap())
        val errorCode = d["error_code"].str
        val code = clean(errorCode ?: e["code"].str ?: d["code"].str)
        val msg = clean(d["error_msg"].str ?: e["message"].str ?: d["message"].str)
        if (good && errorCode.isNullOrEmpty() && e.isEmpty()) return Answer(Kind.ok, body = d)
        val kind = when {
            resp.status == 401 || code == "APIGW.0301" -> Kind.refused
            resp.status == 403 || code in setOf("APIGW.0302", "APIGW.0306", "CBC.0151") -> Kind.denied
            resp.status == 404 || code == "CBC.99003012" -> Kind.notfound
            resp.status == 429 || code in setOf("APIGW.0308", "HCSS.14290001") -> Kind.rate
            else -> Kind.error
        }
        return Answer(kind, code.ifEmpty { "HTTP ${resp.status}" }, msg)
    }

    companion object {
        private val pathShape = Regex("/[A-Za-z0-9/_.?=&-]+")
        private val projectShape = Regex("[0-9a-f]{32}")
        private val actionShape = Regex("[A-Za-z]{3,60}")
        private val busyCodes = setOf("UnsupportedOperation.LatestOperationUnfinished", "OperationDenied.InstanceOperationInProgress",
            "FailedOperation.FirewallBusy", "ResourceInUse")

        /** The string a JSON time is, as an instant; null when it isn't one. */
        fun time(v: Any?): Instant? {
            val t = (v as? kotlinx.serialization.json.JsonElement)?.str ?: return null
            return try { Instant.parse(t) } catch (_: Exception) { try { OffsetDateTime.parse(t).toInstant() } catch (_: Exception) { null } }
        }

        /** A source of a rule: an address, with its prefix length; letters, digits, colons and dots only (it is shown, and sent back). */
        private val cidrShape = Regex("[0-9A-Fa-f:.]{2,45}(/[0-9]{1,3})?")
        fun isCIDR(s: String): Boolean = cidrShape.matches(s)

        /** A JSON array of one id, as every provider's lists of instances take it. */
        fun one(id: String): JsonArray = JsonArray(listOf(JsonPrimitive(id)))
    }
}

// the firewall of a server of Tencent or Alibaba: its own, one per server, with the instance's id as its id

/**
 * The PortRules one rule of the provider's list makes: for each protocol it lets in (TCP, UDP; ALL and Alibaba's TCP+UDP
 * both) and each port of its list ("22,443" on Tencent), the ports as numbers. A rule open to 0.0.0.0/0 is open to
 * everyone, IPv4 and IPv6; any other source is kept as it is. Rules for ICMP and the like let no TCP or UDP in: none.
 * `ours`: one that VPN Sync added says so, for one protocol and one port or range. An id or a rule's own text goes into
 * `ids` (only of one that is ours: it is what close takes away).
 */
internal fun keyedPortRules(instance: String, protocol: String, ports: List<String>, cidr: String, ours: Boolean, id: String?,
                            unreadable: CloudError): List<PortRule> {
    val protos = when (protocol) { "TCP" -> listOf("tcp"); "UDP" -> listOf("udp"); "ALL", "TCP+UDP" -> listOf("tcp", "udp"); else -> return emptyList() }
    val from = cidr.ifEmpty { "0.0.0.0/0" }
    if (!KeyedHTTP.isCIDR(from)) throw unreadable
    val v4 = if (from == "0.0.0.0/0") listOf(from) else if (':' in from) emptyList() else listOf(from)
    val v6 = if (from == "0.0.0.0/0") listOf("::/0") else if (':' in from) listOf(from) else emptyList()
    val out = mutableListOf<PortRule>()
    for (proto in protos) {
        for (port in ports) {
            val (a, b) = CloudJSON.span(port.replace("/", "-").trim { it == ' ' || it == '\t' }) ?: throw unreadable
            out.add(PortRule(fromPort = a, toPort = b, protocol = proto, cidrs = v4, ipv6Cidrs = v6, firewall = instance, ours = ours,
                ids = if (ours && id != null) listOf(id) else null))
        }
    }
    return out
}

/**
 * What a rule to open lets in, as the provider's own sources: the rule's, each checked; none at all is everyone
 * (0.0.0.0/0), and 0.0.0.0/0 says IPv6's all as well, so no ::/0 beside it.
 */
internal fun keyedSources(rule: PortRule, unreadable: CloudError): List<String> {
    var from = (rule.cidrs ?: emptyList()) + (rule.ipv6Cidrs ?: emptyList())
    if (from.isEmpty()) from = listOf("0.0.0.0/0")
    if ("0.0.0.0/0" in from) from = from.filter { it != "::/0" && it != "::0/0" }
    if (!from.all { KeyedHTTP.isCIDR(it) }) throw unreadable
    return from.distinct()
}

/** The protocol and the port of a rule to open or close, in the providers' words ("UDP", 51820 or "8000-8100"); a rule for anything but TCP and UDP isn't one. */
internal fun keyedProtocol(rule: PortRule, unreadable: CloudError): String {
    if (rule.protocol != "tcp" && rule.protocol != "udp") throw unreadable
    if (rule.fromPort < 1 || rule.fromPort > rule.toPort || rule.toPort > 65535) throw unreadable
    return rule.protocol.uppercase()
}
