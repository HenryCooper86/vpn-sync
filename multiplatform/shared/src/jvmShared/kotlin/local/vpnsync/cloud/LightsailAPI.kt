package local.vpnsync.cloud

import java.security.MessageDigest
import java.time.Instant
import java.time.ZoneOffset
import java.time.format.DateTimeFormatter
import javax.crypto.Mac
import javax.crypto.spec.SecretKeySpec
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonObject
import local.vpnsync.model.DataAllowance
import local.vpnsync.model.ServerPort
import local.vpnsync.tr

// AWS Signature Version 4 and the Lightsail calls VPN Sync uses: GetInstance (state and IP), StopInstance,
// StartInstance, and GetInstancePortStates / OpenInstancePublicPorts / CloseInstancePublicPorts (the firewall: a
// stopped server's VPN ports are closed). LightsailServer is Lightsail as CloudServer (CloudAPI.kt) has every
// provider. (AWSKey is in AWSKey.kt.)

object SigV4 {
    fun hex(d: ByteArray): String = d.joinToString("") { "%02x".format(it) }
    fun sha256(d: ByteArray): String = hex(MessageDigest.getInstance("SHA-256").digest(d))
    fun hmac(key: ByteArray, msg: String): ByteArray {
        val mac = Mac.getInstance("HmacSHA256")
        mac.init(SecretKeySpec(key, "HmacSHA256"))
        return mac.doFinal(msg.toByteArray())
    }

    /**
     * The Authorization header for a request. `headers` are the headers to sign (names are lower-cased here; include
     * host and x-amz-date). `date` is yyyyMMdd'T'HHmmss'Z'.
     */
    fun authorization(method: String, path: String, query: String, headers: Map<String, String>,
                      body: ByteArray, region: String, service: String, date: String, key: AWSKey): String {
        val h = headers.entries.associate { it.key.lowercase() to it.value.trim { c -> c == ' ' || c == '\t' } }
        val names = h.keys.sorted()
        val signed = names.joinToString(";")
        val canonical = listOf(method, path, query, names.joinToString("") { "$it:${h[it]}\n" }, signed, sha256(body)).joinToString("\n")
        val day = date.take(8)
        val scope = "$day/$region/$service/aws4_request"
        val toSign = listOf("AWS4-HMAC-SHA256", date, scope, sha256(canonical.toByteArray())).joinToString("\n")
        var k = hmac("AWS4${key.secret}".toByteArray(), day)
        k = hmac(k, region); k = hmac(k, service); k = hmac(k, "aws4_request")
        val signature = hex(hmac(k, toSign))
        return "AWS4-HMAC-SHA256 Credential=${key.keyID}/$scope, SignedHeaders=$signed, Signature=$signature"
    }

    private val dateFormat = DateTimeFormatter.ofPattern("yyyyMMdd'T'HHmmss'Z'").withZone(ZoneOffset.UTC)

    fun amzDate(d: Instant = Instant.now()): String = dateFormat.format(d)
}

sealed class LightsailError : Exception() {
    data class NotAllowed(val perm: String) : LightsailError()
    data class Api(val msg: String) : LightsailError()

    val errorDescription: String get() = when (this) {
        is NotAllowed -> tr("This AWS key isn't allowed to call lightsail:%@. Add it to the key's policy (VPN Sync on the Mac: Settings → Cloud).", perm)
        is Api -> "Lightsail: $msg"
    }
    override val message: String get() = errorDescription
}

object Lightsail {
    private suspend fun call(action: String, instance: String, region: String, key: AWSKey,
                             extra: Map<String, Any?> = emptyMap(), transport: CloudTransport = KtorTransport()): JsonObject {
        if (!CloudProvider.isValidRegion(region)) throw CloudError.Unreadable(CloudProvider.lightsail)
        val host = "lightsail.$region.amazonaws.com"
        val url = "https://$host/"
        val body = jsonOf(extra + ("instanceName" to instance)).toString().toByteArray()
        val date = SigV4.amzDate()
        val headers = linkedMapOf("content-type" to "application/x-amz-json-1.1", "host" to host, "x-amz-date" to date,
            "x-amz-target" to "Lightsail_20161128.$action")
        val sent = LinkedHashMap(headers).apply { remove("host") }
        sent["Authorization"] = SigV4.authorization("POST", "/", "", headers, body, region, "lightsail", date, key)
        val resp = transport.send(CloudRequest("POST", url, sent, body, 20.0))
        val parsed = CloudHTTP.parseObject(resp.body)
        if (resp.status >= 300) {
            val code = resp.status
            val json = parsed ?: JsonObject(emptyMap())
            val msg = (json["message"] ?: json["Message"]).str ?: "HTTP $code"
            if (msg.contains("not authorized") || (json["__type"].str ?: "").contains("AccessDenied")) {
                throw LightsailError.NotAllowed(action)
            }
            // (Amazon's message isn't written: it may name an account or an instance)
            throw LightsailError.Api(msg)
        }
        if (resp.body.isEmpty()) return JsonObject(emptyMap())
        return parsed ?: throw CloudError.Unreadable(CloudProvider.lightsail)
    }

    suspend fun instance(name: String, region: String, key: AWSKey, transport: CloudTransport = KtorTransport()): CloudInstance {
        val j = call("GetInstance", name, region, key, transport = transport)
        val i = j["instance"].obj ?: JsonObject(emptyMap())
        val state = i["state"].obj?.get("name").str ?: "unknown"
        return CloudInstance(state, i["publicIpAddress"].str, i["isStaticIp"].bool ?: false)
    }

    suspend fun stop(name: String, region: String, key: AWSKey, transport: CloudTransport = KtorTransport()) {
        call("StopInstance", name, region, key, transport = transport)
    }

    suspend fun start(name: String, region: String, key: AWSKey, transport: CloudTransport = KtorTransport()) {
        call("StartInstance", name, region, key, transport = transport)
    }

    // data allowance

    /** This month's data in and out against the plan's allowance (needs GetInstanceMetricData). */
    suspend fun allowance(name: String, region: String, key: AWSKey, now: Instant = Instant.now(),
                          transport: CloudTransport = KtorTransport()): DataAllowance? {
        val j = call("GetInstance", name, region, key, transport = transport)
        val net = j["instance"].obj?.get("networking").obj
        val gb = CloudJSON.num(net?.get("monthlyTransfer").obj?.get("gbPerMonthAllocated")) ?: 0.0
        if (!(gb > 0)) return null
        val start = DataAllowance.month(now).first
        suspend fun points(metric: String): List<Pair<Instant, Double>> {
            val startEpoch = start.epochSecond
            val endEpoch = maxOf(now.epochSecond, startEpoch + 1)
            val r = call("GetInstanceMetricData", name, region, key, mapOf(
                "metricName" to metric, "period" to 3600, "unit" to "Bytes", "statistics" to listOf("Sum"),
                "startTime" to startEpoch, "endTime" to endEpoch), transport)
            return (r["metricData"].objects ?: emptyList()).mapNotNull { p ->
                val t = CloudJSON.num(p["timestamp"]) ?: return@mapNotNull null
                val v = CloudJSON.num(p["sum"]) ?: return@mapNotNull null
                Pair(Instant.ofEpochMilli((t * 1000).toLong()), v)
            }
        }
        return DataAllowance.from(gb, points("NetworkIn"), points("NetworkOut"), now)
    }

    // firewall

    /** The open rules of the instance's public firewall. */
    suspend fun portRules(name: String, region: String, key: AWSKey, transport: CloudTransport = KtorTransport()): List<PortRule> {
        val j = call("GetInstancePortStates", name, region, key, transport = transport)
        // (an answer without the list isn't a firewall without rules)
        val states = j["portStates"].objects ?: throw CloudError.Unreadable(CloudProvider.lightsail)
        return states.mapNotNull { r ->
            val f = r["fromPort"].int
            val t = r["toPort"].int
            val p = r["protocol"].str
            if ((r["state"].str ?: "open") != "open" || f == null || t == null || p == null) return@mapNotNull null
            PortRule(f, t, p, r["cidrs"].strings, r["ipv6Cidrs"].strings, r["cidrListAliases"].strings)
        }
    }

    suspend fun open(rule: PortRule, instance: String, region: String, key: AWSKey, transport: CloudTransport = KtorTransport()) {
        call("OpenInstancePublicPorts", instance, region, key, mapOf("portInfo" to rule.json), transport)
    }

    /** Removes the whole rule (every source). */
    suspend fun close(rule: PortRule, instance: String, region: String, key: AWSKey, transport: CloudTransport = KtorTransport()) {
        call("CloseInstancePublicPorts", instance, region, key,
            mapOf("portInfo" to mapOf("fromPort" to rule.fromPort, "toPort" to rule.toPort, "protocol" to rule.protocol)), transport)
    }
}

/** One rule of a Lightsail instance's firewall. */
@Serializable
data class PortRule(
    val fromPort: Int,
    val toPort: Int,
    /** tcp, udp, all, icmp */
    val protocol: String,
    val cidrs: List<String>? = null,
    val ipv6Cidrs: List<String>? = null,
    val cidrListAliases: List<String>? = null,
    /**
     * Elsewhere than Lightsail: the provider's firewall it is in, whether VPN Sync added it (Hetzner and Vultr say so in
     * the rule; null where that isn't known), and the provider's own ids for it (Vultr's rules for IPv4 and IPv6)
     */
    val firewall: String? = null,
    val ours: Boolean? = null,
    val ids: List<String>? = null,
) {
    val label: String get() = "${protocol.uppercase()} ${if (fromPort == toPort) fromPort.toString() else "$fromPort-$toPort"}"
    val json: JsonObject get() {
        val d = linkedMapOf<String, Any?>("fromPort" to fromPort, "toPort" to toPort, "protocol" to protocol)
        if (!cidrs.isNullOrEmpty()) d["cidrs"] = cidrs
        if (!ipv6Cidrs.isNullOrEmpty()) d["ipv6Cidrs"] = ipv6Cidrs
        if (!cidrListAliases.isNullOrEmpty()) d["cidrListAliases"] = cidrListAliases
        return jsonOf(d) as JsonObject
    }
    fun isExactly(p: ServerPort): Boolean = protocol == p.proto && fromPort == p.port && toPort == p.endPort
    fun covers(p: ServerPort): Boolean = (protocol == p.proto || protocol == "all") && fromPort <= p.port && p.endPort <= toPort
    /** Its sources are all of IPv4 (0.0.0.0/0) or all of IPv6 (::/0). */
    val letsAllIPv4In: Boolean get() = (cidrs ?: emptyList()).contains("0.0.0.0/0")
    val letsAllIPv6In: Boolean get() = (ipv6Cidrs ?: emptyList()).any { it == "::/0" || it == "::0/0" }
    /**
     * It lets everyone reach the port over IPv4 (profiles lead with the server's IPv4 address: a rule for all of IPv6
     * alone doesn't, nor does one open to a few addresses only). Lightsail's rules as before: one that covers the port.
     */
    fun admits(p: ServerPort): Boolean = covers(p) && (firewall == "lightsail" || letsAllIPv4In)

    companion object {
        /** A rule for one port (or range), open to the same kinds of sources as `others` (everyone, IPv4 and IPv6). */
        fun opening(p: ServerPort, others: List<PortRule>): PortRule {
            val v6 = others.any { !(it.ipv6Cidrs ?: emptyList()).isEmpty() }
            return PortRule(p.port, p.endPort, p.proto, listOf("0.0.0.0/0"), if (v6) listOf("::/0") else null)
        }
    }
}

/** One Lightsail instance, as CloudServer asks it. Lightsail has one firewall per instance, which guards only it. */
class LightsailServer(
    val instance: String,
    val region: String,
    val key: AWSKey,
    val transport: CloudTransport = KtorTransport(),
) : CloudServer {
    override val provider: CloudProvider get() = CloudProvider.lightsail

    override suspend fun state(): CloudInstance = Lightsail.instance(instance, region, key, transport)
    override suspend fun stop() = Lightsail.stop(instance, region, key, transport)
    override suspend fun start() = Lightsail.start(instance, region, key, transport)
    override suspend fun allowance(now: Instant): DataAllowance? = Lightsail.allowance(instance, region, key, now, transport)
    override suspend fun firewalls(): List<CloudFirewall> {
        val rules = Lightsail.portRules(instance, region, key, transport).map { it.copy(firewall = "lightsail") }
        return listOf(CloudFirewall("lightsail", "Lightsail", emptyList(), rules))
    }
    override suspend fun open(rule: PortRule, firewall: CloudFirewall, note: String) {
        Lightsail.open(rule, instance, region, key, transport)
    }
    override suspend fun close(rule: PortRule, firewall: CloudFirewall) {
        Lightsail.close(rule, instance, region, key, transport)
    }
}
