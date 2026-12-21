package local.vpnsync.cloud

import java.time.Instant
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.serialization.json.JsonObject
import local.vpnsync.model.DataAllowance

// Huawei Cloud's Flexus L servers as CloudServer (CloudAPI.kt), the calls the phone needs, as `vpn-sync cloud` makes
// them: the server is an ECS server (ecs.REGION.myhuaweicloud.com, /v1/{project}/cloudservers), its firewall the
// security groups of VPC (vpc.REGION…, /v3/{project}/vpc/security-group-rules), and a region is a project of the
// key's account (iam.REGION…, GET /v3/projects?name=REGION). Every request goes through KeyedHTTP (KeyedAPI.kt),
// signed with SDK-HMAC-SHA256, so the secret is only ever the signature's key. The server's id is REGION:UUID
// (ap-southeast-3:cb676a46-66fd-4dfb-b839-443f2e6c0b60). Huawei has no data allowance for a server.

class HuaweiServer(
    val id: String,
    val key: APIKeyPair,
    val transport: CloudTransport = KtorTransport(),
    /** Seconds to wait after a rate limit (the tests make it 0). */
    val retryWait: Double = 2.0,
) : CloudServer {
    override val provider: CloudProvider get() = CloudProvider.huawei

    private val http = KeyedHTTP(CloudProvider.huawei, key, transport, retryWait)
    private val unreadable get() = CloudError.Unreadable(CloudProvider.huawei)

    /** The region and the server, each of the shape Huawei gives it: they go into a host name and a path. */
    private val target: Pair<String, String> get() = provider.regionAndID(id) ?: throw unreadable

    /** The region's project: asked of IAM once, then kept (it is no secret). */
    private var kept: String? = null
    private val asking = Mutex()

    /**
     * GET iam…/v3/projects?name=REGION: projects[] (id, name, enabled): the one enabled project of that name, its id
     * 32 lowercase hex (it goes into every path and the X-Project-Id header). An account without one is said so.
     */
    private suspend fun project(region: String): String = asking.withLock {
        kept?.let { return it }
        val list = http.huawei("iam", region, "GET", "/v3/projects?name=$region")["projects"].objects ?: throw unreadable
        val ids = list.filter { it["name"].str == region && it["enabled"].bool != false }.map { it["id"].str }
        val pid = ids.singleOrNull()
        if (pid == null || !projectID.matches(pid)) throw CloudError.NotFound(provider, "this key's account has no project for the region $region")
        kept = pid
        pid
    }

    private suspend fun ecs(method: String, path: String, body: JsonObject? = null): JsonObject {
        val (region, _) = target
        val p = project(region)
        return http.huawei("ecs", region, method, path.replace("{project}", p), body, p)
    }

    private suspend fun vpc(method: String, path: String, body: JsonObject? = null): JsonObject {
        val (region, _) = target
        val p = project(region)
        return http.huawei("vpc", region, method, path.replace("{project}", p), body, p)
    }

    /** GET /v1/{project}/cloudservers/{id}: server (status, OS-EXT-STS:task_state, addresses, security_groups, …). */
    private suspend fun server(): JsonObject {
        val (region, inst) = target
        val s = ecs("GET", "/v1/{project}/cloudservers/$inst")["server"].obj ?: throw unreadable
        val sid = s["id"].str
        if (sid != null && sid != inst) throw CloudError.NotFound(provider, "no server $inst in $region")
        return s
    }

    override suspend fun state(): CloudInstance {
        val s = server()
        val raw = s["status"].str ?: "unknown"
        val task = s["OS-EXT-STS:task_state"].str ?: ""
        val st = when {
            task == "powering-off" -> "stopping"
            task in listOf("powering-on", "rebooting", "reboot_started") -> "pending"
            else -> when (raw) {
                "ACTIVE" -> "running"
                "SHUTOFF" -> "stopped"
                "BUILD", "REBOOT", "HARD_REBOOT", "REBUILD" -> "pending"
                else -> raw.lowercase()
            }
        }
        // the address kept across a stop: the IPv4 that is floating
        val ip = (s["addresses"].obj?.values ?: emptyList()).flatMap { it.arr ?: emptyList() }.mapNotNull { it as? JsonObject }
            .firstOrNull { it["OS-EXT-IPS:type"].str == "floating" && (it["version"].str ?: it["version"].int?.toString()) == "4" }?.get("addr").str
        return CloudInstance(st, ip?.takeIf { it.isNotEmpty() }, true)
    }

    /** POST /v1/{project}/cloudservers/action {"os-stop": {"type": "SOFT", "servers": [{"id"}]}}: a gentle stop. */
    override suspend fun stop() {
        val (_, inst) = target
        ecs("POST", "/v1/{project}/cloudservers/action", jsonObjectOf("os-stop" to mapOf("type" to "SOFT", "servers" to listOf(mapOf("id" to inst)))))
    }

    /** POST /v1/{project}/cloudservers/action {"os-start": {"servers": [{"id"}]}} */
    override suspend fun start() {
        val (_, inst) = target
        ecs("POST", "/v1/{project}/cloudservers/action", jsonObjectOf("os-start" to mapOf("servers" to listOf(mapOf("id" to inst)))))
    }

    /** Huawei has none for a server. */
    override suspend fun allowance(now: Instant): DataAllowance? = null

    /**
     * Each security group of the server (its security_groups, ids that are UUIDs) is a firewall: GET vpc
     * /v3/{project}/vpc/security-group-rules?security_group_id=ID&limit=2000: security_group_rules[] (id, direction,
     * action, protocol none = tcp and udp, multiport none = every port, "22", "80,443" or "1-65535", ethertype,
     * remote_ip_prefix, remote_group_id, remote_address_group_id, description). Only ingress rules that allow count. A
     * rule whose source is another group or an address group lets only those in: its source is kept as "source:…" in
     * place of an address (so it is never closed or copied). A rule VPN Sync added is one for one protocol and one port
     * or range, with a description that starts "VPN Sync", its id its `ids`. The others in a group are the region's other
     * servers (GET ecs …/cloudservers/detail?limit=1000) that have it: every Flexus L server of a region shares one.
     */
    override suspend fun firewalls(): List<CloudFirewall> {
        val (region, inst) = target
        val groups = server()["security_groups"].objects ?: throw unreadable
        val gids = groups.mapNotNull { g -> g["id"].str?.also { if (!uuid.matches(it)) throw unreadable } }
        val servers = if (gids.isEmpty()) emptyList()
            else ecs("GET", "/v1/{project}/cloudservers/detail?limit=1000")["servers"].objects ?: throw unreadable
        val out = mutableListOf<CloudFirewall>()
        for (g in groups) {
            val gid = g["id"].str ?: continue
            val set = vpc("GET", "/v3/{project}/vpc/security-group-rules?security_group_id=$gid&limit=2000")["security_group_rules"].objects ?: throw unreadable
            val rules = mutableListOf<PortRule>()
            for (r in set) {
                if (r["security_group_id"].str != gid || r["direction"].str != "ingress" || (r["action"].str ?: "allow") != "allow" || r["enabled"].bool == false) continue
                val proto = (r["protocol"].str ?: "").lowercase()
                val protos = if (proto in listOf("", "any", "all")) listOf("tcp", "udp") else if (proto == "tcp" || proto == "udp") listOf(proto) else continue
                val six = (r["ethertype"].str ?: "IPv4").lowercase() == "ipv6"
                val group = if (!r["remote_group_id"].str.isNullOrEmpty()) "a security group" else if (!r["remote_address_group_id"].str.isNullOrEmpty()) "an address group" else ""
                val from = if (group.isNotEmpty()) "source:$group" else (r["remote_ip_prefix"].str?.ifEmpty { null } ?: if (six) "::/0" else "0.0.0.0/0")
                if (group.isEmpty() && !KeyedHTTP.isCIDR(from)) throw unreadable
                val v6 = if (group.isEmpty()) ':' in from else six
                val ports = (r["multiport"].str ?: "").split(",").map { it.trim() }.filter { it.isNotEmpty() }.ifEmpty { listOf("") }
                val ours = FirewallPlan.isOurs(r["description"].str) && protos.size == 1 && ports.size == 1 && group.isEmpty()
                val rid = r["id"].str
                if (ours && (rid == null || !uuid.matches(rid))) throw unreadable
                for (pr in protos) for (port in ports) {
                    val (a, b) = CloudJSON.span(port) ?: throw unreadable
                    rules.add(PortRule(fromPort = a, toPort = b, protocol = pr, cidrs = if (v6) emptyList() else listOf(from), ipv6Cidrs = if (v6) listOf(from) else emptyList(),
                        firewall = gid, ours = ours, ids = if (ours) listOf(rid!!) else null))
                }
            }
            val others = servers.filter { s -> s["id"].str != inst && (s["security_groups"].objects ?: emptyList()).any { it["id"].str == gid } }
                .map { s -> CloudJSON.name(s["name"], s["id"].str ?: "?") }.sorted()
            // (a full page: there are more servers than were listed, and who of them has the group isn't known)
            val more = if (servers.size >= 1000) listOf("more servers than could be listed") else emptyList()
            out.add(CloudFirewall(gid, CloudJSON.name(g["name"], gid), more + others, rules))
        }
        return out
    }

    /**
     * POST vpc /v3/{project}/vpc/security-group-rules {"security_group_rule": {security_group_id, direction: ingress,
     * ethertype, protocol, multiport, remote_ip_prefix, action: allow, priority: 1, description}}: one request for each
     * of the rule's sources, its family by the source (IPv4 and IPv6 are separate rules here: none means both, 0.0.0.0/0
     * and ::/0). Every source is checked before the first is sent.
     */
    override suspend fun open(rule: PortRule, firewall: CloudFirewall, note: String) {
        if (!uuid.matches(firewall.id)) throw unreadable
        val protocol = keyedProtocol(rule, unreadable).lowercase()
        val port = CloudJSON.portText(rule)
        var from = (rule.cidrs ?: emptyList()) + (rule.ipv6Cidrs ?: emptyList())
        if (from.isEmpty()) from = listOf("0.0.0.0/0", "::/0")
        if (!from.all { KeyedHTTP.isCIDR(it) }) throw unreadable
        val bodies = from.distinct().map {
            jsonObjectOf("security_group_rule" to mapOf("security_group_id" to firewall.id, "direction" to "ingress", "ethertype" to if (':' in it) "IPv6" else "IPv4",
                "protocol" to protocol, "multiport" to port, "remote_ip_prefix" to it, "action" to "allow", "priority" to 1, "description" to note))
        }
        for (b in bodies) vpc("POST", "/v3/{project}/vpc/security-group-rules", b)
    }

    /** DELETE vpc /v3/{project}/vpc/security-group-rules/{id} (it answers 204): only a rule VPN Sync added, its id a UUID. */
    override suspend fun close(rule: PortRule, firewall: CloudFirewall) {
        if (!uuid.matches(firewall.id) || rule.ours != true) throw unreadable
        val named = rule.ids
        if (named.isNullOrEmpty() || !named.all { uuid.matches(it) }) throw unreadable
        for (rid in named) vpc("DELETE", "/v3/{project}/vpc/security-group-rules/$rid")
    }

    private companion object {
        val projectID = Regex("[0-9a-f]{32}")
        val uuid = Regex("[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}")
    }
}
