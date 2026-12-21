package local.vpnsync.cloud

import java.time.Instant
import kotlinx.serialization.json.JsonObject
import local.vpnsync.model.DataAllowance

// Tencent Cloud Lighthouse as CloudServer (CloudAPI.kt), the calls the phone needs, as `vpn-sync cloud` makes them
// (API 2020-03-24, www.tencentcloud.com/document/api/1103). Every request goes through KeyedHTTP (KeyedAPI.kt): POST
// to lighthouse.tencentcloudapi.com with a JSON body, the region in X-TC-Region and the action in X-TC-Action, signed
// with TC3-HMAC-SHA256, so the secret is only ever the signature's key. The server's id is REGION:ID (ap-singapore:
// lhins-abc12345). A server has one firewall, its own: its id is the instance's.

class TencentServer(
    val id: String,
    val key: APIKeyPair,
    val transport: CloudTransport = KtorTransport(),
    /** Seconds to wait after a rate limit or a busy answer (the tests make it 0). */
    val retryWait: Double = 2.0,
) : CloudServer {
    override val provider: CloudProvider get() = CloudProvider.tencent

    private val http get() = KeyedHTTP(CloudProvider.tencent, key, transport, retryWait)
    private val unreadable get() = CloudError.Unreadable(CloudProvider.tencent)

    /** The region and the instance, each of the shape Tencent gives it: they go into a header and a request. */
    private val target: Pair<String, String> get() = provider.regionAndID(id) ?: throw unreadable

    private fun ids(instance: String) = jsonObjectOf("InstanceIds" to KeyedHTTP.one(instance))

    /** DescribeInstances {InstanceIds}: InstanceSet (InstanceId, InstanceState, PublicAddresses, …). */
    private suspend fun instance(): JsonObject {
        val (region, inst) = target
        val set = http.call(region, "DescribeInstances", ids(inst))["InstanceSet"].objects ?: throw unreadable
        return set.firstOrNull { it["InstanceId"].str == inst } ?: throw CloudError.NotFound(provider, "no instance $inst in $region")
    }

    override suspend fun state(): CloudInstance {
        val i = instance()
        val raw = i["InstanceState"].str ?: "unknown"
        val st = when (raw) {
            "RUNNING" -> "running"
            "STOPPED" -> "stopped"
            "STOPPING" -> "stopping"
            "STARTING", "PENDING", "REBOOTING" -> "pending"
            "SHUTDOWN" -> "returned"
            else -> raw.lowercase()
        }
        val ip = i["PublicAddresses"].arr?.firstNotNullOfOrNull { it.str }
        return CloudInstance(st, ip?.takeIf { it.isNotEmpty() }, true)
    }

    /** StopInstances {InstanceIds} */
    override suspend fun stop() { val (r, i) = target; http.call(r, "StopInstances", ids(i)) }
    /** StartInstances {InstanceIds} */
    override suspend fun start() { val (r, i) = target; http.call(r, "StartInstances", ids(i)) }

    /**
     * DescribeInstancesTrafficPackages {InstanceIds}: InstanceTrafficPackageSet[] (InstanceId, TrafficPackageSet[]
     * (TrafficUsed, TrafficPackageTotal, TrafficOverflow, StartTime, EndTime), all in bytes). The package this moment
     * is in (else the newest) gives the month, from its start to its end. Only data out counts: TrafficUsed.
     */
    override suspend fun allowance(now: Instant): DataAllowance? {
        val (region, inst) = target
        val sets = http.call(region, "DescribeInstancesTrafficPackages", ids(inst))["InstanceTrafficPackageSet"].objects ?: throw unreadable
        val packs = sets.filter { it["InstanceId"].str == inst }.flatMap { it["TrafficPackageSet"].objects ?: emptyList() }
            .sortedBy { KeyedHTTP.time(it["StartTime"])?.epochSecond ?: 0L }
        val k = packs.firstOrNull { p ->
            val a = KeyedHTTP.time(p["StartTime"]); val b = KeyedHTTP.time(p["EndTime"])
            a != null && b != null && a <= now && now < b
        } ?: packs.lastOrNull() ?: JsonObject(emptyMap())
        var (start, end) = DataAllowance.month(now)
        val a = KeyedHTTP.time(k["StartTime"]); val b = KeyedHTTP.time(k["EndTime"])
        if (a != null && b != null && b > a) { start = a; end = b }
        val gb = Math.rint((CloudJSON.num(k["TrafficPackageTotal"]) ?: 0.0) / DataAllowance.gib)
        if (!(gb > 0)) return null
        val out = (CloudJSON.num(k["TrafficUsed"]) ?: 0.0).toLong()
        val rate = out / maxOf((now.epochSecond - start.epochSecond) / 3600.0, 1.0)
        return DataAllowance(allowanceGB = gb, inBytes = 0, outBytes = out, rate = rate.toLong(), monthEnd = end, updated = now, outOnly = true)
    }

    /**
     * DescribeFirewallRules {InstanceId, Limit}: FirewallRuleSet[] (Protocol TCP|UDP|ICMP|ALL, Port "ALL", "22", "22,443"
     * or "8000-8100", CidrBlock, Action ACCEPT|DROP, FirewallRuleDescription). Only the rules that let TCP or UDP in
     * count: a DROP rule lets nothing in. A rule VPN Sync added is one for one protocol and one port or range, with a
     * description that starts "VPN Sync"; its `ids` hold the rule whole, as listed, which is how DeleteFirewallRules
     * names it. An answer without the list isn't a firewall without rules.
     */
    override suspend fun firewalls(): List<CloudFirewall> {
        val (region, inst) = target
        val set = CloudJSON.pages(0) { offset ->
            val j = http.call(region, "DescribeFirewallRules", jsonObjectOf("InstanceId" to inst, "Offset" to offset, "Limit" to 100))
            val items = j["FirewallRuleSet"].objects ?: throw unreadable
            val total = j["TotalCount"].int ?: 0
            Pair(items, if (items.isNotEmpty() && offset + items.size < total) offset + items.size else null)
        }
        val rules = mutableListOf<PortRule>()
        for (r in set) {
            if ((r["Action"].str ?: "ACCEPT").uppercase() != "ACCEPT") continue
            val protocol = (r["Protocol"].str ?: "").uppercase()
            val ports = (r["Port"].str?.ifEmpty { null } ?: "ALL").split(",")
            val note = r["FirewallRuleDescription"].str
            val ours = FirewallPlan.isOurs(note) && (protocol == "TCP" || protocol == "UDP") && ports.size == 1
            val whole = if (ours) jsonOf(keep.mapNotNull { k -> r[k].str?.let { k to it } }.toMap()).toString() else null
            // (a rule for IPv6 addresses only has them in Ipv6CidrBlock, and no CidrBlock)
            val from = r["CidrBlock"].str?.ifEmpty { null } ?: r["Ipv6CidrBlock"].str ?: ""
            rules += keyedPortRules(inst, protocol, ports, from, ours, whole, unreadable)
        }
        return listOf(CloudFirewall(inst, inst, emptyList(), rules))
    }

    /**
     * CreateFirewallRules {InstanceId, FirewallRules: [{Protocol, Port, CidrBlock, Action: ACCEPT, FirewallRuleDescription}]}:
     * one rule for each of the rule's sources (none: everyone, 0.0.0.0/0, which says IPv6 too), the description the note
     * cut to 64 characters. Every source is checked before the request is sent.
     */
    override suspend fun open(rule: PortRule, firewall: CloudFirewall, note: String) {
        val (region, inst) = target
        if (firewall.id != inst) throw unreadable
        val protocol = keyedProtocol(rule, unreadable)
        val port = CloudJSON.portText(rule)
        val rules = keyedSources(rule, unreadable).map {
            mapOf("Protocol" to protocol, "Port" to port, "CidrBlock" to it, "Action" to "ACCEPT", "FirewallRuleDescription" to note.take(64))
        }
        http.call(region, "CreateFirewallRules", jsonObjectOf("InstanceId" to inst, "FirewallRules" to rules))
    }

    /**
     * DeleteFirewallRules {InstanceId, FirewallRules}: the rule named whole, as it was listed (Tencent deletes the rules
     * that match). Only a rule VPN Sync added, for this very port, and of the shape it listed it in.
     */
    override suspend fun close(rule: PortRule, firewall: CloudFirewall) {
        val (region, inst) = target
        if (firewall.id != inst) throw unreadable
        val protocol = keyedProtocol(rule, unreadable)
        val named = rule.ids
        if (named.isNullOrEmpty()) throw unreadable
        val rules = named.map { text ->
            val o = CloudHTTP.parseObject(text.toByteArray()) ?: throw unreadable
            val whole = keep.mapNotNull { k -> o[k].str?.let { k to it } }.toMap()
            if (whole["Protocol"] != protocol || whole["Port"]?.let { portShape.matches(it) && CloudJSON.span(it) == Pair(rule.fromPort, rule.toPort) } != true ||
                (whole["Action"] ?: "ACCEPT") != "ACCEPT" || !FirewallPlan.isOurs(whole["FirewallRuleDescription"]) ||
                !KeyedHTTP.isCIDR(whole["CidrBlock"] ?: "0.0.0.0/0")) throw unreadable
            whole
        }
        http.call(region, "DeleteFirewallRules", jsonObjectOf("InstanceId" to inst, "FirewallRules" to rules))
    }

    private companion object {
        /** What of a listed rule names it to DeleteFirewallRules. */
        val keep = listOf("Protocol", "Port", "CidrBlock", "Action", "FirewallRuleDescription")
        val portShape = Regex("[0-9]{1,5}(-[0-9]{1,5})?|ALL")
    }
}
