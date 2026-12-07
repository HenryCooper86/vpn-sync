package local.vpnsync.cloud

import java.net.URLDecoder
import java.time.Instant
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonObject
import local.vpnsync.model.DataAllowance

// DigitalOcean as CloudServer (CloudAPI.kt), the calls the phone needs, as `vpn-sync cloud` makes them (API
// reference: docs.digitalocean.com/reference/api). Every request goes through CloudHTTP, so the token is only ever in
// the Authorization header. DigitalOcean has no data allowance for one droplet, and its firewall rules don't say who
// added them.

class DigitalOceanServer(
    val id: String,
    val token: String,
    val transport: CloudTransport = KtorTransport(),
    /** Seconds to wait after a 429 (the tests make it 0). */
    val retryWait: Double = 2.0,
) : CloudServer {
    override val provider: CloudProvider get() = CloudProvider.digitalocean

    private val http get() = CloudHTTP(CloudProvider.digitalocean, "https://api.digitalocean.com/v2", token, transport, retryWait)
    private val unreadable get() = CloudError.Unreadable(CloudProvider.digitalocean)

    /** The id goes into the API's addresses: only a number does. */
    private fun checkedID(): String {
        if (!provider.isValidID(id)) throw unreadable
        return id
    }

    /** GET /droplets/{id}: droplet (status, networks.v4[].type/ip_address, tags). */
    private suspend fun droplet(): JsonObject = http.call("GET", "/droplets/${checkedID()}")["droplet"].obj ?: throw unreadable

    override suspend fun state(): CloudInstance {
        val d = droplet()
        val status = d["status"].str
        val st = mapOf("active" to "running", "off" to "stopped", "new" to "pending")[status ?: ""] ?: status ?: "unknown"
        val v4 = d["networks"].obj?.get("v4").objects ?: emptyList()
        val ip = v4.firstOrNull { it["type"].str == "public" }?.get("ip_address").str
        return CloudInstance(st, if (ip != null && ip.isNotEmpty()) ip else null, true)
    }

    /** POST /droplets/{id}/actions {"type": "shutdown"} (a graceful shutdown) */
    override suspend fun stop() { http.call("POST", "/droplets/${checkedID()}/actions", jsonObjectOf("type" to "shutdown")) }
    /** POST /droplets/{id}/actions {"type": "power_on"} */
    override suspend fun start() { http.call("POST", "/droplets/${checkedID()}/actions", jsonObjectOf("type" to "power_on")) }

    /** DigitalOcean's API has no allowance for one droplet (it pools them for the whole account). */
    override suspend fun allowance(now: Instant): DataAllowance? = null

    /** A list, page after page: GET path?page=N&per_page=200, items under `key`, links.pages.next (a link with page=N). */
    private suspend fun pages(path: String, key: String): List<JsonObject> =
        CloudJSON.pages(1) { page ->
            val j = http.call("GET", "$path?per_page=200&page=$page")
            val items = j[key].objects ?: throw unreadable
            val link = j["links"].obj?.get("pages").obj?.get("next").str
            Pair(items, link?.let { pageOf(it) })
        }

    /** The page=N of a link's query. */
    private fun pageOf(link: String): Int? {
        val query = link.substringBefore('#').substringAfter('?', "")
        for (item in query.split('&')) {
            val name = item.substringBefore('=')
            if (name == "page") return try { URLDecoder.decode(item.substringAfter('=', ""), "UTF-8").toIntOrNull() } catch (e: Exception) { null }
        }
        return null
    }

    /**
     * A list in an answer: none (absent or null) is empty, one of another shape is an answer this can't read (never
     * taken as "no droplets", "no tags" or "no rules").
     */
    private fun list(v: JsonElement?): List<JsonElement> {
        if (v == null || v is JsonNull) return emptyList()
        return (v as? JsonArray)?.toList() ?: throw unreadable
    }
    private fun strList(v: JsonElement?): List<String> = list(v).map { it.str ?: throw unreadable }
    private fun objList(v: JsonElement?): List<JsonObject> = list(v).map { it as? JsonObject ?: throw unreadable }

    /**
     * GET /firewalls (id, name, droplet_ids, tags, inbound_rules[].protocol/ports/action/sources.addresses) for those that
     * name this droplet or one of its tags; and, when they guard others, GET /droplets (id, name, tags).
     */
    override suspend fun firewalls(): List<CloudFirewall> {
        val d = droplet()
        val me = id.toLongOrNull() ?: throw unreadable
        val tags = strList(d["tags"]).toSet()
        fun ids(f: JsonObject): Set<Long> = list(f["droplet_ids"]).map { CloudJSON.int64(it) ?: throw unreadable }.toSet()
        val mine = pages("/firewalls", "firewalls").filter { f ->
            val ftags = strList(f["tags"])
            ids(f).contains(me) || ftags.any { it in tags }
        }
        var droplets = emptyList<JsonObject>()
        val elsewhere = mine.any { f -> (ids(f) - me).isNotEmpty() || strList(f["tags"]).isNotEmpty() }
        if (elsewhere) droplets = pages("/droplets", "droplets")
        val names = HashMap<String, String>()
        for (v in droplets) CloudJSON.id(v["id"])?.let { names[it] = CloudJSON.name(v["name"], it) }
        val out = mutableListOf<CloudFirewall>()
        for (f in mine) {
            val fid = CloudJSON.id(f["id"]) ?: throw unreadable
            val ftags = strList(f["tags"]).toSet()
            val others = LinkedHashSet(ids(f))
            for (v in droplets) {
                val vtags = strList(v["tags"])
                if (vtags.none { it in ftags }) continue
                others.add(CloudJSON.int64(v["id"]) ?: throw unreadable)
            }
            others.remove(me)
            val rules = mutableListOf<PortRule>()
            for (r in objList(f["inbound_rules"])) {
                val proto = r["protocol"].str
                if (proto == null || !(proto == "tcp" || proto == "udp") || (r["action"].str ?: "allow") != "allow") continue
                val (a, b) = CloudJSON.span(r["ports"]) ?: throw unreadable
                // (a rule for droplets, tags or load balancers only has no addresses: it lets only those in)
                val src = strList(r["sources"].obj?.get("addresses"))
                // (no `ours`: nothing in a rule says who added it)
                rules.add(PortRule(fromPort = a, toPort = b, protocol = proto, cidrs = src.filter { !it.contains(":") },
                    ipv6Cidrs = src.filter { it.contains(":") }, firewall = fid, ours = null))
            }
            out.add(CloudFirewall(fid, CloudJSON.name(f["name"], fid), others.map { names[it.toString()] ?: it.toString() }.sorted(), rules))
        }
        return out
    }

    private fun firewallPath(f: CloudFirewall): String {
        if (f.id.isEmpty() || !f.id.all { it.isLetter() || it.isDigit() || it == '-' }) throw unreadable
        return "/firewalls/${f.id}/rules"
    }

    /**
     * POST /firewalls/{id}/rules {"inbound_rules": [{"protocol", "ports", "sources": {"addresses": [...]}}]}: the rule's
     * own addresses, else everyone's.
     */
    override suspend fun open(rule: PortRule, firewall: CloudFirewall, note: String) {
        var src = (rule.cidrs ?: emptyList()) + (rule.ipv6Cidrs ?: emptyList())
        if (src.any { it.startsWith("source:") }) throw unreadable
        if (src.isEmpty()) src = listOf("0.0.0.0/0", "::/0")
        val one = mapOf("protocol" to rule.protocol, "ports" to CloudJSON.portText(rule), "sources" to mapOf("addresses" to src))
        http.call("POST", firewallPath(firewall), jsonObjectOf("inbound_rules" to listOf(one)))
    }

    /**
     * DELETE /firewalls/{id}/rules with the rule exactly as the firewall has it (protocol, ports, sources). The rule is
     * read again for that: its ports may be written "0" or "all". One with sources other than addresses (droplets,
     * tags, load balancers) can't be named by addresses alone, so it is left.
     */
    override suspend fun close(rule: PortRule, firewall: CloudFirewall) {
        val path = firewallPath(firewall)
        val f = http.call("GET", "/firewalls/${firewall.id}")["firewall"].obj ?: throw unreadable
        val wantSrc = ((rule.cidrs ?: emptyList()) + (rule.ipv6Cidrs ?: emptyList())).toSet()
        val match = (f["inbound_rules"].objects ?: emptyList()).firstOrNull { r ->
            if (r["protocol"].str != rule.protocol || (r["action"].str ?: "allow") != "allow") return@firstOrNull false
            val (a, b) = CloudJSON.span(r["ports"]) ?: return@firstOrNull false
            if (!(a == rule.fromPort && b == rule.toPort)) return@firstOrNull false
            if (wantSrc.isEmpty()) return@firstOrNull true
            val addrs = r["sources"].obj?.get("addresses").strings ?: emptyList()
            addrs.toSet() == wantSrc
        } ?: throw CloudError.NotFound(CloudProvider.digitalocean, "rule")
        val sources = match["sources"].obj ?: JsonObject(emptyMap())
        val others = sources.any { (k, v) -> k != "addresses" && (if (v is JsonArray) v.isNotEmpty() else v !is JsonNull) }
        val addresses = sources["addresses"].strings
        val ports = match["ports"].str
        if (others || addresses == null || addresses.isEmpty() || ports == null) throw unreadable
        val one = linkedMapOf<String, Any?>("protocol" to rule.protocol, "ports" to ports, "sources" to mapOf("addresses" to addresses))
        match["action"].str?.let { one["action"] = it }      // (as the API's own example has it)
        http.call("DELETE", path, jsonObjectOf("inbound_rules" to listOf(one)))
    }
}
