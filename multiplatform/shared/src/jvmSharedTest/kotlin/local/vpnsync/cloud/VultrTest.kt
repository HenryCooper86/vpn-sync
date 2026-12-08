package local.vpnsync.cloud

import kotlin.test.Test
import kotlinx.serialization.json.JsonNull
import local.vpnsync.model.DataAllowance
import local.vpnsync.model.ModelTest
import local.vpnsync.model.ServerPort

/** Port of vultr() in tests/test_shared.swift. */
class VultrTest : ModelTest() {
    private val T = "vu_SECRET_token_0123456789ABCDEF"
    private val id = "cb676a46-66fd-4dfb-b839-443f2e6c0b60"
    private val other = "11111111-2222-4333-8444-555555555555"
    private val third = "66666666-7777-4888-8999-000000000000"
    private val grp = "1b4f2c3d-0000-4000-8000-000000000001"
    private fun make(s: Stub) = VultrServer(id, T, s, 0.0)
    private fun inst(status: String = "active", power: String = "running", ip: String = "192.0.2.9", group: String = grp, gb: Int = 1000) =
        j(mapOf("instance" to mapOf("id" to id, "status" to status, "power_status" to power, "server_status" to "ok", "main_ip" to ip, "firewall_group_id" to group,
            "allowed_bandwidth" to gb, "label" to "me")))
    private fun r(rid: Int, type: String, proto: String, port: String, notes: String = "", action: String = "accept"): MutableMap<String, Any?> =
        mutableMapOf("id" to rid, "ip_type" to type, "protocol" to proto, "port" to port, "subnet" to if (type == "v4") "0.0.0.0" else "::", "subnet_size" to 0,
            "source" to "", "action" to action, "notes" to notes)
    private val rules1 = j(mapOf("firewall_rules" to listOf(r(1, "v4", "tcp", "22"), r(2, "v6", "tcp", "22"), r(3, "v4", "udp", "51820", "VPN Sync: WireGuard")),
        "meta" to mapOf("total" to 7, "links" to mapOf("next" to "NEXT==", "prev" to ""))))
    private val rules2 = j(mapOf("firewall_rules" to listOf(r(4, "v6", "udp", "51820", "VPN Sync: WireGuard"), r(5, "v4", "TCP", "8000:8100"), r(6, "v4", "icmp", ""),
        r(7, "v4", "tcp", "9", action = "drop")), "meta" to mapOf("links" to mapOf("next" to "", "prev" to "x"))))
    private val rkey1 = "GET /firewalls/$grp/rules?per_page=500"
    private val rkey2 = "GET /firewalls/$grp/rules?per_page=500&cursor=NEXT%3D%3D"
    private val group = j(mapOf("firewall_group" to mapOf("id" to grp, "description" to "vpn group", "instance_count" to 3)))
    private val list = j(mapOf("instances" to listOf(mapOf("id" to id, "label" to "me", "firewall_group_id" to grp), mapOf("id" to other, "label" to "osaka", "firewall_group_id" to grp),
        mapOf("id" to third, "label" to "", "hostname" to "x", "firewall_group_id" to "elsewhere")), "meta" to mapOf("links" to mapOf("next" to ""))))
    private val wgPort = ServerPort("wireguard", "udp", 51820)
    private val provider = CloudProvider.vultr

    private fun stub(vararg t: Pair<String, Pair<Int, String>>) = Stub(t.associate { it.first to listOf(it.second) }, T)

    @Test fun errorsOfTheProvider() {
        errors("Vultr", provider, T, "GET /instances/$id", inst(), { j(mapOf("error" to it, "status" to 500)) }, ::make)
    }

    @Test fun stateStopStart() {
        var s = stub("GET /instances/$id" to (200 to inst()))
        check("Vultr state", ok(go { make(s).state() }), CloudInstance("running", "192.0.2.9", true))
        check("Vultr state: request", s.lines, listOf("GET /instances/$id"))
        for ((status, power, word) in listOf(Triple("pending", "running", "pending"), Triple("resizing", "running", "pending"), Triple("active", "stopped", "stopped"),
            Triple("installingbooting", "running", "installingbooting"), Triple("active", "starting", "active"))) {
            s = stub("GET /instances/$id" to (200 to inst(status, power)))
            check("Vultr state: $status $power", ok(go { make(s).state() })?.state, word)
        }
        s = stub("GET /instances/$id" to (200 to inst(ip = "0.0.0.0")))
        check("Vultr state: no address yet", ok(go { make(s).state() })?.ip, null)
        check("Vultr: a bad id is never sent", err(go { VultrServer("x/../y", T, s).state() }), CloudError.Unreadable(provider))

        s = stub("POST /instances/$id/halt" to (204 to ""), "POST /instances/$id/start" to (204 to ""))
        ok(go { make(s).stop() }); ok(go { make(s).start() })
        check("Vultr stop and start", s.lines, listOf("POST /instances/$id/halt", "POST /instances/$id/start"))
    }

    private fun day(i: Int, o: Int) = mapOf("incoming_bytes" to i, "outgoing_bytes" to o)

    @Test fun allowance() {
        val bw = j(mapOf("bandwidth" to mapOf("2026-11-29" to day(5, 100), "2026-12-01" to day(10, 1000), "2026-12-08" to day(20, 2000), "2026-12-09" to day(30, 3000), "2026-12-10" to day(40, 4000))))
        var s = stub("GET /instances/$id" to (200 to inst()), "GET /instances/$id/bandwidth" to (200 to bw))
        val a = ok(go { make(s).allowance(now) })!!
        check("Vultr allowance: requests", s.lines, listOf("GET /instances/$id", "GET /instances/$id/bandwidth"))
        check("Vultr allowance: month's data (not November's)", listOf(a.allowanceGB, a.inBytes.toDouble(), a.outBytes.toDouble()), listOf(1000.0, 100.0, 10000.0))
        check("Vultr allowance: rate over the last days", a.rate, 46L)      // 9000 B out since Dec 2 12:00, over 7 days and a day
        check("Vultr allowance: only out, the month", listOf(a.outOnly, a.monthEnd == DataAllowance.month(now).second, a.updated == now), listOf(true, true, true))
        s = stub("GET /instances/$id" to (200 to inst(gb = 0)))
        check("Vultr allowance: none, no bandwidth asked", "${ok(go { make(s).allowance(now) }) == null} ${s.reqs.size}", "true 1")
        s = stub("GET /instances/$id" to (200 to inst()), "GET /instances/$id/bandwidth" to (200 to j(mapOf("bandwidth" to mapOf("soon" to day(1, 1))))))
        check("Vultr allowance: a day that isn't one", err(go { make(s).allowance(now) }), CloudError.Unreadable(provider))
        s = stub("GET /instances/$id" to (200 to inst()), "GET /instances/$id/bandwidth" to (200 to "{}"))
        check("Vultr allowance: no bandwidth", err(go { make(s).allowance(now) }), CloudError.Unreadable(provider))
    }

    @Test fun firewalls() {
        var s = stub("GET /instances/$id" to (200 to inst()), "GET /firewalls/$grp" to (200 to group), rkey1 to (200 to rules1), rkey2 to (200 to rules2),
            "GET /instances?per_page=500" to (200 to list))
        val fws = ok(go { make(s).firewalls() })!!
        check("Vultr firewalls: requests", s.lines, listOf("GET /instances/$id", "GET /firewalls/$grp", "GET /firewalls/$grp/rules?per_page=500",
            "GET /firewalls/$grp/rules?per_page=500&cursor=NEXT%3D%3D", "GET /instances?per_page=500"))
        check("Vultr firewalls: the group", "${fws.size} ${fws.first().id} ${fws.first().name}", "1 $grp vpn group")
        check("Vultr firewalls: others, and how many weren't found", fws.first().others, listOf("osaka", "1 more"))
        val rs = fws.first().rules
        check("Vultr firewalls: IPv4 and IPv6 are one rule", rs.map { "${it.protocol} ${it.fromPort}-${it.toPort}" }, listOf("tcp 22-22", "udp 51820-51820", "tcp 8000-8100"))
        check("Vultr firewalls: both ids", rs.map { it.ids }, listOf(listOf("1", "2"), listOf("3", "4"), listOf("5")))
        check("Vultr firewalls: ours", rs.map { it.ours }, listOf(false, true, false))
        check("Vultr firewalls: firewall id", rs.map { it.firewall }, listOf(grp, grp, grp))
        check("Vultr firewalls: sources", listOf(rs[0].cidrs ?: emptyList(), rs[0].ipv6Cidrs ?: emptyList(), rs[2].ipv6Cidrs ?: emptyList()),
            listOf(listOf("0.0.0.0/0"), listOf("::/0"), emptyList()))
        s = stub("GET /instances/$id" to (200 to inst(group = "")))
        check("Vultr firewalls: none", listOf(ok(go { make(s).firewalls() })?.size, s.reqs.size), listOf(0, 1))
        s = stub("GET /instances/$id" to (200 to inst()), "GET /firewalls/$grp" to (200 to j(mapOf("firewall_group" to mapOf("id" to grp, "description" to "", "instance_count" to 1)))), rkey1 to (200 to rules2))
        val single = ok(go { make(s).firewalls() })?.first()
        check("Vultr firewalls: alone, no list of instances", "${s.reqs.size} ${single?.others?.size ?: -1} ${single?.name == grp}", "3 0 true")
        s = stub("GET /instances/$id" to (200 to inst(group = "../x")))
        check("Vultr firewalls: an odd group id", err(go { make(s).firewalls() }), CloudError.Unreadable(provider))
        s = stub("GET /instances/$id" to (200 to inst()), "GET /firewalls/$grp" to (200 to group), rkey1 to (200 to j(mapOf("firewall_rules" to listOf(r(1, "v4", "tcp", "x")), "meta" to emptyMap<String, Any>()))))
        check("Vultr firewalls: a port that isn't one", err(go { make(s).firewalls() }), CloudError.Unreadable(provider))
        s = stub("GET /instances/$id" to (200 to inst()), "GET /firewalls/$grp" to (200 to group),
            rkey1 to (200 to j(mapOf("firewall_rules" to listOf(r(1, "v4", "tcp", "22")), "meta" to mapOf("links" to mapOf("next" to "SAME"))))),
            "GET /firewalls/$grp/rules?per_page=500&cursor=SAME" to (200 to j(mapOf("firewall_rules" to listOf(r(2, "v6", "tcp", "22")), "meta" to mapOf("links" to mapOf("next" to "SAME"))))),
            "GET /instances?per_page=500" to (200 to list))
        check("Vultr firewalls: a cursor that comes round again ends the list", listOf(ok(go { make(s).firewalls() })?.first()?.rules?.size, s.reqs.size), listOf(1, 5))
        // how many instances share the group, unread, isn't "only this one"
        for ((what, count) in listOf("missing" to null, "null" to JsonNull)) {
            val g = mutableMapOf<String, Any?>("id" to grp, "description" to "vpn group")
            if (count != null) g["instance_count"] = count
            s = stub("GET /instances/$id" to (200 to inst()), "GET /firewalls/$grp" to (200 to j(mapOf("firewall_group" to g))), rkey1 to (200 to rules2))
            check("Vultr firewalls: instance_count $what is unreadable", err(go { make(s).firewalls() }), CloudError.Unreadable(provider))
        }
        s = stub("GET /instances/$id" to (200 to j(mapOf("instance" to mapOf("id" to id, "status" to "active")))))
        check("Vultr firewalls: no firewall_group_id is unreadable, not none", err(go { make(s).firewalls() }), CloudError.Unreadable(provider))
        s = stub("GET /instances/$id" to (200 to j(mapOf("instance" to mapOf("id" to id, "firewall_group_id" to JsonNull)))))
        check("Vultr firewalls: a null group is none", ok(go { make(s).firewalls() })?.size, 0)
        // a rule for "cloudflare" (or a load balancer) lets only those in
        val cf = r(9, "v4", "udp", "51820", "VPN Sync: WireGuard"); cf["source"] = "cloudflare"; cf["subnet"] = ""; cf["subnet_size"] = 0
        s = stub("GET /instances/$id" to (200 to inst()), "GET /firewalls/$grp" to (200 to j(mapOf("firewall_group" to mapOf("id" to grp, "description" to "", "instance_count" to 1)))),
            rkey1 to (200 to j(mapOf("firewall_rules" to listOf(cf), "meta" to emptyMap<String, Any>()))))
        val cfw = ok(go { make(s).firewalls() })
        check("Vultr firewalls: its source is kept", cfw?.first()?.rules?.first()?.cidrs, listOf("source:cloudflare"))
        check("Vultr firewalls: and it is the owner's narrowing", cfw?.let { FirewallPlan.opening(wgPort, it) }, cfw?.let { FirewallPlan.Opening.Restricted(it[0]) })
        check("Vultr firewalls: and isn't taken away", cfw?.let { FirewallPlan.closable(wgPort, provider, it).size }, 0)
    }

    @Test fun openAndClose() {
        val f = CloudFirewall(grp, "vpn group", emptyList(), emptyList())
        var s = Stub(mapOf("POST /firewalls/$grp/rules" to listOf(201 to j(mapOf("firewall_rule" to mapOf("id" to 8))), 201 to j(mapOf("firewall_rule" to mapOf("id" to 9))))), T)
        ok(go { make(s).open(PortRule(51820, 51820, "udp"), f, "VPN Sync: WireGuard") })
        check("Vultr open: one rule for IPv4, one for IPv6", s.lines, listOf("POST /firewalls/$grp/rules", "POST /firewalls/$grp/rules"))
        check("Vultr open: bodies", s.reqs.map { it.body }, listOf(
            canon("""{"ip_type":"v4","protocol":"udp","subnet":"0.0.0.0","subnet_size":0,"port":"51820","notes":"VPN Sync: WireGuard"}"""),
            canon("""{"ip_type":"v6","protocol":"udp","subnet":"::","subnet_size":0,"port":"51820","notes":"VPN Sync: WireGuard"}""")))
        s = Stub(mapOf("POST /firewalls/$grp/rules" to listOf(201 to "{}")), T)
        ok(go { make(s).open(PortRule(8000, 8100, "tcp"), f, "VPN Sync: Reality") })
        check("Vultr open: a range has a colon", s.reqs.map { it.body?.contains("\"port\":\"8000:8100\"") ?: false }, listOf(true, true))
        s = Stub(mapOf("POST /firewalls/$grp/rules" to listOf(201 to "{}", 400 to j(mapOf("error" to "Invalid subnet", "status" to 400)))), T)
        check("Vultr open: IPv6 that fails is told", err(go { make(s).open(PortRule(22, 22, "tcp"), f, "x") }), CloudError.Api(provider, "Invalid subnet"))
        // a rule put back as it was (an office's address), the half that is missing only, never "source:…"
        s = Stub(mapOf("POST /firewalls/$grp/rules" to listOf(201 to "{}")), T)
        ok(go { make(s).open(PortRule(51820, 51820, "udp", listOf("203.0.113.4/32"), listOf("2001:db8::/48"), ours = true), f, "VPN Sync: WireGuard") })
        check("Vultr open: a narrowed rule with its own sources", s.reqs.map { it.body }, listOf(
            canon("""{"ip_type":"v4","protocol":"udp","subnet":"203.0.113.4","subnet_size":32,"port":"51820","notes":"VPN Sync: WireGuard"}"""),
            canon("""{"ip_type":"v6","protocol":"udp","subnet":"2001:db8::","subnet_size":48,"port":"51820","notes":"VPN Sync: WireGuard"}""")))
        s = Stub(mapOf("POST /firewalls/$grp/rules" to listOf(201 to "{}")), T)
        ok(go { make(s).open(PortRule(51820, 51820, "udp", listOf("0.0.0.0/0"), emptyList()), f, "VPN Sync: WireGuard") })
        check("Vultr open: IPv4 only, where IPv6 is open already", s.reqs.map { it.body },
            listOf(canon("""{"ip_type":"v4","protocol":"udp","subnet":"0.0.0.0","subnet_size":0,"port":"51820","notes":"VPN Sync: WireGuard"}""")))
        s = Stub(mapOf("POST /firewalls/$grp/rules" to listOf(201 to "{}")), T)
        check("Vultr open: a source it can't write", err(go { make(s).open(PortRule(1, 1, "udp", listOf("0.0.0.0/0", "source:cloudflare")), f, "x") }), CloudError.Unreadable(provider))
        check("Vultr open: and nothing was sent", s.reqs.size, 0)
        s = Stub(mapOf("DELETE /firewalls/$grp/rules/3" to listOf(204 to ""), "DELETE /firewalls/$grp/rules/4" to listOf(204 to "")), T)
        ok(go { make(s).close(PortRule(51820, 51820, "udp", firewall = grp, ours = true, ids = listOf("3", "4")), f) })
        check("Vultr close: each id", s.lines, listOf("DELETE /firewalls/$grp/rules/3", "DELETE /firewalls/$grp/rules/4"))
        check("Vultr close: no ids", err(go { make(s).close(PortRule(1, 1, "tcp"), f) }), CloudError.Unreadable(provider))
        check("Vultr close: an id that isn't a number", err(go { make(s).close(PortRule(1, 1, "tcp", ids = listOf("3/../x")), f) }), CloudError.Unreadable(provider))
        check("Vultr close: a group that isn't one", err(go { make(s).close(PortRule(1, 1, "tcp", ids = listOf("3")), CloudFirewall("../x", "", emptyList(), emptyList())) }), CloudError.Unreadable(provider))
    }

    @Test fun theTokenWasOnlyInAuthorizationHeaders() {
        // (every stub of the Hetzner, DigitalOcean and Vultr tests has counted into these)
        check("the token was only in Authorization headers", listOf(Stub.tokenLeaks, Stub.wrongAuth), listOf(0, 0))
    }
}
