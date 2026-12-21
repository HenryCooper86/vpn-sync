package local.vpnsync.cloud

import kotlin.test.Test
import kotlinx.serialization.json.JsonObject
import local.vpnsync.model.ModelTest
import local.vpnsync.model.ServerPort

/** Tencent Cloud Lighthouse as CloudServer, against the stand-in (nothing is ever sent to the real one); mirrors tests/test_cli.py's Tencent parts. */
class TencentTest : ModelTest() {
    private val key = tencentKey
    private val region = "ap-singapore"
    private val iid = "lhins-abc12345"
    private val id = "$region:$iid"
    private val provider = CloudProvider.tencent
    private fun make(s: KeyedStub) = TencentServer(id, key, s, 0.0)
    private fun stub(vararg t: Pair<String, Pair<Int, String>>) = KeyedStub(t.associate { it.first to listOf(it.second) }, key)
    private fun inst(state: String = "RUNNING", ip: String? = "203.0.113.7", id: String = iid): Map<String, Any?> =
        mapOf("InstanceId" to id, "InstanceName" to "tokyo", "InstanceState" to state, "PublicAddresses" to (if (ip == null) null else listOf(ip)), "Zone" to "ap-singapore-1")
    private fun one(state: String = "RUNNING", ip: String? = "203.0.113.7") = tc(mapOf("TotalCount" to 1, "InstanceSet" to listOf(inst(state, ip))))
    private val fwKey = "DescribeFirewallRules"

    @Test fun signaturesAreTheOnesTheProviderPublishes() {
        // the signature v3 page's example: its request (written there with spaces) and time (the page's own key isn't written here, as GitHub's secret scanning takes it for a real one: its published signature (72e4…5168) was reproduced with it, and this is the same request's with a key of ours)
        val body = """{"Limit": 1, "Filters": [{"Values": ["\u672a\u547d\u540d"], "Name": "instance-name"}]}"""
        val k = APIKeyPair.parse("VPNSYNCTESTKEYID0000000001:TestSecretKey0000000000000000000001")!!
        val r = KeyedSign.tencent("cvm.tencentcloudapi.com", "ap-guangzhou", "DescribeInstances", body, k, 1551113065)
        check("Tencent: the signature of its page's request", r.headers["Authorization"],
            "TC3-HMAC-SHA256 Credential=VPNSYNCTESTKEYID0000000001/2019-02-25/cvm/tc3_request, SignedHeaders=content-type;host, " +
                "Signature=8d299437e29f0f85bf51e77173304d2d90c89560c5cc0b19635547364fc4cab0")
        check("Tencent: the address and body", listOf(r.url, r.body?.decodeToString()), listOf("https://cvm.tencentcloudapi.com/", body))
        check("Tencent: its headers", listOf(r.headers["X-TC-Timestamp"], r.headers["X-TC-Action"], r.headers["X-TC-Region"], r.headers["X-TC-Version"], r.headers["Content-Type"]),
            listOf("1551113065", "DescribeInstances", "ap-guangzhou", "2020-03-24", "application/json; charset=utf-8"))
        check("Tencent: the secret isn't in what is sent", r.headers.values.any { it.contains("TestSecretKey0000000000000000000001") }, false)
        check("Tencent: no region, no header", KeyedSign.tencent("lighthouse.tencentcloudapi.com", "", "DescribeRegions", "{}", k, 1).headers.containsKey("X-TC-Region"), false)
    }

    @Test fun keyPairs() {
        check("a key pair", APIKeyPair.parse("VPNSYNCTESTKEYID0000000001:TestSecretKey0000000000000000000001")?.id, "VPNSYNCTESTKEYID0000000001")
        for (bad in listOf("", "x", "VPNSYNCTESTKEYID0000000001", "short:TestSecretKey0000000000000000000001", "VPNSYNCTESTKEYID0000000001:short",
            "VPNSYNCTESTKEYID0000000001:TestSecretKey0000000000000000000001\n", "VPNSYNCTESTKEYID0000000001:with spaces in it and \"quotes\" 1234", "AKID z8krbsJ5yKBZQpn74WFkmLPx3EXAMPLE:TestSecretKey0000000000000000000001")) {
            check("not a key pair: $bad", APIKeyPair.parse(bad), null)
        }
        check("its text never has the secret", tencentKey.toString().contains(tencentKey.secret), false)
    }

    @Test fun serversAreMadeFromAGoodIdAndAGoodKey() {
        val s = stub()
        check("made", CloudServers.make(provider, id, null, null, key.text, s) is TencentServer, true)
        check("a key of no shape", CloudServers.make(provider, id, null, null, "just-a-token", s), null)
        check("no key", CloudServers.make(provider, id, null, null, null, s), null)
        check("an id without its region", CloudServers.make(provider, iid, null, null, key.text, s), null)
        check("another provider's id", CloudServers.make(provider, "$region:${"a".repeat(32)}", null, null, key.text, s), null)
        check("a region of no shape", CloudServers.make(provider, "Not/A-Region:$iid", null, null, key.text, s), null)
        check("Huawei has its own", CloudServers.make(CloudProvider.huawei, "$region:cb676a46-66fd-4dfb-b839-443f2e6c0b60", null, null, key.text, s) is HuaweiServer, true)
    }

    @Test fun errorsOfTheProvider() {
        fun state(vararg answers: Pair<Int, String>): Pair<Result<CloudInstance>, KeyedStub> {
            val s = KeyedStub(mapOf("DescribeInstances" to answers.toList()), key)
            return Pair(go { make(s).state() }, s)
        }
        check("a wrong key", err(state(tcError("AuthFailure.SecretIdNotFound")).first), CloudError.Refused(provider))
        check("a wrong signature", err(state(tcError("AuthFailure.SignatureFailure")).first), CloudError.Refused(provider))
        check("a key that may not", err(state(tcError("AuthFailure.UnauthorizedOperation", "no\nright")).first), CloudError.NotAllowed(provider, "AuthFailure.UnauthorizedOperation: no right"))
        check("a key that may not (2)", err(state(tcError("UnauthorizedOperation.NoPermission", "x")).first), CloudError.NotAllowed(provider, "UnauthorizedOperation.NoPermission: x"))
        check("not found", err(state(tcError("ResourceNotFound.InstanceIdNotFound", "gone")).first), CloudError.NotFound(provider, "ResourceNotFound.InstanceIdNotFound: gone"))
        check("another error, in its own words", err(state(tcError("InternalError", "boom")).first), CloudError.Api(provider, "InternalError: boom"))
        check("an error with nothing said", err(state(tcError("InternalError", "")).first), CloudError.Api(provider, "InternalError"))
        check("not JSON", err(state(502 to "<html>").first), CloudError.Api(provider, "HTTP 502"))
        check("200, and not JSON", err(state(200 to "<html>").first), CloudError.Unreadable(provider))
        check("200 without its Response", err(state(200 to "{}").first), CloudError.Unreadable(provider))
        check("a list in place of an object", err(state(200 to "[]").first), CloudError.Unreadable(provider))
        val (r, s) = state(tcError("RequestLimitExceeded.UinLimitExceeded"), one())
        check("a rate limit, then an answer", listOf(ok(r)?.state, s.reqs.size), listOf("running", 2))
        val (r3, s3) = state(tcError("RequestLimitExceeded"))
        check("a rate limit, still after waiting", listOf(err(r3), s3.reqs.size), listOf(CloudError.RateLimited(provider), 3))
        val (rb, sb) = state(tcError("UnsupportedOperation.LatestOperationUnfinished", "wait"))
        check("busy, still after waiting", listOf(err(rb), sb.reqs.size), listOf(CloudError.Api(provider, "UnsupportedOperation.LatestOperationUnfinished: wait"), 3))
        check("the message is shown", CloudError.Api(provider, "boom").errorDescription, "Tencent Cloud: boom")
        // a provider that repeats the key back isn't repeated here
        val e = err(state(tcError("InvalidParameter", "bad ${key.secret} and ${key.id}:${key.secret}")).first)
        check("the secret is left out of an error", listOf(e?.message?.contains(key.secret), e?.toString()?.contains(key.secret)), listOf(false, false))
        s.clean("Tencent errors"); s3.clean("Tencent errors (3)")
    }

    @Test fun stateStopStart() {
        var s = stub("DescribeInstances" to one())
        check("Tencent state", ok(go { make(s).state() }), CloudInstance("running", "203.0.113.7", true))
        val q = s.reqs.single()
        check("Tencent state: where it goes", listOf(q.host, q.region, q.action, q.params), listOf("lighthouse.tencentcloudapi.com", region, "DescribeInstances", canon("""{"InstanceIds":["$iid"]}""")))
        check("Tencent state: signed as TC3", q.headers["Authorization"]!!.contains("SignedHeaders=content-type;host, Signature="), true)
        check("Tencent state: version and type", listOf(q.headers["X-TC-Version"], q.headers["Content-Type"]), listOf("2020-03-24", "application/json; charset=utf-8"))
        check("Tencent state: the service is in the scope", q.headers["Authorization"]!!.contains("/lighthouse/tc3_request, "), true)
        check("Tencent state: the time is now", (q.headers["X-TC-Timestamp"]!!.toLong() - System.currentTimeMillis() / 1000) in -60..60, true)
        for ((raw, word) in listOf("STOPPED" to "stopped", "STOPPING" to "stopping", "STARTING" to "pending", "PENDING" to "pending", "REBOOTING" to "pending", "SHUTDOWN" to "returned", "TERMINATING" to "terminating")) {
            s = stub("DescribeInstances" to one(raw)); check("Tencent state: $raw", ok(go { make(s).state() })?.state, word)
        }
        s = stub("DescribeInstances" to one(ip = null)); check("Tencent state: no address yet", ok(go { make(s).state() })?.ip, null)
        s = stub("DescribeInstances" to tc(mapOf("InstanceSet" to listOf(mapOf("InstanceId" to iid, "InstanceState" to "RUNNING")))))
        check("Tencent state: no addresses at all", ok(go { make(s).state() })?.ip, null)
        s = stub("DescribeInstances" to tc(mapOf("TotalCount" to 0, "InstanceSet" to emptyList<Any>())))
        check("Tencent state: no such instance", err(go { make(s).state() }), CloudError.NotFound(provider, "no instance $iid in $region"))
        s = stub("DescribeInstances" to tc(mapOf("InstanceSet" to listOf(inst(id = "lhins-other001")))))
        check("Tencent state: another instance is not it", err(go { make(s).state() }), CloudError.NotFound(provider, "no instance $iid in $region"))
        s = stub("DescribeInstances" to tc(mapOf("TotalCount" to 1)))
        check("Tencent state: no list", err(go { make(s).state() }), CloudError.Unreadable(provider))

        s = stub("StopInstances" to tc(), "StartInstances" to tc())
        ok(go { make(s).stop() }); ok(go { make(s).start() })
        check("Tencent stop and start", s.reqs.map { Triple(it.action, it.region, it.params) },
            listOf("StopInstances", "StartInstances").map { Triple(it, region, canon("""{"InstanceIds":["$iid"]}""")) })
        s.clean("Tencent state, stop and start")
        for (bad in listOf("nowhere", "ap-singapore:", "ap-singapore:lhins-", "AP-SINGAPORE:$iid", "ap-singapore:$iid/../x", "ap-singapore\r\nX-Evil: 1:$iid", "$region:$iid:x", "../:$iid")) {
            val z = stub("DescribeInstances" to one())
            check("Tencent: a bad id is never sent ($bad)", listOf(err(go { TencentServer(bad, key, z).state() }), z.reqs.size), listOf(CloudError.Unreadable(provider), 0))
        }
    }

    private val gib = 1073741824L

    @Test fun allowance() {
        fun pack(total: Long, used: Long, start: String, end: String, over: Long = 0) = mapOf("TrafficPackageId" to "p", "TrafficUsed" to used, "TrafficPackageTotal" to total,
            "TrafficPackageRemaining" to total - used, "TrafficOverflow" to over, "StartTime" to start, "EndTime" to end, "Status" to "NETWORK_NORMAL")
        fun answer(vararg p: Map<String, Any?>) = tc(mapOf("TotalCount" to 1, "InstanceTrafficPackageSet" to listOf(mapOf("InstanceId" to iid, "TrafficPackageSet" to p.toList()))))
        var s = stub("DescribeInstancesTrafficPackages" to answer(pack(500 * gib, 1000, "2026-11-10T00:00:00Z", "2026-12-10T00:00:00Z"),
            pack(1024 * gib, 100 * gib, "2026-12-01T00:00:00Z", "2026-12-31T00:00:00Z")))
        val a = ok(go { make(s).allowance(now) })!!
        check("Tencent allowance: the package this moment is in", listOf(a.allowanceGB, a.inBytes, a.outBytes, a.outOnly), listOf(1024.0, 0L, 100 * gib, true))
        check("Tencent allowance: its own month", listOf(a.monthEnd.toString(), a.updated == now), listOf("2026-12-31T00:00:00Z", true))
        check("Tencent allowance: the rate over the hours since it began", a.rate, 100 * gib / 228)       // (Dec 1 to Dec 10 12:00)
        check("Tencent allowance: only data out is used", a.used, 100 * gib)
        check("Tencent allowance: what it asked", s.reqs.map { Triple(it.action, it.region, it.params) }, listOf(Triple("DescribeInstancesTrafficPackages", region, canon("""{"InstanceIds":["$iid"]}"""))))
        s = stub("DescribeInstancesTrafficPackages" to answer(pack(1024 * gib, 5 * gib, "2026-10-01T00:00:00Z", "2026-10-31T00:00:00Z")))
        check("Tencent allowance: none now, the newest", ok(go { make(s).allowance(now) })?.monthEnd?.toString(), "2026-10-31T00:00:00Z")
        s = stub("DescribeInstancesTrafficPackages" to answer(pack(1024 * gib, 5 * gib, "soon", "later")))
        check("Tencent allowance: dates that aren't dates, the calendar month", ok(go { make(s).allowance(now) })?.monthEnd, local.vpnsync.model.DataAllowance.month(now).second)
        s = stub("DescribeInstancesTrafficPackages" to tc(mapOf("InstanceTrafficPackageSet" to listOf(mapOf("InstanceId" to "lhins-other001", "TrafficPackageSet" to listOf(pack(gib, 1, "2026-12-01T00:00:00Z", "2026-12-31T00:00:00Z")))))))
        check("Tencent allowance: another instance's isn't it", ok(go { make(s).allowance(now) }), null)
        s = stub("DescribeInstancesTrafficPackages" to tc(mapOf("InstanceTrafficPackageSet" to emptyList<Any>())))
        check("Tencent allowance: none reported", ok(go { make(s).allowance(now) }), null)
        s = stub("DescribeInstancesTrafficPackages" to tc())
        check("Tencent allowance: no list", err(go { make(s).allowance(now) }), CloudError.Unreadable(provider))
        s.clean("Tencent allowance")
    }

    private fun rule(proto: String, port: String, note: String = "", from: String? = "0.0.0.0/0", action: String = "ACCEPT") =
        mapOf("Protocol" to proto, "Port" to port, "CidrBlock" to from, "Action" to action, "FirewallRuleDescription" to note, "AppType" to "Custom")
    private fun rules(vararg r: Map<String, Any?>) = tc(mapOf("TotalCount" to r.size, "FirewallVersion" to 3, "FirewallRuleSet" to r.toList()))

    @Test fun firewalls() {
        val listed = arrayOf(rule("TCP", "22"), rule("TCP", "22,443", "web"), rule("UDP", "51820", "VPN Sync: WireGuard"), rule("TCP", "8000-8100", "VPN Sync: Reality", "198.51.100.0/24"),
            rule("ICMP", "", "ping"), rule("ALL", "ALL", "everything"), rule("TCP", "9", "", "0.0.0.0/0", "DROP"), rule("TCP", "22,23", "VPN Sync: two"), rule("UDP", "ALL", "VPN Sync: all"))
        val s = stub(fwKey to rules(*listed))
        val fws = ok(go { make(s).firewalls() })!!
        check("Tencent firewalls: the request", s.reqs.map { Triple(it.action, it.region, it.params) }, listOf(Triple(fwKey, region, canon("""{"InstanceId":"$iid","Limit":100,"Offset":0}"""))))
        check("Tencent firewalls: one, the instance's own, guarding no other", fws.map { Triple(it.id, it.name, it.others) }, listOf(Triple(iid, iid, emptyList<String>())))
        val rs = fws.single().rules
        check("Tencent firewalls: the rules that let TCP or UDP in",
            rs.map { "${it.protocol} ${it.fromPort}-${it.toPort}" },
            listOf("tcp 22-22", "tcp 22-22", "tcp 443-443", "udp 51820-51820", "tcp 8000-8100", "tcp 1-65535", "udp 1-65535", "tcp 22-22", "tcp 23-23", "udp 1-65535"))
        check("Tencent firewalls: ours is one for one protocol and one port or range, which says so", rs.map { it.ours }, listOf(false, false, false, true, true, false, false, false, false, true))
        check("Tencent firewalls: open to 0.0.0.0/0 is open to IPv4 and IPv6", listOf(rs[0].cidrs, rs[0].ipv6Cidrs, rs[0].letsAllIPv4In, rs[0].letsAllIPv6In), listOf(listOf("0.0.0.0/0"), listOf("::/0"), true, true))
        check("Tencent firewalls: only some addresses", listOf(rs[4].cidrs, rs[4].ipv6Cidrs, rs[4].letsAllIPv4In), listOf(listOf("198.51.100.0/24"), emptyList<String>(), false))
        check("Tencent firewalls: each belongs to the firewall", rs.all { it.firewall == iid }, true)
        check("Tencent firewalls: a rule's own text is kept for closing, of ours only", rs.map { it.ids != null }, rs.map { it.ours })
        check("Tencent firewalls: the whole rule", CloudHTTP.parseObject(rs[3].ids!!.single().toByteArray())?.let { canon(it.toString()) },
            canon("""{"Protocol":"UDP","Port":"51820","CidrBlock":"0.0.0.0/0","Action":"ACCEPT","FirewallRuleDescription":"VPN Sync: WireGuard"}"""))
        check("Tencent firewalls: a DROP rule is no rule", rs.none { it.fromPort == 9 }, true)
        check("Tencent firewalls: admits", listOf(rs[0].admits(ServerPort("ssh", "tcp", 22)), rs[3].admits(ServerPort("wireguard", "udp", 51820)), rs[4].admits(ServerPort("reality", "tcp", 8000))), listOf(true, true, false))
        s.clean("Tencent firewalls")
        // no rules at all is a firewall with none; no list is an answer this can't read
        check("Tencent firewalls: empty", ok(go { make(stub(fwKey to rules())).firewalls() })?.single()?.rules, emptyList<PortRule>())
        check("Tencent firewalls: no list", err(go { make(stub(fwKey to tc())).firewalls() }), CloudError.Unreadable(provider))
        check("Tencent firewalls: a port that isn't one", err(go { make(stub(fwKey to rules(rule("TCP", "x")))).firewalls() }), CloudError.Unreadable(provider))
        check("Tencent firewalls: a source that isn't one", err(go { make(stub(fwKey to rules(rule("TCP", "22", from = "a b\"c")))).firewalls() }), CloudError.Unreadable(provider))
        check("Tencent firewalls: no source is everyone", ok(go { make(stub(fwKey to rules(rule("TCP", "22", from = null)))).firewalls() })?.single()?.rules?.single()?.letsAllIPv4In, true)
    }

    @Test fun openAndClose() {
        val fw = CloudFirewall(iid, iid, emptyList(), emptyList())
        val wg = ServerPort("wireguard", "udp", 51820)
        var s = stub("CreateFirewallRules" to tc())
        ok(go { make(s).open(FirewallPlan.newRule(wg, provider, listOf(fw), fw), fw, FirewallPlan.note("wireguard")) })
        check("Tencent open: one rule, for everyone (0.0.0.0/0 says IPv6 too)", s.reqs.map { Triple(it.action, it.region, it.params) },
            listOf(Triple("CreateFirewallRules", region, canon("""{"InstanceId":"$iid","FirewallRules":[{"Protocol":"UDP","Port":"51820","CidrBlock":"0.0.0.0/0","Action":"ACCEPT","FirewallRuleDescription":"VPN Sync: WireGuard"}]}"""))))
        s = stub("CreateFirewallRules" to tc())
        ok(go { make(s).open(PortRule(8000, 8100, "tcp", listOf("198.51.100.0/24", "203.0.113.4/32"), null), fw, "N".repeat(100)) })
        check("Tencent open: a range, each source its rule, the note cut to 64", s.reqs.single().params,
            canon("""{"InstanceId":"$iid","FirewallRules":[{"Protocol":"TCP","Port":"8000-8100","CidrBlock":"198.51.100.0/24","Action":"ACCEPT","FirewallRuleDescription":"${"N".repeat(64)}"},""" +
                """{"Protocol":"TCP","Port":"8000-8100","CidrBlock":"203.0.113.4/32","Action":"ACCEPT","FirewallRuleDescription":"${"N".repeat(64)}"}]}"""))
        s = stub("CreateFirewallRules" to tc())
        ok(go { make(s).open(PortRule(443, 443, "tcp", null, null), fw, "x") })
        check("Tencent open: no sources is everyone", s.reqs.single().params.contains("\"CidrBlock\":\"0.0.0.0/0\""), true)
        for (bad in listOf(PortRule(1, 1, "icmp", null, null), PortRule(0, 0, "tcp", null, null), PortRule(5, 4, "tcp", null, null), PortRule(1, 70000, "tcp", null, null),
            PortRule(22, 22, "tcp", listOf("1.2.3.4/32\", \"x"), null), PortRule(22, 22, "tcp", listOf("source:cloudflare"), null))) {
            s = stub("CreateFirewallRules" to tc())
            check("Tencent open: refused before it is sent: $bad", listOf(err(go { make(s).open(bad, fw, "x") }), s.reqs.size), listOf(CloudError.Unreadable(provider), 0))
        }
        s = stub("CreateFirewallRules" to tc())
        check("Tencent open: not another firewall", err(go { make(s).open(PortRule(443, 443, "tcp", null, null), CloudFirewall("lhins-other001", "x", emptyList(), emptyList()), "x") }), CloudError.Unreadable(provider))

        // close: the rule whole, as it was listed
        val listed = stub(fwKey to rules(rule("UDP", "51820", "VPN Sync: WireGuard"), rule("UDP", "51820", "mine"), rule("TCP", "22")))
        val mine = ok(go { make(listed).firewalls() })!!.single()
        val closable = FirewallPlan.closable(wg, provider, listOf(mine))
        check("Tencent close: only the rule VPN Sync added", closable.map { it.rule.ours }, listOf(true))
        s = stub("DeleteFirewallRules" to tc())
        ok(go { make(s).close(closable.single().rule, mine) })
        check("Tencent close: it is named whole", s.reqs.map { Triple(it.action, it.region, it.params) },
            listOf(Triple("DeleteFirewallRules", region, canon("""{"InstanceId":"$iid","FirewallRules":[{"Protocol":"UDP","Port":"51820","CidrBlock":"0.0.0.0/0","Action":"ACCEPT","FirewallRuleDescription":"VPN Sync: WireGuard"}]}"""))))
        // never another's rule, nor one that doesn't match
        val theirs = ok(go { make(listed).firewalls() })!!.single().rules.first { it.ours == false && it.protocol == "udp" }
        s = stub("DeleteFirewallRules" to tc())
        check("Tencent close: a rule not ours has nothing to name", listOf(err(go { make(s).close(theirs, mine) }), s.reqs.size), listOf(CloudError.Unreadable(provider), 0))
        val real = closable.single().rule
        for ((name, bad) in listOf("another port" to real.copy(fromPort = 53, toPort = 53), "another protocol" to real.copy(protocol = "tcp"),
            "a rule someone else described" to real.copy(ids = listOf("""{"Protocol":"UDP","Port":"51820","CidrBlock":"0.0.0.0/0","Action":"ACCEPT","FirewallRuleDescription":"mine"}""")),
            "a DROP rule" to real.copy(ids = listOf("""{"Protocol":"UDP","Port":"51820","CidrBlock":"0.0.0.0/0","Action":"DROP","FirewallRuleDescription":"VPN Sync"}""")),
            "a source that isn't one" to real.copy(ids = listOf("""{"Protocol":"UDP","Port":"51820","CidrBlock":"x y","Action":"ACCEPT","FirewallRuleDescription":"VPN Sync"}""")),
            "not JSON" to real.copy(ids = listOf("no")), "no rule" to real.copy(ids = emptyList()))) {
            s = stub("DeleteFirewallRules" to tc())
            check("Tencent close: refused before it is sent: $name", listOf(err(go { make(s).close(bad, mine) }), s.reqs.size), listOf(CloudError.Unreadable(provider), 0))
        }
        check("Tencent close: not another firewall", err(go { make(stub("DeleteFirewallRules" to tc())).close(real, CloudFirewall("lhins-other001", "x", emptyList(), emptyList())) }), CloudError.Unreadable(provider))
        listed.clean("Tencent firewall listing")
    }

    @Test fun theSecretIsNeverSentButAsASignature() {
        val s = stub("DescribeInstances" to one(), "StopInstances" to tc(), "StartInstances" to tc(), "DescribeInstancesTrafficPackages" to tc(mapOf("InstanceTrafficPackageSet" to emptyList<Any>())),
            fwKey to rules(rule("UDP", "51820", "VPN Sync: WireGuard")), "CreateFirewallRules" to tc(), "DeleteFirewallRules" to tc())
        val c = make(s)
        val fw = ok(go {
            c.state(); c.stop(); c.start(); c.allowance(now)
            val f = c.firewalls().single()
            c.open(PortRule(443, 443, "tcp", null, null), f, "VPN Sync: Reality")
            c.close(f.rules.single(), f)
            f
        })
        check("every call went through", fw?.id, iid)
        check("seven requests", s.reqs.size, 7)
        check("nothing but the signature of the key", s.reqs.all { r -> (r.headers.values + listOf(r.body ?: "", r.rawQuery ?: "")).none { it.contains(key.secret) } }, true)
        check("each is signed with the key's id", s.reqs.all { it.headers["Authorization"]!!.startsWith("TC3-HMAC-SHA256 Credential=${key.id}/") }, true)
        s.clean("Tencent")
    }
}
