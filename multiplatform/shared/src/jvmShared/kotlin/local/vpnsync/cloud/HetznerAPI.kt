package local.vpnsync.cloud

import java.time.Instant
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import local.vpnsync.model.DataAllowance
import local.vpnsync.tr

// Hetzner Cloud as CloudServer (CloudAPI.kt), the calls the phone needs, as `vpn-sync cloud` makes them (API
// reference: docs.hetzner.cloud). Every request goes through CloudHTTP, so the token is only ever in the
// Authorization header.

/** A JSON string (not a number, not null), or null. */
internal val JsonElement?.str: String? get() = (this as? JsonPrimitive)?.takeIf { it !is JsonNull && it.isString }?.content
internal val JsonElement?.obj: JsonObject? get() = this as? JsonObject
internal val JsonElement?.arr: JsonArray? get() = this as? JsonArray
/** A JSON true or false (not a number). */
internal val JsonElement?.bool: Boolean? get() = (this as? JsonPrimitive)?.takeIf { it !is JsonNull && !it.isString }?.content?.toBooleanStrictOrNull()
/** A whole number that fits an Int (not a boolean), or null. */
internal val JsonElement?.int: Int? get() = CloudJSON.int64(this)?.takeIf { it >= Int.MIN_VALUE.toLong() && it <= Int.MAX_VALUE.toLong() }?.toInt()
/** A list of only strings, or null. */
internal val JsonElement?.strings: List<String>? get() = arr?.map { it.str ?: return null }
/** A list of only objects, or null. */
internal val JsonElement?.objects: List<JsonObject>? get() = arr?.map { it as? JsonObject ?: return null }

/** Small readers of the providers' JSON, for Hetzner, DigitalOcean and Vultr alike. */
object CloudJSON {
    /** A number, as JSON gives it (booleans aren't numbers). */
    fun num(v: JsonElement?): Double? {
        val p = v as? JsonPrimitive ?: return null
        if (p is JsonNull || p.isString) return null
        return p.content.toDoubleOrNull()
    }

    /** An exact 64-bit integer from JSON (without Double precision loss and excluding booleans). */
    fun int64(v: JsonElement?): Long? {
        val p = v as? JsonPrimitive ?: return null
        if (p is JsonNull || p.isString) return null
        val s = p.content
        s.toLongOrNull()?.let { return it }
        val d = s.toDoubleOrNull() ?: return null
        if (!d.isFinite() || d != Math.rint(d) || d < -9.223372036854775807E18 || d >= 9.223372036854775807E18) return null
        return d.toLong()
    }

    /** An id as text: a number (Hetzner, DigitalOcean) or a string (Vultr). */
    fun id(v: JsonElement?): String? {
        v.str?.let { return it.ifEmpty { null } }
        return int64(v)?.toString()
    }

    /** A rule's ports "443", "8000-8100" or "8000:8100" as numbers; none, "0", "all" or "any" (Hetzner's word) is every port. Null: not a port. */
    fun span(port: JsonElement?): Pair<Int, Int>? {
        val s: String = when {
            port == null || port is JsonNull -> ""
            port.str != null -> port.str!!.trim { it == ' ' || it == '\t' }
            else -> {
                val n = int64(port)
                if (n != null && n in 0..65535) n.toString() else return null
            }
        }
        if (s.lowercase() in listOf("", "0", "all", "any", "1-65535", "1:65535")) return Pair(1, 65535)
        val p = s.replace(":", "-").split("-", limit = 2)
        val a = p[0].toIntOrNull() ?: return null
        val b = (if (p.size > 1) p[1].toIntOrNull() else a) ?: return null
        if (a < 1 || a > b || b > 65535) return null
        return Pair(a, b)
    }

    fun span(port: String?): Pair<Int, Int>? = span(port?.let { JsonPrimitive(it) })

    /** "443" or "8000-8100" (Vultr's separator is ":"). */
    fun portText(r: PortRule, separator: String = "-"): String =
        if (r.fromPort == r.toPort) r.fromPort.toString() else "${r.fromPort}$separator${r.toPort}"

    /** A server's name for a list of others: one line, no commas (they separate the names). */
    fun name(v: JsonElement?, fallback: String): String {
        val n = (v.str ?: "").replace(",", " ").split(Regex("\\s+")).filter { it.isNotEmpty() }.joinToString(" ")
        return n.ifEmpty { fallback }
    }

    /**
     * Every item of a list, page after page: `fetch` gives a page's items and where the next one is (null at the end).
     * At most 100 pages, and it stops when a page or cursor comes round again.
     */
    suspend fun <T : Any> pages(first: T, fetch: suspend (T) -> Pair<List<JsonObject>, T?>): List<JsonObject> {
        val out = mutableListOf<JsonObject>()
        val seen = HashSet<T>()
        var cur: T? = first
        while (cur != null && seen.size < 100 && seen.add(cur)) {
            val (items, next) = fetch(cur)
            out += items
            cur = next
        }
        return out
    }
}

/** The JSON of a body: strings, numbers, booleans, lists and maps of them. */
internal fun jsonOf(v: Any?): JsonElement = when (v) {
    null -> JsonNull
    is JsonElement -> v
    is String -> JsonPrimitive(v)
    is Boolean -> JsonPrimitive(v)
    is Number -> JsonPrimitive(v)
    is Map<*, *> -> JsonObject(v.entries.associate { (k, x) -> k as String to jsonOf(x) })
    is Iterable<*> -> JsonArray(v.map { jsonOf(it) })
    else -> throw IllegalArgumentException("not JSON")
}

internal fun jsonObjectOf(vararg pairs: Pair<String, Any?>): JsonObject = jsonOf(mapOf(*pairs)) as JsonObject

/** Hetzner Cloud: one server by its id. */
class HetznerServer(
    val id: String,
    val token: String,
    val transport: CloudTransport = KtorTransport(),
    /** Seconds to wait after a 429 (the tests make it 0). */
    val retryWait: Double = 2.0,
) : CloudServer {
    override val provider: CloudProvider get() = CloudProvider.hetzner

    private val http get() = CloudHTTP(CloudProvider.hetzner, "https://api.hetzner.cloud/v1", token, transport, retryWait)
    private val unreadable get() = CloudError.Unreadable(CloudProvider.hetzner)

    /** The id goes into the API's addresses: only a number does. */
    private fun checkedID(): String {
        if (!provider.isValidID(id)) throw unreadable
        return id
    }

    /**
     * GET /servers/{id}: server (status, public_net.ipv4.ip, public_net.firewalls[].id, included_traffic,
     * outgoing_traffic, ingoing_traffic).
     */
    private suspend fun server(): JsonObject = http.call("GET", "/servers/${checkedID()}")["server"].obj ?: throw unreadable

    override suspend fun state(): CloudInstance {
        val s = server()
        val status = s["status"].str
        val st = mapOf("running" to "running", "off" to "stopped", "stopping" to "stopping", "starting" to "pending",
            "initializing" to "pending")[status ?: ""] ?: status ?: "unknown"
        val ip = s["public_net"].obj?.get("ipv4").obj?.get("ip").str
        return CloudInstance(st, if (ip != null && ip.isNotEmpty()) ip else null, true)
    }

    /** POST /servers/{id}/actions/shutdown (the system is asked to shut down: gently) */
    override suspend fun stop() { http.call("POST", "/servers/${checkedID()}/actions/shutdown") }
    /** POST /servers/{id}/actions/poweron */
    override suspend fun start() { http.call("POST", "/servers/${checkedID()}/actions/poweron") }

    /**
     * GET /servers/{id}: included_traffic, outgoing_traffic, ingoing_traffic (bytes, this billing period). Only data
     * out counts. The rate is data out over the hours since the UTC month began (the API has no days of its own).
     */
    override suspend fun allowance(now: Instant): DataAllowance? {
        val s = server()
        val included = CloudJSON.num(s["included_traffic"])
        if (included == null || included <= 0) return null
        val out = CloudJSON.num(s["outgoing_traffic"]) ?: 0.0
        val inn = CloudJSON.num(s["ingoing_traffic"]) ?: 0.0
        val (start, end) = DataAllowance.month(now)
        val hours = maxOf((now.toEpochMilli() - start.toEpochMilli()) / 1000.0 / 3600, 1.0)
        return DataAllowance(allowanceGB = Math.rint(included / DataAllowance.gib), inBytes = inn.toLong(), outBytes = out.toLong(),
            rate = (out / hours).toLong(), monthEnd = end, updated = now, outOnly = true)
    }

    /**
     * GET /firewalls/{id}: firewall (name, rules[].direction/protocol/port/description/source_ips,
     * applied_to[].type/server.id/applied_to_resources[].type/server.id).
     */
    private suspend fun firewall(fid: String): JsonObject {
        if (fid.isEmpty() || !fid.all { it in '0'..'9' }) throw unreadable
        return http.call("GET", "/firewalls/$fid")["firewall"].obj ?: throw unreadable
    }

    /**
     * The servers a firewall is applied to, by id (named directly, or found through a label selector), and the label
     * selectors it is applied through: such a firewall guards every server that has the label, now or later, so it
     * counts as guarding others too. An entry this doesn't know, or a server without its id, is an answer it can't read.
     */
    private fun guarded(f: JsonObject): Pair<Set<String>, List<String>> {
        val applied = f["applied_to"].objects ?: throw unreadable
        val ids = LinkedHashSet<String>()
        val selectors = mutableListOf<String>()
        fun server(a: JsonObject): String = CloudJSON.id(a["server"].obj?.get("id")) ?: throw unreadable
        for (a in applied) {
            when (a["type"].str) {
                "server" -> ids.add(server(a))
                "label_selector" -> {
                    selectors.add(CloudJSON.name(a["label_selector"].obj?.get("selector"), "?"))
                    val found = a["applied_to_resources"]
                    if (found != null && found !is JsonNull) {
                        val rs = found.objects ?: throw unreadable
                        for (r in rs) if (r["type"].str == "server") ids.add(server(r))
                    }
                }
                else -> throw unreadable
            }
        }
        return Pair(ids, selectors)
    }

    override suspend fun firewalls(): List<CloudFirewall> {
        val s = server()
        // (an answer without its list of firewalls isn't "no firewall")
        val listed = s["public_net"].obj?.get("firewalls").objects ?: throw unreadable
        val fids = listed.map { CloudJSON.id(it["id"]) ?: throw unreadable }
        val raw = mutableListOf<JsonObject>()
        for (fid in fids) raw.add(firewall(fid))
        val applied = raw.map { guarded(it) }
        // the names of the other servers they guard, when there are any: GET /servers?page=N&per_page=50
        // (servers[].id, name; meta.pagination.next_page)
        val names = HashMap<String, String>()
        if (applied.any { (it.first - id).isNotEmpty() }) {
            val all = CloudJSON.pages(1) { page ->
                val j = http.call("GET", "/servers?per_page=50&page=$page")
                val items = j["servers"].objects ?: throw unreadable
                val next = CloudJSON.num(j["meta"].obj?.get("pagination").obj?.get("next_page"))?.toInt()
                Pair(items, next)
            }
            for (v in all) CloudJSON.id(v["id"])?.let { names[it] = CloudJSON.name(v["name"], it) }
        }
        val out = mutableListOf<CloudFirewall>()
        for (k in fids.indices) {
            val fid = fids[k]
            val f = raw[k]
            val on = applied[k]
            val list = f["rules"].objects ?: throw unreadable
            val rules = mutableListOf<PortRule>()
            for (r in list) {
                val proto = r["protocol"].str
                if (r["direction"].str != "in" || proto == null || !(proto == "tcp" || proto == "udp")) continue
                val (a, b) = CloudJSON.span(r["port"]) ?: throw unreadable
                val src = r["source_ips"].strings ?: emptyList()
                rules.add(PortRule(fromPort = a, toPort = b, protocol = proto, cidrs = src.filter { !it.contains(":") },
                    ipv6Cidrs = src.filter { it.contains(":") }, firewall = fid, ours = FirewallPlan.isOurs(r["description"].str)))
            }
            val others = (on.first - id).map { names[it] ?: it }.sorted() +
                on.second.map { tr("any server labelled %@", it) }
            out.add(CloudFirewall(fid, CloudJSON.name(f["name"], fid), others, rules))
        }
        return out
    }

    /** The fields of a rule, as set_rules takes them back. */
    private val ruleFields = setOf("description", "direction", "source_ips", "destination_ips", "protocol", "port")

    /**
     * POST /firewalls/{id}/actions/set_rules {"rules": [...]} sets all the rules at once, so the firewall is read fresh
     * and every other rule is sent back as it was (without its empty fields). An answer without its list of rules, or
     * a rule with a field this doesn't know (one Hetzner added since), is never written back: what can't be read would
     * be lost from the firewall, SSH's rule with it.
     */
    private suspend fun setRules(fid: String, change: (List<JsonObject>) -> List<JsonObject>) {
        val f = firewall(fid)
        val list = f["rules"].objects ?: throw unreadable
        val rules = mutableListOf<JsonObject>()
        for (r in list) {
            if (r.any { (k, v) -> k !in ruleFields && v !is JsonNull }) throw unreadable
            rules.add(JsonObject(r.filter { (_, v) -> v !is JsonNull && !(v is JsonArray && v.isEmpty()) }))
        }
        http.call("POST", "/firewalls/$fid/actions/set_rules", jsonObjectOf("rules" to change(rules)))
    }

    /** A rule's sources: its own (a rule put back as it was after a stop), else everyone. */
    private fun sources(rule: PortRule): List<String> {
        val src = (rule.cidrs ?: emptyList()) + (rule.ipv6Cidrs ?: emptyList())
        if (src.any { it.startsWith("source:") }) throw unreadable
        return src.ifEmpty { listOf("0.0.0.0/0", "::/0") }
    }

    override suspend fun open(rule: PortRule, firewall: CloudFirewall, note: String) {
        val port = CloudJSON.portText(rule)
        val src = sources(rule)
        setRules(firewall.id) {
            it + jsonObjectOf("description" to note, "direction" to "in", "protocol" to rule.protocol, "port" to port, "source_ips" to src)
        }
    }

    /**
     * Takes away the rules VPN Sync added for exactly that protocol and port, and no other; when the rule names its
     * sources (as firewalls() gives it), only those with the same sources (a stop saves each rule it takes away).
     */
    override suspend fun close(rule: PortRule, firewall: CloudFirewall) {
        val src = ((rule.cidrs ?: emptyList()) + (rule.ipv6Cidrs ?: emptyList())).toSet()
        setRules(firewall.id) { rules ->
            rules.filter { r ->
                if (!FirewallPlan.isOurs(r["description"].str) || r["direction"].str != "in" || r["protocol"].str != rule.protocol) return@filter true
                val (a, b) = CloudJSON.span(r["port"]) ?: return@filter true
                if (!(a == rule.fromPort && b == rule.toPort)) return@filter true
                !(src.isEmpty() || (r["source_ips"].strings ?: emptyList()).toSet() == src)
            }
        }
    }
}
