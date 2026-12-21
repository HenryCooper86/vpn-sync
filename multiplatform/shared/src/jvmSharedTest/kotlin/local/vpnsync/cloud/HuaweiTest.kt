package local.vpnsync.cloud

import kotlin.test.Test
import local.vpnsync.model.ModelTest
import local.vpnsync.model.ServerPort

/** Huawei Cloud as CloudServer (ECS, VPC, IAM), against the stand-in (nothing is ever sent to the real one); mirrors class KeyedHuawei in tests/test_cli.py. */
class HuaweiTest : ModelTest() {
    private val key = APIKeyPair.parse("HW4KEYID0000000000AB:HwSecretKey000000000000000000000000000z")!!
    private val region = "ap-southeast-3"
    private val hid = "cb676a46-66fd-4dfb-b839-443f2e6c0b60"
    private val other = "cb676a46-66fd-4dfb-b839-443f2e6c0b69"
    private val id = "$region:$hid"
    private val proj = "77b6a44cba5143ab91d13ab9a8ff44fd"
    private val sg = "1b4f2c3d-0000-4000-8000-0000000000aa"
    private val provider = CloudProvider.huawei
    private fun make(s: KeyedStub) = HuaweiServer(id, key, s, 0.0)
    private fun stub(vararg t: Pair<String, Pair<Int, String>>) = KeyedStub(t.associate { it.first to listOf(it.second) }, key)

    private val projects = 200 to j(mapOf("projects" to listOf(mapOf("id" to proj, "name" to region, "enabled" to true), mapOf("id" to "f".repeat(32), "name" to "MOS", "enabled" to true))))
    private val iam = "GET iam /v3/projects"
    private val one = "GET ecs /v1/$proj/cloudservers/$hid"
    private val act = "POST ecs /v1/$proj/cloudservers/action"
    private val detail = "GET ecs /v1/$proj/cloudservers/detail"
    private val rulesKey = "GET vpc /v3/$proj/vpc/security-group-rules"
    private val addKey = "POST vpc /v3/$proj/vpc/security-group-rules"
    private fun rmKey(rid: String) = "DELETE vpc /v3/$proj/vpc/security-group-rules/$rid"

    private fun server(status: String = "ACTIVE", ip: String? = "203.0.113.7", id: String = hid, name: String = "tokyo-1", groups: List<String> = listOf(sg), task: String? = null): Map<String, Any?> {
        val nets = mutableListOf<Map<String, Any?>>(mapOf("addr" to "192.168.0.8", "version" to 4, "OS-EXT-IPS:type" to "fixed"), mapOf("addr" to "2001:db8::8", "version" to 6, "OS-EXT-IPS:type" to "fixed"))
        if (ip != null) nets.add(mapOf("addr" to ip, "version" to "4", "OS-EXT-IPS:type" to "floating"))
        return mapOf("id" to id, "name" to name, "status" to status, "OS-EXT-STS:task_state" to task, "addresses" to mapOf("net" to nets),
            "security_groups" to groups.map { mapOf("id" to it, "name" to "sg-default-smb") })
    }
    private fun srv(vararg more: Pair<String, Any?>) = 200 to j(mapOf("server" to (server() + more)))
    private fun rid(n: Int) = "%08x-0000-4000-8000-000000000000".format(n)
    private fun rule(n: Int, proto: String?, port: String?, note: String = "", prefix: String? = "0.0.0.0/0", more: Map<String, Any?> = emptyMap(), group: String = sg): Map<String, Any?> =
        mapOf("id" to rid(n), "security_group_id" to group, "direction" to "ingress", "action" to "allow", "protocol" to proto, "multiport" to port,
            "ethertype" to if (prefix?.contains(':') == true) "IPv6" else "IPv4", "remote_ip_prefix" to prefix, "description" to note) + more
    private fun rules(vararg r: Map<String, Any?>) = 200 to j(mapOf("security_group_rules" to r.toList()))
    private fun servers(vararg s: Map<String, Any?>) = 200 to j(mapOf("count" to s.size, "servers" to s.toList()))
    private fun errorOf(status: Int, code: String, msg: String = "something") = status to j(mapOf("error_code" to code, "error_msg" to msg))

    @Test fun signaturesAreTheOnesHuaweisOwnSignerMakes() {
        // the signing page's request (its key is masked there: the signature is what Huawei's SDK signer gives for a test key)
        val k = APIKeyPair.parse("TESTACCESSKEY00000001:TestSecretKey0000000000000000000000000001")!!
        val at = 1573789015L             // 2019-11-15T03:36:55Z
        val project = "77b6a44cba5143ab91d13ab9a8ff44fd"
        val g = KeyedSign.huawei("GET", "service.region.example.com", "/v1/$project/vpcs?marker=13551d6b-755d-4757-b956-536f674975c0&limit=2", null, "", k, at)
        check("Huawei: the first signature", g.headers["Authorization"], "SDK-HMAC-SHA256 Access=TESTACCESSKEY00000001, SignedHeaders=content-type;host;x-sdk-date, " +
            "Signature=9be3940e2133eaac13dec84ebe15fd05d2c264c32241635d9095e888b6d4f894")
        check("Huawei: the address (query sorted, no slash added), no body", listOf(g.url, g.body),
            listOf("https://service.region.example.com/v1/$project/vpcs?limit=2&marker=13551d6b-755d-4757-b956-536f674975c0", null))
        check("Huawei: its headers", listOf(g.headers["X-Sdk-Date"], g.headers["Content-Type"], g.headers.containsKey("X-Project-Id")), listOf("20191115T033655Z", "application/json", false))
        val body = """{"os-stop":{"servers":[{"id":"72a270de-665a-4f46-8d64-24ad6edccdd1"}]}}"""
        val p = KeyedSign.huawei("POST", "ecs.ap-southeast-3.myhuaweicloud.com", "/v1/$project/cloudservers/action", project, body, k, at)
        check("Huawei: the second signature, with its project", p.headers["Authorization"], "SDK-HMAC-SHA256 Access=TESTACCESSKEY00000001, SignedHeaders=content-type;host;x-project-id;x-sdk-date, " +
            "Signature=afb25f2dea860f9536ab32e0cca23ee7a37380eba6233b8fb777994008d7d254")
        check("Huawei: the project header, the body as signed", listOf(p.headers["X-Project-Id"], p.body?.decodeToString(), p.url),
            listOf(project, body, "https://ecs.ap-southeast-3.myhuaweicloud.com/v1/$project/cloudservers/action"))
        check("Huawei: the secret isn't in what is sent", (g.headers.values + p.headers.values + g.url + p.url).any { it.contains("TestSecretKey0000000000000000000000000001") }, false)
    }

    @Test fun serversAreMadeFromAGoodIdAndAGoodKey() {
        val s = stub()
        check("made", CloudServers.make(provider, id, null, null, key.text, s) is HuaweiServer, true)
        check("a key of no shape", CloudServers.make(provider, id, null, null, "token", s), null)
        check("an id without its region", CloudServers.make(provider, hid, null, null, key.text, s), null)
        check("a capital in the id", CloudServers.make(provider, "$region:${hid.uppercase()}", null, null, key.text, s), null)
        check("console: another region", CloudProvider.huawei.consoleURL(id, null), "https://console-intl.huaweicloud.com/")
        check("console: mainland China", CloudProvider.huawei.consoleURL("cn-north-4:$hid", null), "https://console.huaweicloud.com/")
        check("console: no id", CloudProvider.huawei.consoleURL(null, null), "https://console-intl.huaweicloud.com/")
        check("no allowance", listOf(provider.hasAllowance, ok(go { make(s).allowance(now) }), s.reqs.size), listOf(false, null, 0))
    }

    @Test fun theProjectOfARegionIsAskedOnce() {
        val s = stub(iam to projects, one to (200 to j(mapOf("server" to server()))), act to (200 to j(mapOf("job_id" to "j"))))
        val c = make(s)
        check("state", ok(go { c.state() }), CloudInstance("running", "203.0.113.7", true))
        ok(go { c.state() }); ok(go { c.stop() })
        check("IAM once, then the server twice and the action", s.reqs.map { "${it.method} ${it.host}${it.path}" }, listOf(
            "GET iam.$region.myhuaweicloud.com/v3/projects", "GET ecs.$region.myhuaweicloud.com/v1/$proj/cloudservers/$hid", "GET ecs.$region.myhuaweicloud.com/v1/$proj/cloudservers/$hid",
            "POST ecs.$region.myhuaweicloud.com/v1/$proj/cloudservers/action"))
        check("the project is asked for by name, and with no project header", listOf(s.reqs[0].query, s.reqs[0].headers.containsKey("X-Project-Id")), listOf(mapOf("name" to region), false))
        check("the others carry it", s.reqs.drop(1).map { it.headers["X-Project-Id"] }, listOf(proj, proj, proj))
        check("signed with the project among the headers", s.reqs[1].headers["Authorization"]!!.contains("SignedHeaders=content-type;host;x-project-id;x-sdk-date, Signature="), true)
        check("the first is not", s.reqs[0].headers["Authorization"]!!.contains("SignedHeaders=content-type;host;x-sdk-date, Signature="), true)
        check("its time is now", (s.reqs[0].headers["X-Sdk-Date"]!!.length), 16)
        s.clean("Huawei project")
        // an account with no project for the region, a disabled one, two of a name, one whose id is no id
        for ((name, answer) in listOf("none" to mapOf("projects" to emptyList<Any>()), "disabled" to mapOf("projects" to listOf(mapOf("id" to proj, "name" to region, "enabled" to false))),
            "two" to mapOf("projects" to listOf(mapOf("id" to proj, "name" to region), mapOf("id" to "e".repeat(32), "name" to region))),
            "an id that is no id" to mapOf("projects" to listOf(mapOf("id" to "../x", "name" to region))), "no list" to emptyMap())) {
            val z = stub(iam to (200 to j(answer)))
            check("Huawei project: $name", listOf(err(go { make(z).state() }), z.reqs.size),
                listOf(if (name == "no list") CloudError.Unreadable(provider) else CloudError.NotFound(provider, "this key's account has no project for the region $region"), 1))
        }
        val z = stub(iam to errorOf(401, "APIGW.0301"))
        check("Huawei project: a refused key", err(go { make(z).state() }), CloudError.Refused(provider))
    }

    @Test fun stateStopStart() {
        fun state(vararg more: Pair<String, Any?>, ip: String? = "203.0.113.7", status: String = "ACTIVE", task: String? = null): CloudInstance? {
            val s = stub(iam to projects, one to (200 to j(mapOf("server" to server(status, ip, task = task) + more))))
            return ok(go { make(s).state() })
        }
        check("Huawei state", state(), CloudInstance("running", "203.0.113.7", true))
        for ((status, task, word) in listOf(Triple("SHUTOFF", null, "stopped"), Triple("BUILD", null, "pending"), Triple("REBOOT", null, "pending"), Triple("HARD_REBOOT", null, "pending"),
            Triple("REBUILD", null, "pending"), Triple("ACTIVE", "powering-off", "stopping"), Triple("ACTIVE", "powering-on", "pending"), Triple("SHUTOFF", "powering-on", "pending"),
            Triple("ACTIVE", "rebooting", "pending"), Triple("DELETED", null, "deleted"))) {
            check("Huawei state: $status $task", state(status = status, task = task)?.state, word)
        }
        check("Huawei state: no floating address yet", state(ip = null)?.ip, null)
        check("Huawei state: only the IPv4 that is floating", state("addresses" to mapOf("a" to listOf(mapOf("addr" to "2001:db8::1", "version" to 6, "OS-EXT-IPS:type" to "floating"),
            mapOf("addr" to "198.51.100.4", "version" to 4, "OS-EXT-IPS:type" to "floating"))))?.ip, "198.51.100.4")
        var s = stub(iam to projects, one to (200 to j(mapOf("server" to server(id = other)))))
        check("Huawei state: another server is not it", err(go { make(s).state() }), CloudError.NotFound(provider, "no server $hid in $region"))
        s = stub(iam to projects, one to (200 to "{}"))
        check("Huawei state: no server in the answer", err(go { make(s).state() }), CloudError.Unreadable(provider))

        s = stub(iam to projects, act to (200 to j(mapOf("job_id" to "j"))))
        val c = make(s)
        ok(go { c.stop() }); ok(go { c.start() })
        check("Huawei stop and start: gently, and as is", s.reqs.drop(1).map { Pair(it.path, it.params) }, listOf(
            Pair("/v1/$proj/cloudservers/action", canon("""{"os-stop":{"type":"SOFT","servers":[{"id":"$hid"}]}}""")),
            Pair("/v1/$proj/cloudservers/action", canon("""{"os-start":{"servers":[{"id":"$hid"}]}}"""))))
        check("Huawei stop: a compact body, as signed", s.reqs[1].body, """{"os-stop":{"type":"SOFT","servers":[{"id":"$hid"}]}}""")
        s.clean("Huawei stop and start")
        for (bad in listOf("nowhere", "$region:", "$region:abc", "AP-SOUTHEAST-3:$hid", "$region:${hid.uppercase()}", "$region:$hid/../x", "ap-southeast-3.evil.com/:$hid", "$region:$hid:x")) {
            val z = stub(iam to projects, one to srv())
            check("Huawei: a bad id is never sent ($bad)", listOf(err(go { HuaweiServer(bad, key, z).state() }), z.reqs.size), listOf(CloudError.Unreadable(provider), 0))
        }
    }

    @Test fun errorsOfTheProvider() {
        fun state(vararg answers: Pair<Int, String>): Pair<Result<CloudInstance>, KeyedStub> {
            val s = KeyedStub(mapOf(iam to listOf(projects), one to answers.toList()), key)
            return Pair(go { make(s).state() }, s)
        }
        check("401", err(state(401 to "{}").first), CloudError.Refused(provider))
        check("APIGW.0301", err(state(errorOf(400, "APIGW.0301", "verify aksk signature fail")).first), CloudError.Refused(provider))
        check("403", err(state(errorOf(403, "APIGW.0302", "not\nallowed")).first), CloudError.NotAllowed(provider, "APIGW.0302: not allowed"))
        check("APIGW.0306", err(state(errorOf(400, "APIGW.0306")).first), CloudError.NotAllowed(provider, "APIGW.0306: something"))
        check("404 in the other shape", err(state(404 to j(mapOf("error" to mapOf("code" to "Ecs.0114", "message" to "Instance could not be found")))).first),
            CloudError.NotFound(provider, "Ecs.0114: Instance could not be found"))
        check("a third shape", err(state(404 to j(mapOf("code" to "X.1", "message" to "m"))).first), CloudError.NotFound(provider, "X.1: m"))
        check("another error", err(state(errorOf(400, "Ecs.0001", "boom")).first), CloudError.Api(provider, "Ecs.0001: boom"))
        check("a 200 that is an error", err(state(200 to j(mapOf("error_code" to "Ecs.0002", "error_msg" to "late"))).first), CloudError.Api(provider, "Ecs.0002: late"))
        check("not JSON", err(state(502 to "<html>").first), CloudError.Api(provider, "HTTP 502"))
        check("200, and not JSON", err(state(200 to "<html>").first), CloudError.Unreadable(provider))
        val (r, s) = state(errorOf(429, "APIGW.0308"), srv())
        check("a rate limit, then an answer", listOf(ok(r)?.state, s.reqs.size), listOf("running", 3))       // (the project, the server twice)
        val (r3, s3) = state(errorOf(400, "APIGW.0308"))
        check("a rate limit, still after waiting", listOf(err(r3), s3.reqs.size - 1), listOf(CloudError.RateLimited(provider), 3))
        check("the message is shown", CloudError.Api(provider, "boom").errorDescription, "Huawei Cloud: boom")
        val e = err(state(errorOf(400, "X.2", "bad ${key.secret} and ${key.id}:${key.secret}")).first)
        check("the secret is left out of an error", listOf(e?.message?.contains(key.secret), e?.toString()?.contains(key.secret)), listOf(false, false))
        s.clean("Huawei errors"); s3.clean("Huawei errors (3)")
    }

    private val base = arrayOf(iam to projects, one to srv())
    private fun fw(vararg more: Pair<String, Pair<Int, String>>) = stub(*base, *more)

    @Test fun aSecurityGroupIsAFirewallAndASharedOneNamesTheOthers() {
        val s = fw(rulesKey to rules(rule(1, "tcp", "22"), rule(2, null, null, "the group itself", null, mapOf("remote_group_id" to sg)), rule(3, "udp", "51820", "VPN Sync: WireGuard"),
            rule(4, "udp", "51820", "VPN Sync: WireGuard", "::/0"), rule(5, "tcp", "80,443", "web"), rule(6, "udp", "1-65535", "out", more = mapOf("direction" to "egress")),
            rule(7, "tcp", "9", "", "0.0.0.0/0", mapOf("action" to "deny")), rule(8, "icmp", null), rule(9, "tcp", "8000-8100", "VPN Sync: Reality", "198.51.100.0/24"),
            rule(10, "tcp", "53", "off", "0.0.0.0/0", mapOf("enabled" to false)), rule(11, "tcp", "81", "", null, mapOf("remote_address_group_id" to "ag")),
            rule(12, null, "53", "VPN Sync: both"), rule(13, "udp", "51821,51822", "VPN Sync: two")),
            detail to servers(server(), server(id = other, name = "seoul-1"), server(id = "cb676a46-66fd-4dfb-b839-443f2e6c0b6a", name = "elsewhere", groups = listOf("1b4f2c3d-0000-4000-8000-0000000000bb"))))
        val fws = ok(go { make(s).firewalls() })!!
        check("Huawei firewalls: requests", s.reqs.map { "${it.method} ${it.host.substringBefore('.')} ${it.path}" }, listOf("GET iam /v3/projects", "GET ecs /v1/$proj/cloudservers/$hid",
            "GET ecs /v1/$proj/cloudservers/detail", "GET vpc /v3/$proj/vpc/security-group-rules"))
        check("Huawei firewalls: the rules of the group, 2000 at most", s.reqs.last().query, mapOf("security_group_id" to sg, "limit" to "2000"))
        check("Huawei firewalls: the detail of the region's servers", s.reqs[2].query, mapOf("limit" to "1000"))
        check("Huawei firewalls: the group is the firewall, and the other server in it is named", fws.map { Triple(it.id, it.name, it.others) }, listOf(Triple(sg, "sg-default-smb", listOf("seoul-1"))))
        val rs = fws.single().rules
        check("Huawei firewalls: what lets TCP or UDP in", rs.map { "${it.protocol} ${it.fromPort}-${it.toPort}" }, listOf("tcp 22-22", "tcp 1-65535", "udp 1-65535", "udp 51820-51820", "udp 51820-51820", "tcp 80-80",
            "tcp 443-443", "tcp 8000-8100", "tcp 81-81", "tcp 53-53", "udp 53-53", "udp 51821-51821", "udp 51822-51822"))
        check("Huawei firewalls: ours is one protocol and one port or range, which says so", rs.map { it.ours }, listOf(false, false, false, true, true, false, false, true, false, false, false, false, false))
        check("Huawei firewalls: the id of ours is the rule's", rs.map { it.ids }, rs.mapIndexed { i, r -> if (r.ours == true) listOf(rid(listOf(3, 4, 9)[listOf(3, 4, 7).indexOf(i)])) else null })
        check("Huawei firewalls: IPv4 and IPv6 are rules of their own", listOf(rs[3].cidrs, rs[3].ipv6Cidrs, rs[4].cidrs, rs[4].ipv6Cidrs), listOf(listOf("0.0.0.0/0"), emptyList<String>(), emptyList<String>(), listOf("::/0")))
        check("Huawei firewalls: the servers of the group only, or an address group, are narrow sources", listOf(rs[1].cidrs, rs[1].ipv6Cidrs, rs[8].cidrs), listOf(listOf("source:a security group"), emptyList<String>(), listOf("source:an address group")))
        check("Huawei firewalls: one for a few addresses", listOf(rs[7].cidrs, rs[7].letsAllIPv4In), listOf(listOf("198.51.100.0/24"), false))
        check("Huawei firewalls: each is in its group", rs.all { it.firewall == sg }, true)
        // the app changes nothing in a group that others share
        val wg = ServerPort("wireguard", "udp", 51820)
        check("Huawei firewalls: nothing is closed in a shared group", FirewallPlan.closable(wg, provider, fws), emptyList<ClosableRule>())
        check("Huawei firewalls: nor opened", FirewallPlan.opening(ServerPort("reality", "tcp", 4443), fws), FirewallPlan.Opening.Shared(fws.single()))
        check("Huawei firewalls: the owner is told which, when the rule is there", sharedRuleOf(wg, fws), fws.single())
        check("Huawei firewalls: a source that is a group isn't copied", FirewallPlan.sources(rs[1]), "a security group")
        s.clean("Huawei firewalls")
        // alone in its group
        val alone = fw(rulesKey to rules(rule(3, "udp", "51820", "VPN Sync: WireGuard")), detail to servers(server()))
        val mine = ok(go { make(alone).firewalls() })!!.single()
        check("Huawei firewalls: alone", mine.others, emptyList<String>())
        check("Huawei firewalls: closable, only ours", FirewallPlan.closable(wg, provider, listOf(mine)).map { it.rule.ids }, listOf(listOf(rid(3))))
        // no group at all; a group that isn't one; no list
        check("Huawei firewalls: none", ok(go { make(stub(iam to projects, one to (200 to j(mapOf("server" to server(groups = emptyList())))))).firewalls() }), emptyList<CloudFirewall>())
        check("Huawei firewalls: a group id that is no id", err(go { make(stub(iam to projects, one to (200 to j(mapOf("server" to server(groups = listOf("../x"))))))).firewalls() }), CloudError.Unreadable(provider))
        check("Huawei firewalls: no list of rules", err(go { make(fw(rulesKey to (200 to "{}"), detail to servers(server()))).firewalls() }), CloudError.Unreadable(provider))
        check("Huawei firewalls: a port that isn't one", err(go { make(fw(rulesKey to rules(rule(1, "tcp", "x")), detail to servers(server()))).firewalls() }), CloudError.Unreadable(provider))
        check("Huawei firewalls: a source that isn't one", err(go { make(fw(rulesKey to rules(rule(1, "tcp", "22", prefix = "a b")), detail to servers(server()))).firewalls() }), CloudError.Unreadable(provider))
        check("Huawei firewalls: an id of ours that is no id", err(go { make(fw(rulesKey to rules(rule(1, "udp", "51820", "VPN Sync") + ("id" to "../x")), detail to servers(server()))).firewalls() }), CloudError.Unreadable(provider))
    }

    private fun sharedRuleOf(p: ServerPort, fws: List<CloudFirewall>) = local.vpnsync.store.sharedRule(p, CloudProvider.huawei, fws)

    @Test fun openAnIPv4AndAnIPv6SourceAndCloseByTheRulesId() {
        val firewall = CloudFirewall(sg, "sg-default-smb", emptyList(), emptyList())
        val wg = ServerPort("wireguard", "udp", 51820)
        var s = stub(iam to projects, addKey to (201 to j(mapOf("security_group_rule" to mapOf("id" to rid(99))))))
        ok(go { make(s).open(FirewallPlan.newRule(wg, provider, listOf(firewall), firewall), firewall, FirewallPlan.note("wireguard")) })
        fun body(family: String, prefix: String, proto: String = "udp", port: String = "51820", note: String = "VPN Sync: WireGuard") = canon(
            """{"security_group_rule":{"security_group_id":"$sg","direction":"ingress","ethertype":"$family","protocol":"$proto","multiport":"$port","remote_ip_prefix":"$prefix","action":"allow","priority":1,"description":"$note"}}""")
        check("Huawei open: a rule for each family", s.reqs.drop(1).map { Pair(it.path, it.params) },
            listOf(Pair("/v3/$proj/vpc/security-group-rules", body("IPv4", "0.0.0.0/0")), Pair("/v3/$proj/vpc/security-group-rules", body("IPv6", "::/0"))))
        check("Huawei open: at the VPC of the region", s.reqs.drop(1).map { it.host }, listOf("vpc.$region.myhuaweicloud.com", "vpc.$region.myhuaweicloud.com"))
        s = stub(iam to projects, addKey to (201 to "{}"))
        ok(go { make(s).open(PortRule(8000, 8100, "tcp", listOf("198.51.100.0/24"), listOf("2001:db8::/32")), firewall, "VPN Sync: Reality") })
        check("Huawei open: a range, each source its rule, the family by the source", s.reqs.drop(1).map { it.params },
            listOf(body("IPv4", "198.51.100.0/24", "tcp", "8000-8100", "VPN Sync: Reality"), body("IPv6", "2001:db8::/32", "tcp", "8000-8100", "VPN Sync: Reality")))
        s = stub(iam to projects, addKey to (201 to "{}"))
        ok(go { make(s).open(PortRule(443, 443, "tcp", null, null), firewall, "x") })
        check("Huawei open: no sources is everyone, both families", s.reqs.drop(1).size, 2)
        for (bad in listOf(PortRule(1, 1, "icmp", null, null), PortRule(0, 0, "tcp", null, null), PortRule(1, 70000, "tcp", null, null), PortRule(22, 22, "tcp", listOf("1.2.3.4/32\",\"x"), null),
            PortRule(22, 22, "tcp", listOf("source:a security group"), null))) {
            s = stub(iam to projects, addKey to (201 to "{}"))
            check("Huawei open: refused before it is sent: $bad", listOf(err(go { make(s).open(bad, firewall, "x") }), s.reqs.size), listOf(CloudError.Unreadable(provider), 0))
        }
        check("Huawei open: a group that is no id", err(go { make(stub(iam to projects)).open(PortRule(443, 443, "tcp", null, null), CloudFirewall("../x", "x", emptyList(), emptyList()), "x") }), CloudError.Unreadable(provider))

        val listed = fw(rulesKey to rules(rule(3, "udp", "51820", "VPN Sync: WireGuard"), rule(4, "udp", "51820", "VPN Sync: WireGuard", "::/0"), rule(5, "udp", "51820", "mine")), detail to servers(server()))
        val mine = ok(go { make(listed).firewalls() })!!.single()
        val closable = FirewallPlan.closable(wg, provider, listOf(mine))
        check("Huawei close: only the rules VPN Sync added", closable.map { it.rule.ids }, listOf(listOf(rid(3)), listOf(rid(4))))
        s = stub(iam to projects, rmKey(rid(3)) to (204 to ""), rmKey(rid(4)) to (204 to ""))
        val srv = make(s)
        for (c in closable) ok(go { srv.close(c.rule, mine) })
        check("Huawei close: by the rule's id, nothing in the answer", s.reqs.drop(1).map { Triple(it.method, it.path, it.body) },
            listOf(Triple("DELETE", "/v3/$proj/vpc/security-group-rules/${rid(3)}", null), Triple("DELETE", "/v3/$proj/vpc/security-group-rules/${rid(4)}", null)))
        check("Huawei close: nothing but the one project for both", s.reqs.count { it.host.startsWith("iam.") }, 1)
        val real = closable.first().rule
        for ((name, bad) in listOf("not ours" to real.copy(ours = false), "no id" to real.copy(ids = null), "an id that is no id" to real.copy(ids = listOf("../x")),
            "capitals" to real.copy(ids = listOf("0000000A-0000-4000-8000-000000000000")), "an id with more in it" to real.copy(ids = listOf(rid(3) + "/x")), "one good and one bad" to real.copy(ids = listOf(rid(3), "x")))) {
            s = stub(iam to projects, rmKey(rid(3)) to (204 to ""))
            check("Huawei close: refused before it is sent: $name", listOf(err(go { make(s).close(bad, mine) }), s.reqs.size), listOf(CloudError.Unreadable(provider), 0))
        }
        check("Huawei close: a group that is no id", err(go { make(stub(iam to projects)).close(real, CloudFirewall("x", "x", emptyList(), emptyList())) }), CloudError.Unreadable(provider))
        listed.clean("Huawei firewall listing")
    }

    @Test fun theSecretIsNeverSentButAsASignature() {
        val s = stub(iam to projects, one to srv(), act to (200 to "{}"), rulesKey to rules(rule(3, "udp", "51820", "VPN Sync: WireGuard")), detail to servers(server()),
            addKey to (201 to "{}"), rmKey(rid(3)) to (204 to ""))
        val c = make(s)
        val f = ok(go {
            c.state(); c.stop(); c.start()
            val f = c.firewalls().single()
            c.open(PortRule(443, 443, "tcp", null, null), f, "VPN Sync: Reality")
            c.close(f.rules.single(), f)
            f
        })
        check("every call went through", f?.id, sg)
        check("nothing but the signature of the key", s.reqs.all { r -> (r.headers.values + listOf(r.body ?: "", r.rawQuery ?: "", r.path)).none { it.contains(key.secret) } }, true)
        check("each is signed with the key's id, and says it is JSON", s.reqs.all { it.headers["Authorization"]!!.startsWith("SDK-HMAC-SHA256 Access=${key.id}, ") && it.headers["Content-Type"] == "application/json" }, true)
        s.clean("Huawei")
    }
}
