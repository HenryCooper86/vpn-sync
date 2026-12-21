package local.vpnsync.cloud

import java.time.Instant
import kotlin.test.Test
import local.vpnsync.model.DataAllowance
import local.vpnsync.model.ModelTest
import local.vpnsync.model.ServerPort

/** Alibaba Cloud Simple Application Server as CloudServer, against the stand-in (nothing is ever sent to the real one); mirrors tests/test_cli.py's Alibaba parts. */
class AlibabaTest : ModelTest() {
    private val key = alibabaKey
    private val region = "ap-southeast-1"
    private val iid = "3a658ca270df4df39f22e289b338cb21"
    private val id = "$region:$iid"
    private val provider = CloudProvider.alibaba
    private fun make(s: KeyedStub) = AlibabaServer(id, key, s, 0.0)
    private fun stub(vararg t: Pair<String, Pair<Int, String>>) = KeyedStub(t.associate { it.first to listOf(it.second) }, key)
    private fun al(inside: Map<String, Any?> = emptyMap()): Pair<Int, String> = 200 to j(inside + ("RequestId" to "r-1"))
    private fun alError(status: Int, code: String, msg: String = "something"): Pair<Int, String> = status to j(mapOf("Code" to code, "Message" to msg, "RequestId" to "r-1"))
    private fun inst(status: String = "Running", ip: String? = "203.0.113.7", id: String = iid, made: String = "2026-03-09T04:00:00Z"): Map<String, Any?> =
        mapOf("InstanceId" to id, "InstanceName" to "tokyo", "Status" to status, "PublicIpAddress" to ip, "RegionId" to region, "CreationTime" to made)
    private fun one(status: String = "Running", ip: String? = "203.0.113.7") = al(mapOf("TotalCount" to 1, "Instances" to listOf(inst(status, ip))))
    private val ids = canon("""["$iid"]""")

    @Test fun signaturesAreTheOnesTheProviderPublishes() {
        // the V3 signature page: RunInstances of ECS at 2023-10-26T10:22:32Z, its key and nonce (the page's key is shorter
        // than what the apps take, so it is made past the shape)
        val page = KeyedSign.alibaba("ecs.cn-shanghai.aliyuncs.com", "RunInstances",
            mapOf("RegionId" to "cn-shanghai", "ImageId" to "win2019_1809_x64_dtc_zh-cn_40G_alibase_20230811.vhd"),
            APIKeyPair("YourAccessKeyId", "YourAccessKeySecret"), 1698315752, "3156853299f313e23d1673dc12e1703d", "2014-05-26")
        check("Alibaba: the published signature", page.headers["Authorization"],
            "ACS3-HMAC-SHA256 Credential=YourAccessKeyId,SignedHeaders=host;x-acs-action;x-acs-content-sha256;x-acs-date;x-acs-signature-nonce;x-acs-version," +
                "Signature=06563a9e1b43f5dfe96b81484da74bceab24a1d853912eee15083a6f0f3283c0")
        check("Alibaba: the address, with its parameters sorted, and no body", listOf(page.url, page.body),
            listOf("https://ecs.cn-shanghai.aliyuncs.com/?ImageId=win2019_1809_x64_dtc_zh-cn_40G_alibase_20230811.vhd&RegionId=cn-shanghai", null))
        check("Alibaba: no Content-Type, and no host header", page.headers.keys.map { it.lowercase() }.filter { it == "content-type" || it == "host" }, emptyList<String>())
        check("Alibaba: its x-acs headers", page.headers.filterKeys { it.startsWith("x-acs-") }.toSortedMap(),
            sortedMapOf("x-acs-action" to "RunInstances", "x-acs-content-sha256" to "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855",
                "x-acs-date" to "2023-10-26T10:22:32Z", "x-acs-signature-nonce" to "3156853299f313e23d1673dc12e1703d", "x-acs-version" to "2014-05-26"))
        check("Alibaba: the secret isn't in what is sent", (page.headers.values + page.url).any { it.contains("YourAccessKeySecret") }, false)
        check("Alibaba: encoded as RFC 3986", KeyedSign.encode("a b*c~d-e_f.g/h:é"), "a%20b%2Ac~d-e_f.g%2Fh%3A%C3%A9")
    }

    @Test fun serversAreMadeFromAGoodIdAndAGoodKey() {
        val s = stub()
        check("made", CloudServers.make(provider, id, null, null, key.text, s) is AlibabaServer, true)
        check("a key of no shape", CloudServers.make(provider, id, null, null, "token", s), null)
        check("an id without its region", CloudServers.make(provider, iid, null, null, key.text, s), null)
        check("a Tencent id", CloudServers.make(provider, "$region:lhins-abc12345", null, null, key.text, s), null)
        check("an id in capitals", CloudServers.make(provider, "$region:${iid.uppercase()}", null, null, key.text, s), null)
        check("console", CloudProvider.alibaba.consoleURL(id, null), "https://swasnext.console.alibabacloud.com/servers/$region/$iid")
        check("console, a bad id", CloudProvider.alibaba.consoleURL("$region:../x", null), null)
    }

    @Test fun errorsOfTheProvider() {
        fun state(vararg answers: Pair<Int, String>): Pair<Result<CloudInstance>, KeyedStub> {
            val s = KeyedStub(mapOf("ListInstances" to answers.toList()), key)
            return Pair(go { make(s).state() }, s)
        }
        check("a wrong key", err(state(alError(404, "InvalidAccessKeyId.NotFound")).first), CloudError.Refused(provider))
        check("a wrong signature", err(state(alError(400, "SignatureDoesNotMatch")).first), CloudError.Refused(provider))
        check("a clock that is off", err(state(alError(400, "InvalidTimeStamp.Expired")).first), CloudError.Refused(provider))
        check("a key that may not", err(state(alError(403, "Forbidden.RAM", "no\nright")).first), CloudError.NotAllowed(provider, "Forbidden.RAM: no right"))
        check("not found", err(state(alError(404, "InvalidInstanceId.NotFound", "gone")).first), CloudError.NotFound(provider, "InvalidInstanceId.NotFound: gone"))
        check("another error, in its own words", err(state(alError(403, "IncorrectInstanceStatus", "wrong state")).first), CloudError.Api(provider, "IncorrectInstanceStatus: wrong state"))
        check("not JSON", err(state(502 to "<html>").first), CloudError.Api(provider, "HTTP 502"))
        check("200, and not JSON", err(state(200 to "<html>").first), CloudError.Unreadable(provider))
        check("a list in place of an object", err(state(200 to "[]").first), CloudError.Unreadable(provider))
        check("200 with nothing in it: no instances", err(state(200 to "{}").first), CloudError.Unreadable(provider))
        val (r, s) = state(alError(429, "Throttling.User"), one())
        check("a rate limit, then an answer", listOf(ok(r)?.state, s.reqs.size), listOf("running", 2))
        val (r3, s3) = state(alError(400, "Throttling.User"))
        check("a rate limit, still after waiting", listOf(err(r3), s3.reqs.size), listOf(CloudError.RateLimited(provider), 3))
        val (r4, _) = state(502 to "x", one())
        check("a 502 is not retried", err(r4), CloudError.Api(provider, "HTTP 502"))
        check("the message is shown", CloudError.Api(provider, "boom").errorDescription, "Alibaba Cloud: boom")
        val e = err(state(alError(400, "InvalidParameter", "bad ${key.secret} and ${key.id}:${key.secret}")).first)
        check("the secret is left out of an error", listOf(e?.message?.contains(key.secret), e?.toString()?.contains(key.secret)), listOf(false, false))
        s.clean("Alibaba errors"); s3.clean("Alibaba errors (3)")
    }

    @Test fun stateStopStart() {
        var s = stub("ListInstances" to one())
        check("Alibaba state", ok(go { make(s).state() }), CloudInstance("running", "203.0.113.7", true))
        val q = s.reqs.single()
        check("Alibaba state: where it goes", listOf(q.host, q.action, q.rawQuery != null, q.body), listOf("swas.$region.aliyuncs.com", "ListInstances", true, null))
        check("Alibaba state: its parameters are in the query", q.query, mapOf("InstanceIds" to "[\"$iid\"]", "RegionId" to region))
        check("Alibaba state: version and no content type", listOf(q.headers["x-acs-version"], q.headers.keys.any { it.equals("content-type", true) }), listOf("2020-06-01", false))
        check("Alibaba state: signed with the parameters in", q.headers["Authorization"]!!.contains("SignedHeaders=host;x-acs-action;x-acs-content-sha256;x-acs-date;x-acs-signature-nonce;x-acs-version,Signature="), true)
        for ((raw, word) in listOf("Stopped" to "stopped", "Stopping" to "stopping", "Starting" to "pending", "Pending" to "pending", "Resetting" to "resetting")) {
            s = stub("ListInstances" to one(raw)); check("Alibaba state: $raw", ok(go { make(s).state() })?.state, word)
        }
        s = stub("ListInstances" to one(ip = "")); check("Alibaba state: no address yet", ok(go { make(s).state() })?.ip, null)
        s = stub("ListInstances" to al(mapOf("Instances" to emptyList<Any>())))
        check("Alibaba state: no such instance", err(go { make(s).state() }), CloudError.NotFound(provider, "no instance $iid in $region"))
        s = stub("ListInstances" to al(mapOf("Instances" to listOf(inst(id = "f".repeat(32))))))
        check("Alibaba state: another instance is not it", err(go { make(s).state() }), CloudError.NotFound(provider, "no instance $iid in $region"))

        s = stub("StopInstance" to al(), "StartInstance" to al())
        ok(go { make(s).stop() }); ok(go { make(s).start() })
        check("Alibaba stop and start", s.reqs.map { Pair(it.action, it.query) }, listOf("StopInstance", "StartInstance").map { Pair(it, mapOf("InstanceId" to iid, "RegionId" to region)) })
        s.clean("Alibaba state, stop and start")
        for (bad in listOf("nowhere", "$region:", "$region:abc", "AP-SOUTHEAST-1:$iid", "$region:${iid.uppercase()}", "$region&x=1:$iid", "$region:$iid:x", "ap-southeast-1.evil.com/:$iid", "../:$iid")) {
            val z = stub("ListInstances" to one())
            check("Alibaba: a bad id is never sent ($bad)", listOf(err(go { AlibabaServer(bad, key, z).state() }), z.reqs.size), listOf(CloudError.Unreadable(provider), 0))
        }
    }

    private val gib = 1073741824L
    private fun usage(total: Long, used: Long, over: Long = 0, who: String = iid) =
        al(mapOf("InstanceTrafficPackageUsages" to listOf(mapOf("InstanceId" to who, "TrafficUsed" to used, "TrafficPackageTotal" to total, "TrafficPackageRemaining" to total - used, "TrafficOverflow" to over))))

    @Test fun allowance() {
        var s = stub("ListInstances" to al(mapOf("Instances" to listOf(inst()))), "ListInstancesTrafficPackages" to usage(400 * gib, 40 * gib))
        val a = ok(go { make(s).allowance(now) })!!
        check("Alibaba allowance: its totals, only data out", listOf(a.allowanceGB, a.inBytes, a.outBytes, a.used, a.outOnly), listOf(400.0, 0L, 40 * gib, 40 * gib, true))
        check("Alibaba allowance: its month runs from the day it was made, to the same moment next month", a.monthEnd.toString(), "2027-01-09T04:00:00Z")
        check("Alibaba allowance: the rate since the month began", a.rate, 40 * gib / 32)        // Dec 9 04:00 to Dec 10 12:00: 32 hours
        check("Alibaba allowance: what it asked", s.reqs.map { Pair(it.action, it.query) },
            listOf(Pair("ListInstances", mapOf("InstanceIds" to "[\"$iid\"]", "RegionId" to region)), Pair("ListInstancesTrafficPackages", mapOf("InstanceIds" to "[\"$iid\"]", "RegionId" to region))))
        fun end(made: String, at: String): String? {
            val z = stub("ListInstances" to al(mapOf("Instances" to listOf(inst(made = made)))), "ListInstancesTrafficPackages" to usage(gib, 1))
            return ok(go { make(z).allowance(Instant.parse(at)) })?.monthEnd?.toString()
        }
        check("Alibaba allowance: before the day, the month before began", end("2026-03-09T04:00:00Z", "2026-12-05T00:00:00Z"), "2026-12-09T04:00:00Z")
        check("Alibaba allowance: in January, the year before", end("2026-03-09T04:00:00Z", "2027-01-05T00:00:00Z"), "2027-01-09T04:00:00Z")
        check("Alibaba allowance: made on the 31st, a short month ends on its last day", end("2026-01-31T10:30:00Z", "2026-02-15T00:00:00Z"), "2026-02-28T10:30:00Z")
        check("Alibaba allowance: and then the next", end("2026-01-31T10:30:00Z", "2026-03-15T00:00:00Z"), "2026-03-31T10:30:00Z")
        s = stub("ListInstances" to al(mapOf("Instances" to listOf(inst(made = "soon")))), "ListInstancesTrafficPackages" to usage(gib, 1))
        check("Alibaba allowance: no date, the calendar month", ok(go { make(s).allowance(now) })?.monthEnd, DataAllowance.month(now).second)
        s = stub("ListInstances" to al(mapOf("Instances" to listOf(inst()))), "ListInstancesTrafficPackages" to usage(gib, 1, who = "f".repeat(32)))
        check("Alibaba allowance: another instance's isn't it", ok(go { make(s).allowance(now) }), null)
        s = stub("ListInstances" to al(mapOf("Instances" to listOf(inst()))), "ListInstancesTrafficPackages" to usage(0, 0))
        check("Alibaba allowance: none (a plan with no fixed traffic)", ok(go { make(s).allowance(now) }), null)
        s = stub("ListInstances" to al(mapOf("Instances" to listOf(inst()))), "ListInstancesTrafficPackages" to al())
        check("Alibaba allowance: no list", err(go { make(s).allowance(now) }), CloudError.Unreadable(provider))
        s.clean("Alibaba allowance")
    }

    private fun rid(n: Int) = "%032x".format(n)
    private fun rule(n: Int, proto: String, port: String, note: String = "", from: String? = "0.0.0.0/0", policy: String = "accept") =
        mapOf("RuleId" to rid(n), "RuleProtocol" to proto, "Port" to port, "SourceCidrIp" to from, "Policy" to policy, "Remark" to note, "InstanceId" to iid)
    private fun rules(vararg r: Map<String, Any?>) = al(mapOf("TotalCount" to r.size, "FirewallRules" to r.toList()))

    @Test fun firewalls() {
        val s = stub("ListFirewallRules" to rules(rule(1, "TCP", "22"), rule(2, "TCP", "443/443", "web"), rule(3, "UDP", "51820", "VPN Sync: WireGuard"),
            rule(4, "TCP", "8000/8100", "VPN Sync: Reality", "198.51.100.0/24"), rule(5, "ICMP", "-1/-1", "ping"), rule(6, "TCP+UDP", "1/65535", "everything"),
            rule(7, "TCP", "9", "", "0.0.0.0/0", "drop"), rule(8, "TCP+UDP", "53", "VPN Sync: both")))
        val fws = ok(go { make(s).firewalls() })!!
        check("Alibaba firewalls: the request", s.reqs.map { Pair(it.action, it.query) }, listOf(Pair("ListFirewallRules", mapOf("InstanceId" to iid, "PageSize" to "100", "RegionId" to region))))
        check("Alibaba firewalls: one, the instance's own, guarding no other", fws.map { Triple(it.id, it.name, it.others) }, listOf(Triple(iid, iid, emptyList<String>())))
        val rs = fws.single().rules
        check("Alibaba firewalls: the rules that let TCP or UDP in", rs.map { "${it.protocol} ${it.fromPort}-${it.toPort}" },
            listOf("tcp 22-22", "tcp 443-443", "udp 51820-51820", "tcp 8000-8100", "tcp 1-65535", "udp 1-65535", "tcp 53-53", "udp 53-53"))
        check("Alibaba firewalls: ours is one for one protocol, which says so", rs.map { it.ours }, listOf(false, false, true, true, false, false, false, false))
        check("Alibaba firewalls: the id of ours, for closing", rs.map { it.ids }, listOf(null, null, listOf(rid(3)), listOf(rid(4)), null, null, null, null))
        check("Alibaba firewalls: everyone, IPv4 and IPv6; some addresses", listOf(rs[0].cidrs, rs[0].ipv6Cidrs, rs[3].cidrs, rs[3].ipv6Cidrs), listOf(listOf("0.0.0.0/0"), listOf("::/0"), listOf("198.51.100.0/24"), emptyList<String>()))
        check("Alibaba firewalls: admits", listOf(rs[5].admits(ServerPort("wireguard", "udp", 51820)), rs[3].admits(ServerPort("reality", "tcp", 8000))), listOf(true, false))
        s.clean("Alibaba firewalls")
        check("Alibaba firewalls: empty", ok(go { make(stub("ListFirewallRules" to rules())).firewalls() })?.single()?.rules, emptyList<PortRule>())
        check("Alibaba firewalls: no list", err(go { make(stub("ListFirewallRules" to al())).firewalls() }), CloudError.Unreadable(provider))
        check("Alibaba firewalls: a port that isn't one", err(go { make(stub("ListFirewallRules" to rules(rule(1, "TCP", "x")))).firewalls() }), CloudError.Unreadable(provider))
        check("Alibaba firewalls: an id of ours that isn't 32 hex", err(go { make(stub("ListFirewallRules" to rules(rule(1, "UDP", "51820", "VPN Sync") + ("RuleId" to "../x")))).firewalls() }), CloudError.Unreadable(provider))
        // more than a page: the next is asked for
        val page1 = rules(*(1..100).map { rule(it, "TCP", "${1000 + it}") }.toTypedArray())
        val paged = KeyedStub(mapOf("ListFirewallRules" to listOf(page1, rules(rule(200, "UDP", "51820", "VPN Sync: WireGuard")))), key)
        val all = ok(go { make(paged).firewalls() })?.single()?.rules
        check("Alibaba firewalls: pages", listOf(all?.size, paged.reqs.map { it.query["PageNumber"] }), listOf(101, listOf(null, "2")))
    }

    @Test fun openAndClose() {
        val fw = CloudFirewall(iid, iid, emptyList(), emptyList())
        val wg = ServerPort("wireguard", "udp", 51820)
        var s = stub("CreateFirewallRules" to al())
        ok(go { make(s).open(FirewallPlan.newRule(wg, provider, listOf(fw), fw), fw, FirewallPlan.note("wireguard")) })
        check("Alibaba open: one rule, for everyone", s.reqs.map { Pair(it.action, it.params) },
            listOf(Pair("CreateFirewallRules", canon("""{"InstanceId":"$iid","RegionId":"$region","FirewallRules":[{"RuleProtocol":"UDP","Port":"51820","SourceCidrIp":"0.0.0.0/0","Remark":"VPN Sync: WireGuard"}]}"""))))
        check("Alibaba open: no body", s.reqs.single().body, null)
        s = stub("CreateFirewallRules" to al())
        ok(go { make(s).open(PortRule(8000, 8100, "tcp", listOf("198.51.100.0/24"), emptyList()), fw, "VPN Sync: Reality") })
        check("Alibaba open: a range is a/b, a source its own", s.reqs.single().params,
            canon("""{"InstanceId":"$iid","RegionId":"$region","FirewallRules":[{"RuleProtocol":"TCP","Port":"8000/8100","SourceCidrIp":"198.51.100.0/24","Remark":"VPN Sync: Reality"}]}"""))
        for (bad in listOf(PortRule(1, 1, "icmp", null, null), PortRule(0, 0, "tcp", null, null), PortRule(1, 70000, "tcp", null, null), PortRule(22, 22, "tcp", listOf("1.2.3.4/32&x=1"), null))) {
            s = stub("CreateFirewallRules" to al())
            check("Alibaba open: refused before it is sent: $bad", listOf(err(go { make(s).open(bad, fw, "x") }), s.reqs.size), listOf(CloudError.Unreadable(provider), 0))
        }
        check("Alibaba open: not another firewall", err(go { make(stub("CreateFirewallRules" to al())).open(PortRule(443, 443, "tcp", null, null), CloudFirewall("f".repeat(32), "x", emptyList(), emptyList()), "x") }), CloudError.Unreadable(provider))

        val listed = stub("ListFirewallRules" to rules(rule(1, "UDP", "51820", "VPN Sync: WireGuard"), rule(2, "UDP", "51820", "mine"), rule(3, "TCP", "22")))
        val mine = ok(go { make(listed).firewalls() })!!.single()
        val closable = FirewallPlan.closable(wg, provider, listOf(mine))
        check("Alibaba close: only the rule VPN Sync added", closable.map { it.rule.ids }, listOf(listOf(rid(1))))
        s = stub("DeleteFirewallRule" to al())
        ok(go { make(s).close(closable.single().rule, mine) })
        check("Alibaba close: by its id", s.reqs.map { Pair(it.action, it.query) }, listOf(Pair("DeleteFirewallRule", mapOf("InstanceId" to iid, "RegionId" to region, "RuleId" to rid(1)))))
        val real = closable.single().rule
        for ((name, bad) in listOf("no id" to real.copy(ids = null), "an id that isn't 32 hex" to real.copy(ids = listOf("../x")), "capitals" to real.copy(ids = listOf(rid(1).uppercase().replace('0', 'A'))),
            "an id with more in it" to real.copy(ids = listOf(rid(1) + "&RuleId=x")), "one good and one bad" to real.copy(ids = listOf(rid(1), "x")))) {
            s = stub("DeleteFirewallRule" to al())
            check("Alibaba close: refused before it is sent: $name", listOf(err(go { make(s).close(bad, mine) }), s.reqs.size), listOf(CloudError.Unreadable(provider), 0))
        }
        check("Alibaba close: not another firewall", err(go { make(stub("DeleteFirewallRule" to al())).close(real, CloudFirewall("f".repeat(32), "x", emptyList(), emptyList())) }), CloudError.Unreadable(provider))
        listed.clean("Alibaba firewall listing")
    }

    @Test fun theSecretIsNeverSentButAsASignature() {
        val s = stub("ListInstances" to al(mapOf("Instances" to listOf(inst()))), "StopInstance" to al(), "StartInstance" to al(), "ListInstancesTrafficPackages" to usage(gib, 1),
            "ListFirewallRules" to rules(rule(1, "UDP", "51820", "VPN Sync: WireGuard")), "CreateFirewallRules" to al(), "DeleteFirewallRule" to al())
        val c = make(s)
        val fw = ok(go {
            c.state(); c.stop(); c.start(); c.allowance(now)
            val f = c.firewalls().single()
            c.open(PortRule(443, 443, "tcp", null, null), f, "VPN Sync: Reality")
            c.close(f.rules.single(), f)
            f
        })
        check("every call went through", fw?.id, iid)
        check("eight requests", s.reqs.size, 8)
        check("nothing but the signature of the key", s.reqs.all { r -> (r.headers.values + listOf(r.body ?: "", r.rawQuery ?: "")).none { it.contains(key.secret) } }, true)
        check("each has its own nonce", s.reqs.map { it.headers["x-acs-signature-nonce"] }.toSet().size, 8)
        check("each is signed with the key's id", s.reqs.all { it.headers["Authorization"]!!.startsWith("ACS3-HMAC-SHA256 Credential=${key.id},") }, true)
        s.clean("Alibaba")
    }
}
