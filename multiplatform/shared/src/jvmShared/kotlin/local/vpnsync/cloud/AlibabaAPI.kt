package local.vpnsync.cloud

import java.time.Instant
import java.time.ZoneOffset
import java.time.ZonedDateTime
import kotlinx.serialization.json.JsonObject
import local.vpnsync.model.DataAllowance

// Alibaba Cloud Simple Application Server as CloudServer (CloudAPI.kt), the calls the phone needs, as `vpn-sync cloud`
// makes them (SWAS-OPEN 2020-06-01, www.alibabacloud.com/help/en/simple-application-server). Every request goes through
// KeyedHTTP (KeyedAPI.kt): POST to swas.<region>.aliyuncs.com with the parameters in the query and no body, signed with
// ACS3-HMAC-SHA256, so the secret is only ever the signature's key. The server's id is REGION:ID (ap-southeast-1:
// 3a658ca270df4df39f22e289b338cb21). A server has one firewall, its own: its id is the instance's.

class AlibabaServer(
    val id: String,
    val key: APIKeyPair,
    val transport: CloudTransport = KtorTransport(),
    /** Seconds to wait after a rate limit (the tests make it 0). */
    val retryWait: Double = 2.0,
) : CloudServer {
    override val provider: CloudProvider get() = CloudProvider.alibaba

    private val http get() = KeyedHTTP(CloudProvider.alibaba, key, transport, retryWait)
    private val unreadable get() = CloudError.Unreadable(CloudProvider.alibaba)

    /** The region and the instance, each of the shape Alibaba gives it: they go into a host name and a request. */
    private val target: Pair<String, String> get() = provider.regionAndID(id) ?: throw unreadable

    /** ListInstances {RegionId, InstanceIds}: Instances[] (InstanceId, Status, PublicIpAddress, CreationTime, …). */
    private suspend fun instance(): JsonObject {
        val (region, inst) = target
        val list = http.call(region, "ListInstances", jsonObjectOf("RegionId" to region, "InstanceIds" to KeyedHTTP.one(inst)))["Instances"].objects ?: throw unreadable
        return list.firstOrNull { it["InstanceId"].str == inst } ?: throw CloudError.NotFound(provider, "no instance $inst in $region")
    }

    override suspend fun state(): CloudInstance {
        val i = instance()
        val raw = i["Status"].str ?: "unknown"
        val st = when (raw) {
            "Running" -> "running"
            "Stopped" -> "stopped"
            "Stopping" -> "stopping"
            "Starting", "Pending" -> "pending"
            else -> raw.lowercase()
        }
        return CloudInstance(st, i["PublicIpAddress"].str?.takeIf { it.isNotEmpty() }, true)
    }

    /** StopInstance {RegionId, InstanceId} */
    override suspend fun stop() { val (r, i) = target; http.call(r, "StopInstance", jsonObjectOf("RegionId" to r, "InstanceId" to i)) }
    /** StartInstance {RegionId, InstanceId} */
    override suspend fun start() { val (r, i) = target; http.call(r, "StartInstance", jsonObjectOf("RegionId" to r, "InstanceId" to i)) }

    /**
     * ListInstancesTrafficPackages {RegionId, InstanceIds}: InstanceTrafficPackageUsages[] (InstanceId, TrafficUsed,
     * TrafficPackageTotal, TrafficOverflow, in bytes, for the current monthly cycle, which has no dates of its own: it
     * runs from the day of the month the instance was made on, as ListInstances' CreationTime says). Only data out counts.
     */
    override suspend fun allowance(now: Instant): DataAllowance? {
        val (region, inst) = target
        val made = KeyedHTTP.time(instance()["CreationTime"])
        val usages = http.call(region, "ListInstancesTrafficPackages", jsonObjectOf("RegionId" to region, "InstanceIds" to KeyedHTTP.one(inst)))["InstanceTrafficPackageUsages"].objects
            ?: throw unreadable
        val k = usages.firstOrNull { it["InstanceId"].str == inst } ?: JsonObject(emptyMap())
        var (start, end) = DataAllowance.month(now)
        if (made != null) { val m = cycle(made, now); start = m.first; end = m.second }
        val gb = Math.rint((CloudJSON.num(k["TrafficPackageTotal"]) ?: 0.0) / DataAllowance.gib)
        if (!(gb > 0)) return null
        val out = (CloudJSON.num(k["TrafficUsed"]) ?: 0.0).toLong()
        val rate = out / maxOf((now.epochSecond - start.epochSecond) / 3600.0, 1.0)
        return DataAllowance(allowanceGB = gb, inBytes = 0, outBytes = out, rate = rate.toLong(), monthEnd = end, updated = now, outOnly = true)
    }

    /** The month this moment is in, from the day of the month (and time of day) the server was made on, in a short month its last day. */
    private fun cycle(made: Instant, now: Instant): Pair<Instant, Instant> {
        val m = made.atZone(ZoneOffset.UTC)
        fun turn(year: Int, month: Int): ZonedDateTime {
            val first = ZonedDateTime.of(year, month, 1, m.hour, m.minute, 0, 0, ZoneOffset.UTC)
            return first.withDayOfMonth(minOf(m.dayOfMonth, first.toLocalDate().lengthOfMonth()))
        }
        val n = now.atZone(ZoneOffset.UTC)
        var s = turn(n.year, n.monthValue)
        if (s.toInstant() > now) s = turn(n.year - (if (n.monthValue == 1) 1 else 0), if (n.monthValue == 1) 12 else n.monthValue - 1)
        val e = turn(s.year + (if (s.monthValue == 12) 1 else 0), if (s.monthValue == 12) 1 else s.monthValue + 1)
        return Pair(s.toInstant(), e.toInstant())
    }

    /**
     * ListFirewallRules {RegionId, InstanceId, PageSize}, page after page: FirewallRules[] (RuleId, RuleProtocol TCP|UDP|
     * TCP+UDP|ICMP, Port "22", "3306/3306" or "1/65535", SourceCidrIp, Policy accept|drop, Remark). Only the rules that
     * let TCP or UDP in count: a drop rule lets nothing in. A rule VPN Sync added is one for one protocol, with a remark
     * that starts "VPN Sync"; its RuleId (32 hex, checked: it goes into DeleteFirewallRule) is its `ids`.
     */
    override suspend fun firewalls(): List<CloudFirewall> {
        val (region, inst) = target
        val rules = mutableListOf<PortRule>()
        var page = 1
        while (true) {
            val req = linkedMapOf<String, Any?>("RegionId" to region, "InstanceId" to inst, "PageSize" to 100)
            if (page > 1) req["PageNumber"] = page
            val set = http.call(region, "ListFirewallRules", jsonObjectOf(*req.toList().toTypedArray()))["FirewallRules"].objects ?: throw unreadable
            for (r in set) {
                if ((r["Policy"].str ?: "accept").lowercase() != "accept") continue
                val protocol = (r["RuleProtocol"].str ?: "").uppercase()
                val ours = FirewallPlan.isOurs(r["Remark"].str) && (protocol == "TCP" || protocol == "UDP")
                val rid = r["RuleId"].str
                if (ours && (rid == null || !ruleID.matches(rid))) throw unreadable
                rules += keyedPortRules(inst, protocol, listOf(r["Port"].str ?: ""), r["SourceCidrIp"].str ?: "", ours, rid, unreadable)
            }
            if (set.size < 100 || ++page > 20) break
        }
        return listOf(CloudFirewall(inst, inst, emptyList(), rules))
    }

    /**
     * CreateFirewallRules {RegionId, InstanceId, FirewallRules}: the rules as one JSON text, each {RuleProtocol, Port
     * ("51820" or "8000/8100"), SourceCidrIp, Remark}: one for each of the rule's sources (none: everyone, 0.0.0.0/0,
     * which says IPv6 too), the remark the note. Every source is checked before the request is sent.
     */
    override suspend fun open(rule: PortRule, firewall: CloudFirewall, note: String) {
        val (region, inst) = target
        if (firewall.id != inst) throw unreadable
        val protocol = keyedProtocol(rule, unreadable)
        val port = CloudJSON.portText(rule, "/")
        val rules = keyedSources(rule, unreadable).map { mapOf("RuleProtocol" to protocol, "Port" to port, "SourceCidrIp" to it, "Remark" to note.take(64)) }
        http.call(region, "CreateFirewallRules", jsonObjectOf("RegionId" to region, "InstanceId" to inst, "FirewallRules" to rules))
    }

    /** DeleteFirewallRule {RegionId, InstanceId, RuleId} for the rule's id (32 hex, checked). */
    override suspend fun close(rule: PortRule, firewall: CloudFirewall) {
        val (region, inst) = target
        if (firewall.id != inst) throw unreadable
        val named = rule.ids
        if (named.isNullOrEmpty() || !named.all { ruleID.matches(it) }) throw unreadable
        for (rid in named) http.call(region, "DeleteFirewallRule", jsonObjectOf("RegionId" to region, "InstanceId" to inst, "RuleId" to rid))
    }

    private companion object {
        val ruleID = Regex("[0-9a-f]{32}")
    }
}
