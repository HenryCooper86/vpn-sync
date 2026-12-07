package local.vpnsync.cloud

import kotlin.test.Test
import kotlinx.serialization.json.JsonNull
import local.vpnsync.model.DataAllowance
import local.vpnsync.model.ModelTest
import local.vpnsync.model.ServerPort

/** Port of hetzner() in tests/test_shared.swift. */
class HetznerTest : ModelTest() {
    private val T = "hz_SECRET_token_0123456789abcdef"
    private fun make(s: Stub) = HetznerServer("123", T, s, 0.0)
    private fun server(status: String = "running", ip: Any? = "203.0.113.5", fws: List<Int> = listOf(7), included: Any? = 21_474_836_480L) =
        j(mapOf("server" to mapOf("id" to 123, "status" to status, "included_traffic" to included, "outgoing_traffic" to 2_281_701_376L, "ingoing_traffic" to 1000,
            "public_net" to mapOf("ipv4" to mapOf("ip" to ip, "blocked" to false), "firewalls" to fws.map { mapOf("id" to it, "status" to "applied") }))))
    private fun rule(dir: String, proto: String, port: String?, desc: String? = null): Map<String, Any?> =
        mapOf("description" to desc, "direction" to dir, "protocol" to proto, "port" to port,
            "source_ips" to if (dir == "in") world else emptyList<String>(), "destination_ips" to if (dir == "in") emptyList<String>() else listOf("0.0.0.0/0"))
    private fun fwj(id: Int, name: String, rules: List<Any?>, applied: List<Any?>) =
        j(mapOf("firewall" to mapOf("id" to id, "name" to name, "rules" to rules, "applied_to" to applied)))

    private val me = mapOf("type" to "server", "server" to mapOf("id" to 123))
    private val sel = mapOf("type" to "label_selector", "label_selector" to mapOf("selector" to "vpn"),
        "applied_to_resources" to listOf(mapOf("type" to "server", "server" to mapOf("id" to 456)), mapOf("type" to "server", "server" to mapOf("id" to 123))))
    private val f7 = fwj(7, "web", listOf(rule("in", "tcp", "22"), rule("in", "udp", "51820", "VPN Sync: WireGuard"), rule("in", "tcp", "8000-8100", "mine"),
        rule("in", "tcp", null), rule("out", "tcp", "443"), rule("in", "icmp", null)), listOf(me, sel))
    private val f8rules = listOf(rule("in", "tcp", "22"), rule("in", "udp", "51820", "VPN Sync: WireGuard"), rule("in", "tcp", "51820", "VPN Sync: other"), rule("out", "tcp", "443"))
    private val f8 = fwj(8, "alone", f8rules, listOf(me))
    private fun listed(page: Int, next: Any?, servers: List<Any?>) =
        "GET /servers?per_page=50&page=$page" to (200 to j(mapOf("servers" to servers, "meta" to mapOf("pagination" to mapOf("page" to page, "per_page" to 50, "next_page" to next)))))
    private val p1 = listed(1, 2, listOf(mapOf("id" to 123, "name" to "tokyo")))
    private val p2 = listed(2, JsonNull, listOf(mapOf("id" to 456, "name" to "osaka")))

    private fun stub(vararg t: Pair<String, Pair<Int, String>>) = Stub(t.associate { it.first to listOf(it.second) }, T)

    @Test fun errorsOfTheProvider() {
        errors("Hetzner", CloudProvider.hetzner, T, "GET /servers/123", server(), { j(mapOf("error" to mapOf("code" to "x", "message" to it))) }, ::make)
    }

    @Test fun stateStopStart() {
        var s = stub("GET /servers/123" to (200 to server()))
        val st = ok(go { make(s).state() })
        check("Hetzner state: request", s.lines, listOf("GET /servers/123"))
        check("Hetzner state: running", st, CloudInstance("running", "203.0.113.5", true))
        for ((api, word) in listOf("off" to "stopped", "stopping" to "stopping", "starting" to "pending", "initializing" to "pending", "migrating" to "migrating")) {
            s = stub("GET /servers/123" to (200 to server(api)))
            check("Hetzner state: $api", ok(go { make(s).state() })?.state, word)
        }
        s = stub("GET /servers/123" to (200 to server("running", ip = JsonNull)))
        check("Hetzner state: no address", ok(go { make(s).state() })?.ip, null)
        s = stub("GET /servers/123" to (200 to j(mapOf("server" to emptyMap<String, Any>()))))
        check("Hetzner state: no status", ok(go { make(s).state() })?.state, "unknown")
        check("Hetzner: a bad id is never sent", err(go { HetznerServer("1/../2", T, s).state() }), CloudError.Unreadable(CloudProvider.hetzner))

        s = Stub(mapOf("POST /servers/123/actions/shutdown" to listOf(201 to j(mapOf("action" to mapOf("id" to 1)))), "POST /servers/123/actions/poweron" to listOf(201 to "{}")), T)
        ok(go { make(s).stop() }); ok(go { make(s).start() })
        check("Hetzner stop and start", s.lines, listOf("POST /servers/123/actions/shutdown", "POST /servers/123/actions/poweron"))
        check("Hetzner stop has no body", s.reqs.map { it.body }, listOf(null, null))
    }

    @Test fun allowance() {
        var s = stub("GET /servers/123" to (200 to server()))
        val a = ok(go { make(s).allowance(now) })!!
        check("Hetzner allowance: request", s.lines, listOf("GET /servers/123"))
        check("Hetzner allowance: numbers", listOf(a.allowanceGB, a.inBytes.toDouble(), a.outBytes.toDouble(), a.rate.toDouble()),
            listOf(20.0, 1000.0, 2_281_701_376.0, (2_281_701_376.0 / 228).toLong().toDouble()))
        check("Hetzner allowance: only out", listOf(a.outOnly, a.used == 2_281_701_376L), listOf(true, true))
        check("Hetzner allowance: the month", listOf(a.monthEnd, a.updated), listOf(DataAllowance.month(now).second, now))
        for ((name, v) in listOf("none" to 0, "null" to JsonNull)) {
            s = stub("GET /servers/123" to (200 to server(included = v)))
            check("Hetzner allowance: $name included", ok(go { make(s).allowance(now) }) == null, true)
        }
        s = stub("GET /servers/123" to (200 to server()))
        check("Hetzner allowance: the first hour", ok(go { make(s).allowance(DataAllowance.month(now).first) })?.rate, 2_281_701_376L)
    }

    private val wgPort = ServerPort("wireguard", "udp", 51820)

    @Test fun firewalls() {
        var s = stub("GET /servers/123" to (200 to server()), "GET /firewalls/7" to (200 to f7), p1, p2)
        val fws = ok(go { make(s).firewalls() })!!
        check("Hetzner firewalls: requests", s.lines, listOf("GET /servers/123", "GET /firewalls/7", "GET /servers?per_page=50&page=1", "GET /servers?per_page=50&page=2"))
        check("Hetzner firewalls: one", "${fws.size} ${fws.first().id} ${fws.first().name}", "1 7 web")
        check("Hetzner firewalls: the other server, named over two pages, and the label it is applied through", fws.first().others, listOf("osaka", "any server labelled vpn"))
        val rs = fws.first().rules
        check("Hetzner firewalls: rules in tcp or udp only", rs.map { "${it.protocol} ${it.fromPort}-${it.toPort}" }, listOf("tcp 22-22", "udp 51820-51820", "tcp 8000-8100", "tcp 1-65535"))
        check("Hetzner firewalls: ours", rs.map { it.ours }, listOf(false, true, false, false))
        check("Hetzner firewalls: firewall id", rs.map { it.firewall }, listOf("7", "7", "7", "7"))
        check("Hetzner firewalls: addresses", listOf(rs[0].cidrs ?: emptyList(), rs[0].ipv6Cidrs ?: emptyList()), listOf(listOf("0.0.0.0/0"), listOf("::/0")))
        s = stub("GET /servers/123" to (200 to server()), "GET /firewalls/7" to (200 to f8))
        val alone = ok(go { make(s).firewalls() })
        check("Hetzner firewalls: guarding only this one asks for no names", listOf(s.lines.size, alone?.first()?.others?.size ?: -1), listOf(2, 0))
        s = stub("GET /servers/123" to (200 to server(fws = emptyList())))
        check("Hetzner firewalls: none", ok(go { make(s).firewalls() })?.size, 0)
        s = stub("GET /servers/123" to (200 to server()), "GET /firewalls/7" to (200 to f7), p1,
            "GET /servers?per_page=50&page=2" to (200 to j(mapOf("servers" to emptyList<Any>(), "meta" to mapOf("pagination" to mapOf("next_page" to JsonNull))))))
        check("Hetzner firewalls: a server not listed has its id", ok(go { make(s).firewalls() })?.first()?.others, listOf("456", "any server labelled vpn"))

        // a label selector guards every server with the label, now or later: shared, even when it finds only this one,
        // or when the answer has no list of what it found
        val onlyMe = mapOf("type" to "label_selector", "label_selector" to mapOf("selector" to "env=vpn,role=x"), "applied_to_resources" to listOf(mapOf("type" to "server", "server" to mapOf("id" to 123))))
        val noList = mapOf("type" to "label_selector", "label_selector" to mapOf("selector" to "env=vpn"))
        for ((what, a) in listOf("finds only this one" to onlyMe, "has no list of what it found" to noList)) {
            s = stub("GET /servers/123" to (200 to server()), "GET /firewalls/7" to (200 to fwj(7, "w", listOf(rule("in", "tcp", "22")), listOf(me, a))))
            val one = ok(go { make(s).firewalls() })?.first()
            check("Hetzner firewalls: a label selector that $what is shared", one?.others?.size, 1)
            check("Hetzner firewalls: and named ($what)", one?.others?.first()?.startsWith("any server labelled env=vpn") ?: false, true)
            check("Hetzner firewalls: no list of servers asked ($what)", s.reqs.size, 2)
            check("Hetzner firewalls: the phone leaves it ($what)", one?.let { FirewallPlan.opening(wgPort, listOf(it)) }, one?.let { FirewallPlan.Opening.Shared(it) })
        }
        // what can't be read isn't "nobody else" or "no firewall"
        for ((what, f) in listOf(
            "no applied_to" to j(mapOf("firewall" to mapOf("id" to 7, "name" to "w", "rules" to emptyList<Any>()))),
            "an application of another kind" to fwj(7, "w", emptyList(), listOf(me, mapOf("type" to "something_new"))),
            "a server without its id" to fwj(7, "w", emptyList(), listOf(me, mapOf("type" to "server", "server" to emptyMap<String, Any>()))),
            "found servers of another shape" to fwj(7, "w", emptyList(), listOf(me, mapOf("type" to "label_selector", "label_selector" to mapOf("selector" to "x"), "applied_to_resources" to 3))),
            "no rules" to j(mapOf("firewall" to mapOf("id" to 7, "name" to "w", "applied_to" to listOf(me)))))) {
            s = stub("GET /servers/123" to (200 to server()), "GET /firewalls/7" to (200 to f))
            check("Hetzner firewalls: $what is unreadable", err(go { make(s).firewalls() }), CloudError.Unreadable(CloudProvider.hetzner))
        }
        s = stub("GET /servers/123" to (200 to j(mapOf("server" to mapOf("id" to 123, "status" to "running", "public_net" to mapOf("ipv4" to mapOf("ip" to "203.0.113.5")))))))
        check("Hetzner firewalls: no list of them is unreadable, not none", err(go { make(s).firewalls() }), CloudError.Unreadable(CloudProvider.hetzner))
        s = stub("GET /servers/123" to (200 to server()), "GET /firewalls/7" to (404 to j(mapOf("error" to mapOf("message" to "firewall not found")))))
        check("Hetzner firewalls: one not found", err(go { make(s).firewalls() }), CloudError.NotFound(CloudProvider.hetzner, "firewall not found"))
        s = stub("GET /servers/123" to (200 to server()), "GET /firewalls/7" to (200 to fwj(7, "w", listOf(rule("in", "tcp", "x")), listOf(me))))
        check("Hetzner firewalls: a port that isn't one", err(go { make(s).firewalls() }), CloudError.Unreadable(CloudProvider.hetzner))
        s = stub("GET /servers/123" to (200 to server()), "GET /firewalls/7" to (200 to "{\"firewall\": 3}"))
        check("Hetzner firewalls: a firewall of another shape", err(go { make(s).firewalls() }), CloudError.Unreadable(CloudProvider.hetzner))
    }

    private val fw8 = CloudFirewall("8", "alone", emptyList(), emptyList())
    private val kept = """{"direction":"in","protocol":"tcp","port":"22","source_ips":["0.0.0.0/0","::/0"]}"""
    private val wg = """{"description":"VPN Sync: WireGuard","direction":"in","protocol":"udp","port":"51820","source_ips":["0.0.0.0/0","::/0"]}"""
    private val tcpOther = """{"description":"VPN Sync: other","direction":"in","protocol":"tcp","port":"51820","source_ips":["0.0.0.0/0","::/0"]}"""
    private val out = """{"direction":"out","protocol":"tcp","port":"443","destination_ips":["0.0.0.0/0"]}"""
    private fun setRules8(get: String = f8) = Stub(mapOf("GET /firewalls/8" to listOf(200 to get), "POST /firewalls/8/actions/set_rules" to listOf(201 to "{}")), T)

    @Test fun openAndClose() {
        var s = setRules8()
        ok(go { make(s).open(PortRule(8000, 8100, "udp"), fw8, "VPN Sync: Reality") })
        check("Hetzner open: requests", s.lines, listOf("GET /firewalls/8", "POST /firewalls/8/actions/set_rules"))
        val added = """{"description":"VPN Sync: Reality","direction":"in","protocol":"udp","port":"8000-8100","source_ips":["0.0.0.0/0","::/0"]}"""
        check("Hetzner open: every rule is kept, the new one added", s.reqs[1].body, canon("""{"rules":[$kept,$wg,$tcpOther,$out,$added]}"""))
        s = setRules8()
        ok(go { make(s).open(PortRule(443, 443, "tcp"), fw8, "VPN Sync: Reality") })
        check("Hetzner open: one port", s.reqs[1].body?.contains("\"port\":\"443\"") ?: false, true)
        s = setRules8()
        ok(go { make(s).close(PortRule(51820, 51820, "udp", ours = true), fw8) })
        check("Hetzner close: requests", s.lines, listOf("GET /firewalls/8", "POST /firewalls/8/actions/set_rules"))
        check("Hetzner close: only our rule for that protocol and port goes", s.reqs[1].body, canon("""{"rules":[$kept,$tcpOther,$out]}"""))
        s = setRules8()
        ok(go { make(s).close(PortRule(22, 22, "tcp"), fw8) })
        check("Hetzner close: a rule that isn't ours stays", s.reqs[1].body, canon("""{"rules":[$kept,$wg,$tcpOther,$out]}"""))
        s = Stub(mapOf("GET /firewalls/8" to listOf(200 to f8), "POST /firewalls/8/actions/set_rules" to listOf(422 to j(mapOf("error" to mapOf("message" to "too many rules"))))), T)
        check("Hetzner open: the API's reason", err(go { make(s).open(PortRule(1, 1, "tcp"), fw8, "x") }), CloudError.Api(CloudProvider.hetzner, "too many rules"))
        check("Hetzner open: a firewall id that isn't a number", err(go { make(s).close(PortRule(1, 1, "tcp"), CloudFirewall("8/x", "", emptyList(), emptyList())) }), CloudError.Unreadable(CloudProvider.hetzner))
        check("Hetzner: the header and no token elsewhere", s.reqs.all { it.auth == "Bearer $T" }, true)
    }

    /** set_rules has every other rule back as it was: icmp, esp, gre, a rule out, SSH's. */
    @Test fun otherRulesComeBack() {
        val fw9 = CloudFirewall("9", "odd", emptyList(), emptyList())
        val odd: List<Map<String, Any?>> = listOf(
            mapOf("direction" to "in", "protocol" to "icmp", "port" to JsonNull, "source_ips" to listOf("0.0.0.0/0", "::/0"), "destination_ips" to emptyList<String>(), "description" to "ping"),
            mapOf("direction" to "in", "protocol" to "esp", "port" to JsonNull, "source_ips" to listOf("198.51.100.0/24"), "destination_ips" to emptyList<String>(), "description" to JsonNull),
            mapOf("direction" to "in", "protocol" to "gre", "port" to JsonNull, "source_ips" to listOf("198.51.100.7/32"), "destination_ips" to emptyList<String>(), "description" to JsonNull),
            mapOf("direction" to "out", "protocol" to "udp", "port" to "53", "source_ips" to emptyList<String>(), "destination_ips" to listOf("9.9.9.9/32", "2620:fe::fe/128"), "description" to "dns"),
            mapOf("direction" to "in", "protocol" to "tcp", "port" to "22", "source_ips" to listOf("0.0.0.0/0", "::/0"), "destination_ips" to emptyList<String>(), "description" to JsonNull))
        val oddBack = listOf("""{"description":"ping","direction":"in","protocol":"icmp","source_ips":["0.0.0.0/0","::/0"]}""",
            """{"direction":"in","protocol":"esp","source_ips":["198.51.100.0/24"]}""",
            """{"direction":"in","protocol":"gre","source_ips":["198.51.100.7/32"]}""",
            """{"description":"dns","destination_ips":["9.9.9.9/32","2620:fe::fe/128"],"direction":"out","port":"53","protocol":"udp"}""",
            """{"direction":"in","port":"22","protocol":"tcp","source_ips":["0.0.0.0/0","::/0"]}""").joinToString(",")
        val wgAdded = """{"description":"VPN Sync: WireGuard","direction":"in","port":"51820","protocol":"udp","source_ips":["0.0.0.0/0","::/0"]}"""
        fun stub9(f: String) = Stub(mapOf("GET /firewalls/9" to listOf(200 to f), "POST /firewalls/9/actions/set_rules" to listOf(201 to "{}")), T)
        var s = stub9(fwj(9, "odd", odd, listOf(me)))
        ok(go { make(s).open(PortRule(51820, 51820, "udp"), fw9, "VPN Sync: WireGuard") })
        check("Hetzner open: icmp, esp, gre and a rule out come back as they were", s.reqs.last().body, canon("""{"rules":[$oddBack,$wgAdded]}"""))
        // a field this doesn't know (one Hetzner added since) isn't dropped from every rule: nothing is written
        val unknown = odd + mapOf("direction" to "in", "protocol" to "tcp", "port" to "80", "source_ips" to listOf("0.0.0.0/0"), "destination_ips" to emptyList<String>(), "description" to JsonNull, "new_field" to "x")
        val unknownNull = odd + mapOf("direction" to "in", "protocol" to "tcp", "port" to "80", "source_ips" to listOf("0.0.0.0/0"), "destination_ips" to emptyList<String>(), "description" to JsonNull, "new_field" to JsonNull)
        for ((what, f, writes) in listOf(
            Triple("a field it doesn't know", fwj(9, "odd", unknown, listOf(me)), false),
            Triple("no list of rules", j(mapOf("firewall" to mapOf("id" to 9, "name" to "odd", "applied_to" to listOf(me)))), false),
            Triple("rules of another shape", j(mapOf("firewall" to mapOf("id" to 9, "name" to "odd", "rules" to listOf(1, 2), "applied_to" to listOf(me)))), false),
            Triple("a field it doesn't know, but empty", fwj(9, "odd", unknownNull, listOf(me)), true))) {
            for (change in listOf("open", "close")) {
                s = stub9(f)
                val r = if (change == "open") go { make(s).open(PortRule(51820, 51820, "udp"), fw9, "VPN Sync: WireGuard") }
                    else go { make(s).close(PortRule(51820, 51820, "udp"), fw9) }
                check("Hetzner $change: $what", listOf(err(r) == CloudError.Unreadable(CloudProvider.hetzner), s.lines.contains("POST /firewalls/9/actions/set_rules")), listOf(!writes, writes))
            }
        }
    }

    /** A rule put back after a stop has its own sources; a close takes away only the rule with the sources it names. */
    @Test fun narrowedRules() {
        var s = setRules8()
        ok(go { make(s).open(PortRule(51820, 51820, "udp", listOf("203.0.113.4/32"), emptyList(), firewall = "8", ours = true), fw8, "VPN Sync: WireGuard") })
        check("Hetzner open: a narrowed rule as it was",
            s.reqs[1].body?.contains(canon("""{"description":"VPN Sync: WireGuard","direction":"in","port":"51820","protocol":"udp","source_ips":["203.0.113.4/32"]}""") + "]") ?: false, true)
        val narrowWG = """{"description":"VPN Sync: WireGuard","direction":"in","protocol":"udp","port":"51820","source_ips":["203.0.113.4/32"]}"""
        val f8b = fwj(8, "alone", f8rules + mapOf("description" to "VPN Sync: WireGuard", "direction" to "in", "protocol" to "udp", "port" to "51820",
            "source_ips" to listOf("203.0.113.4/32"), "destination_ips" to emptyList<String>()), listOf(me))
        s = setRules8(f8b)
        ok(go { make(s).close(PortRule(51820, 51820, "udp", listOf("203.0.113.4/32"), emptyList(), firewall = "8", ours = true), fw8) })
        check("Hetzner close: only the rule with those sources", s.reqs[1].body, canon("""{"rules":[$kept,$wg,$tcpOther,$out]}"""))
        s = setRules8(f8b)
        ok(go { make(s).close(PortRule(51820, 51820, "udp", listOf("0.0.0.0/0"), listOf("::/0"), firewall = "8", ours = true), fw8) })
        check("Hetzner close: and the other one", s.reqs[1].body, canon("""{"rules":[$kept,$tcpOther,$out,$narrowWG]}"""))
        s = stub("GET /servers/123" to (200 to server()), "GET /firewalls/7" to (200 to f8b))
        val both = ok(go { make(s).firewalls() })
        check("Hetzner: a stop saves both of ours for the port", both?.let { FirewallPlan.closable(wgPort, CloudProvider.hetzner, it).map { c -> c.rule.cidrs ?: emptyList() } },
            listOf(listOf("0.0.0.0/0"), listOf("203.0.113.4/32")))
    }
}
