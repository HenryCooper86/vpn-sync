package local.vpnsync.cloud

import java.time.Instant
import java.time.LocalDate
import java.time.ZoneOffset
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonObject
import local.vpnsync.model.DataAllowance
import local.vpnsync.tr

// Vultr as CloudServer (CloudAPI.kt), the calls the phone needs, as `vpn-sync cloud` makes them (API reference:
// www.vultr.com/api). Every request goes through CloudHTTP, so the token is only ever in the Authorization header.
// Vultr's API has only a hard stop (halt).

class VultrServer(
    val id: String,
    val token: String,
    val transport: CloudTransport = KtorTransport(),
    /** Seconds to wait after a 429 (the tests make it 0). */
    val retryWait: Double = 2.0,
) : CloudServer {
    override val provider: CloudProvider get() = CloudProvider.vultr

    private val http get() = CloudHTTP(CloudProvider.vultr, "https://api.vultr.com/v2", token, transport, retryWait)
    private val unreadable get() = CloudError.Unreadable(CloudProvider.vultr)

    /** The id goes into the API's addresses: only a UUID does. */
    private fun checkedID(): String {
        if (!provider.isValidID(id)) throw unreadable
        return id
    }

    /** GET /instances/{id}: instance (status, power_status, main_ip, firewall_group_id, allowed_bandwidth). */
    private suspend fun instance(): JsonObject = http.call("GET", "/instances/${checkedID()}")["instance"].obj ?: throw unreadable

    override suspend fun state(): CloudInstance {
        val i = instance()
        val status = i["status"].str
        val power = i["power_status"].str
        val st = if (status == "pending" || status == "resizing") "pending"
            else if (power == "stopped") "stopped"
            else if (power == "running" && status == "active") "running"
            else status ?: "unknown"
        val ip = i["main_ip"].str
        return CloudInstance(st, ip?.takeIf { !(it.isEmpty() || it == "0.0.0.0") }, true)
    }

    /** POST /instances/{id}/halt (a hard stop: the API has no gentler one) */
    override suspend fun stop() { http.call("POST", "/instances/${checkedID()}/halt") }
    /** POST /instances/{id}/start */
    override suspend fun start() { http.call("POST", "/instances/${checkedID()}/start") }

    /**
     * GET /instances/{id}: allowed_bandwidth (GB a month); GET /instances/{id}/bandwidth: bandwidth, a day
     * "YYYY-MM-DD" to incoming_bytes and outgoing_bytes. Only data out counts. The rate is the last 7 days' data out
     * (a day starts at midnight, so one day more is looked at, and the hours count it) over the hours since.
     */
    override suspend fun allowance(now: Instant): DataAllowance? {
        val gb = CloudJSON.num(instance()["allowed_bandwidth"]) ?: 0.0
        if (!(gb > 0)) return null
        val bw = http.call("GET", "/instances/${checkedID()}/bandwidth")["bandwidth"].obj ?: throw unreadable
        val (start, end) = DataAllowance.month(now)
        val since = maxOf(start, now.minusSeconds(7 * 86400))
        var inn = 0.0
        var out = 0.0
        var recent = 0.0
        for ((key, v) in bw) {
            val p = key.split("-").filter { it.isNotEmpty() }.map { it.toIntOrNull() }
            // (a date as a calendar makes it, which carries over a month of 13 or a day of 40)
            if (p.size != 3 || key.length != 10 || p.any { it == null } || v !is JsonObject) throw unreadable
            val date = LocalDate.of(p[0]!!, 1, 1).plusMonths(p[1]!! - 1L).plusDays(p[2]!! - 1L)
            val day = date.atStartOfDay(ZoneOffset.UTC).toInstant()
            val i = CloudJSON.num(v["incoming_bytes"]) ?: 0.0
            val o = CloudJSON.num(v["outgoing_bytes"]) ?: 0.0
            if (day >= start) { inn += i; out += o }
            if (day >= since.minusSeconds(86400) && day < now) recent += o
        }
        val rate = recent / maxOf((now.toEpochMilli() - since.toEpochMilli()) / 1000.0 / 3600 + 24, 1.0)
        return DataAllowance(allowanceGB = gb, inBytes = inn.toLong(), outBytes = out.toLong(), rate = rate.toLong(),
            monthEnd = end, updated = now, outOnly = true)
    }

    /** A list, page after page: GET path?per_page=500&cursor=C, items under `key`, meta.links.next (the next cursor). */
    private suspend fun pages(path: String, key: String): List<JsonObject> =
        CloudJSON.pages("") { cursor ->
            val c = encode(cursor)
            val j = http.call("GET", "$path?per_page=500" + (if (c.isEmpty()) "" else "&cursor=$c"))
            val items = j[key].objects ?: throw unreadable
            val next = j["meta"].obj?.get("links").obj?.get("next").str
            Pair(items, if (next != null && next.isNotEmpty()) next else null)
        }

    /** Percent-encoded but for letters, digits and - . _ ~ */
    private fun encode(s: String): String = buildString {
        for (b in s.toByteArray()) {
            val c = b.toInt().toChar()
            if (b >= 0 && (c in 'a'..'z' || c in 'A'..'Z' || c in '0'..'9' || c in "-._~")) append(c)
            else append("%%%02X".format(b))
        }
    }

    /** The firewall group is one id; it is in the API's addresses. */
    private fun groupOK(g: String): String {
        if (g.isEmpty() || g.length > 64 || !g.all { it in '0'..'9' || it in 'a'..'f' || it == '-' }) throw unreadable
        return g
    }

    /**
     * The instance's firewall_group_id (none: no firewall), GET /firewalls/{group}: firewall_group (id, description,
     * instance_count), GET /firewalls/{group}/rules: firewall_rules (id, ip_type, protocol, action, port, subnet,
     * subnet_size, source, notes); and when other instances share the group, GET /instances (id, label, hostname,
     * firewall_group_id). A rule for IPv4 and its pair for IPv6 are one PortRule with both ids. A rule whose source is
     * "cloudflare" or a load balancer lets only those in: its source is kept as "source:…" in place of an address.
     * An answer without the group's id or its number of instances is one this can't read, not "no firewall" or "no others".
     */
    override suspend fun firewalls(): List<CloudFirewall> {
        val any = instance()["firewall_group_id"] ?: throw unreadable
        if (any is JsonNull) return emptyList()
        val group = any.str ?: throw unreadable
        if (group.isEmpty()) return emptyList()
        val g = groupOK(group)
        val fg = http.call("GET", "/firewalls/$g")["firewall_group"].obj ?: throw unreadable
        val count = CloudJSON.num(fg["instance_count"])?.toInt() ?: throw unreadable
        val rules = mutableListOf<PortRule>()
        for (r in pages("/firewalls/$g/rules", "firewall_rules")) {
            val proto = r["protocol"].str?.lowercase()
            if (proto == null || !(proto == "tcp" || proto == "udp") || (r["action"].str ?: "accept") != "accept") continue
            val (a, b) = CloudJSON.span(r["port"]) ?: throw unreadable
            val rid = CloudJSON.id(r["id"]) ?: throw unreadable
            val ours = FirewallPlan.isOurs(r["notes"].str)
            var cidr: String? = null
            val src = r["source"].str
            val s = r["subnet"].str
            if (src != null && src.isNotEmpty()) cidr = "source:$src"
            else if (s != null && s.isNotEmpty()) cidr = "$s/${(CloudJSON.num(r["subnet_size"]) ?: 0.0).toInt()}"
            val v6 = r["ip_type"].str == "v6"
            val isNamedSource = cidr?.startsWith("source:") == true
            val n = rules.indexOfFirst { x ->
                val existingHasSource = ((x.cidrs ?: emptyList()) + (x.ipv6Cidrs ?: emptyList())).any { it.startsWith("source:") }
                x.protocol == proto && x.fromPort == a && x.toPort == b && x.ours == ours
                    && existingHasSource == isNamedSource
                    && (if (v6) (x.ipv6Cidrs ?: emptyList()).isEmpty() else (x.cidrs ?: emptyList()).isEmpty())
            }
            if (n >= 0) {
                var x = rules[n].copy(ids = (rules[n].ids ?: emptyList()) + rid)
                if (cidr != null) x = if (v6) x.copy(ipv6Cidrs = listOf(cidr)) else x.copy(cidrs = listOf(cidr))
                rules[n] = x
            } else {
                rules.add(PortRule(fromPort = a, toPort = b, protocol = proto,
                    cidrs = if (v6) emptyList() else listOfNotNull(cidr), ipv6Cidrs = if (v6) listOfNotNull(cidr) else emptyList(),
                    firewall = g, ours = ours, ids = listOf(rid)))
            }
        }
        var others = emptyList<String>()
        if (count > 1) {
            others = pages("/instances", "instances").mapNotNull { i ->
                val iid = CloudJSON.id(i["id"])
                if (i["firewall_group_id"].str != group || iid == null || iid == id) return@mapNotNull null
                val label = CloudJSON.name(i["label"], "")
                if (label.isEmpty()) CloudJSON.name(i["hostname"], iid) else label
            }.sorted()
            if (others.size < count - 1) others = others + tr("%lld more", count - 1 - others.size)
        }
        return listOf(CloudFirewall(g, CloudJSON.name(fg["description"], g), others, rules))
    }

    /**
     * POST /firewalls/{group}/rules for each of the rule's sources, IPv4's and IPv6's (Vultr's rules are for one
     * address each): ip_type, protocol, subnet, subnet_size, port ("443" or "a:b") and notes. A rule with no sources
     * is everyone's: 0.0.0.0/0 and ::/0. Every source is checked before the first is sent.
     */
    override suspend fun open(rule: PortRule, firewall: CloudFirewall, note: String) {
        val path = "/firewalls/${groupOK(firewall.id)}/rules"
        val port = CloudJSON.portText(rule, ":")
        var v4 = rule.cidrs ?: emptyList()
        var v6 = rule.ipv6Cidrs ?: emptyList()
        if (v4.isEmpty() && v6.isEmpty()) { v4 = listOf("0.0.0.0/0"); v6 = listOf("::/0") }
        val bodies = mutableListOf<JsonObject>()
        for ((type, list) in listOf("v4" to v4, "v6" to v6)) {
            for (c in list) {
                val parts = c.split("/").filter { it.isNotEmpty() }
                val size = parts.getOrNull(1)?.toIntOrNull()
                if (c.startsWith("source:") || parts.size != 2 || size == null) throw unreadable
                bodies.add(jsonObjectOf("ip_type" to type, "protocol" to rule.protocol, "subnet" to parts[0], "subnet_size" to size,
                    "port" to port, "notes" to note))
            }
        }
        for (b in bodies) http.call("POST", path, b)
    }

    /** DELETE /firewalls/{group}/rules/{rule} for each of the rule's ids (its IPv4 and its IPv6 rule). */
    override suspend fun close(rule: PortRule, firewall: CloudFirewall) {
        val path = "/firewalls/${groupOK(firewall.id)}/rules"
        val ids = rule.ids
        if (ids.isNullOrEmpty() || !ids.all { it.isNotEmpty() && it.all { c -> c in '0'..'9' } }) throw unreadable
        for (i in ids) http.call("DELETE", "$path/$i")
    }
}
