package local.vpnsync.cloud

import kotlin.test.Test
import local.vpnsync.model.ModelTest
import local.vpnsync.model.ServerPort

/** Port of digitalOcean() in tests/test_shared.swift. */
class DigitalOceanTest : ModelTest() {
    private val T = "do_SECRET_token_0123456789abcdef"
    private fun make(s: Stub) = DigitalOceanServer("111", T, s, 0.0)
    private fun droplet(status: String = "active", tags: List<String> = listOf("vpn")) =
        j(mapOf("droplet" to mapOf("id" to 111, "name" to "d1", "status" to status, "tags" to tags,
            "networks" to mapOf("v4" to listOf(mapOf("type" to "private", "ip_address" to "10.0.0.2"), mapOf("type" to "public", "ip_address" to "198.51.100.7")), "v6" to emptyList<Any>()))))
    private fun rule(proto: String, ports: String, addr: List<String> = world, action: String? = null, extra: Map<String, Any?> = emptyMap()): Map<String, Any?> {
        val r = mutableMapOf<String, Any?>("protocol" to proto, "ports" to ports, "sources" to (mapOf<String, Any?>("addresses" to addr) + extra))
        if (action != null) r["action"] = action
        return r
    }
    private fun fw(id: String, name: String, ids: List<Int>, tags: List<String>, rules: List<Any?>): Map<String, Any?> =
        mapOf("id" to id, "name" to name, "droplet_ids" to ids, "tags" to tags, "inbound_rules" to rules, "outbound_rules" to emptyList<Any>())

    private val a = fw("aaa-1", "alone", listOf(111), emptyList(), listOf(rule("tcp", "443"), rule("tcp", "22", listOf("203.0.113.0/24")), rule("udp", "8000-9000", action = "deny"),
        rule("icmp", "0"), rule("tcp", "0", listOf("0.0.0.0/0"))))
    private val b = fw("bbb-2", "tagged", emptyList(), listOf("vpn"), listOf(rule("udp", "51820", listOf("0.0.0.0/0"))))
    private val c = fw("ccc-3", "other", listOf(999), emptyList(), listOf(rule("tcp", "80")))
    private val page2 = "https://api.digitalocean.com/v2/firewalls?page=2&per_page=200"
    private val fl1 = j(mapOf("firewalls" to listOf(a), "links" to mapOf("pages" to mapOf("next" to page2, "last" to page2))))
    private val fl2 = j(mapOf("firewalls" to listOf(b, c), "links" to mapOf("pages" to emptyMap<String, Any>())))
    private val dl1 = j(mapOf("droplets" to listOf(mapOf("id" to 111, "name" to "d1", "tags" to listOf("vpn")), mapOf("id" to 222, "name" to "d2", "tags" to listOf("vpn", "x"))),
        "links" to mapOf("pages" to mapOf("next" to "https://api.digitalocean.com/v2/droplets?page=2&per_page=200"))))
    private val dl2 = j(mapOf("droplets" to listOf(mapOf("id" to 333, "name" to "d3", "tags" to emptyList<String>())), "links" to emptyMap<String, Any>()))

    private fun stub(vararg t: Pair<String, Pair<Int, String>>) = Stub(t.associate { it.first to listOf(it.second) }, T)
    private val fwList = "GET /firewalls?per_page=200&page=1"
    private val dropletList = "GET /droplets?per_page=200&page=1"

    @Test fun errorsOfTheProvider() {
        errors("DigitalOcean", CloudProvider.digitalocean, T, "GET /droplets/111", droplet(), { j(mapOf("id" to "x", "message" to it)) }, ::make)
    }

    @Test fun stateStopStart() {
        var s = stub("GET /droplets/111" to (200 to droplet()))
        check("DigitalOcean state", ok(go { make(s).state() }), CloudInstance("running", "198.51.100.7", true))
        check("DigitalOcean state: request", s.lines, listOf("GET /droplets/111"))
        for ((api, word) in listOf("off" to "stopped", "new" to "pending", "archive" to "archive")) {
            s = stub("GET /droplets/111" to (200 to droplet(api)))
            check("DigitalOcean state: $api", ok(go { make(s).state() })?.state, word)
        }
        s = stub("GET /droplets/111" to (200 to j(mapOf("droplet" to mapOf("status" to "new", "networks" to mapOf("v4" to listOf(mapOf("type" to "private", "ip_address" to "10.0.0.2"))))))))
        check("DigitalOcean state: no public address", ok(go { make(s).state() })?.ip, null)
        check("DigitalOcean: a bad id is never sent", err(go { DigitalOceanServer("a", T, s).state() }), CloudError.Unreadable(CloudProvider.digitalocean))

        s = Stub(mapOf("POST /droplets/111/actions" to listOf(201 to j(mapOf("action" to mapOf("id" to 1))), 201 to "{}")), T)
        ok(go { make(s).stop() }); ok(go { make(s).start() })
        check("DigitalOcean stop and start", s.lines, listOf("POST /droplets/111/actions", "POST /droplets/111/actions"))
        check("DigitalOcean stop and start: bodies", s.reqs.map { it.body }, listOf(canon("""{"type":"shutdown"}"""), canon("""{"type":"power_on"}""")))

        s = Stub(emptyMap(), T)
        check("DigitalOcean allowance: none, and no request", listOf(ok(go { make(s).allowance(now) }) == null, s.reqs.isEmpty()), listOf(true, true))
    }

    @Test fun firewalls() {
        var s = stub("GET /droplets/111" to (200 to droplet()), fwList to (200 to fl1), "GET /firewalls?per_page=200&page=2" to (200 to fl2),
            dropletList to (200 to dl1), "GET /droplets?per_page=200&page=2" to (200 to dl2))
        val fws = ok(go { make(s).firewalls() })!!
        check("DigitalOcean firewalls: requests", s.lines, listOf("GET /droplets/111", fwList, "GET /firewalls?per_page=200&page=2", dropletList, "GET /droplets?per_page=200&page=2"))
        check("DigitalOcean firewalls: those that guard it, by id or by tag", fws.map { it.id }, listOf("aaa-1", "bbb-2"))
        check("DigitalOcean firewalls: others", fws.map { it.others }, listOf(emptyList(), listOf("d2")))
        check("DigitalOcean firewalls: names", fws.map { it.name }, listOf("alone", "tagged"))
        check("DigitalOcean firewalls: rules (tcp and udp, allowed)", fws[0].rules.map { "${it.protocol} ${it.fromPort}-${it.toPort}" }, listOf("tcp 443-443", "tcp 22-22", "tcp 1-65535"))
        check("DigitalOcean firewalls: never ours", fws.flatMap { f -> f.rules.map { it.ours } }, listOf(null, null, null, null))
        check("DigitalOcean firewalls: firewall id", fws[1].rules.map { it.firewall }, listOf("bbb-2"))
        check("DigitalOcean firewalls: addresses", listOf(fws[0].rules[0].cidrs ?: emptyList(), fws[0].rules[0].ipv6Cidrs ?: emptyList(), fws[0].rules[1].cidrs ?: emptyList()),
            listOf(listOf("0.0.0.0/0"), listOf("::/0"), listOf("203.0.113.0/24")))
        s = stub("GET /droplets/111" to (200 to droplet(tags = emptyList())), fwList to (200 to j(mapOf("firewalls" to listOf(a, c), "links" to emptyMap<String, Any>()))))
        val one = ok(go { make(s).firewalls() })
        check("DigitalOcean firewalls: only itself, no list of droplets", listOf(one?.size ?: 0, s.reqs.size, one?.first()?.others?.size ?: -1), listOf(1, 2, 0))
        s = stub("GET /droplets/111" to (200 to droplet(tags = emptyList())), fwList to (200 to j(mapOf("firewalls" to listOf(c), "links" to emptyMap<String, Any>()))))
        check("DigitalOcean firewalls: none", ok(go { make(s).firewalls() })?.size, 0)
        s = stub("GET /droplets/111" to (200 to droplet(tags = emptyList())), fwList to (200 to j(mapOf("firewalls" to listOf(fw("z", "z", listOf(111, 5), emptyList(), emptyList())), "links" to emptyMap<String, Any>()))),
            dropletList to (200 to dl2))
        check("DigitalOcean firewalls: a droplet not listed has its id", ok(go { make(s).firewalls() })?.first()?.others, listOf("5"))
        s = stub("GET /droplets/111" to (200 to droplet()), fwList to (200 to j(mapOf("links" to emptyMap<String, Any>()))))
        check("DigitalOcean firewalls: a list of another shape", err(go { make(s).firewalls() }), CloudError.Unreadable(CloudProvider.digitalocean))
        // droplets, tags or rules that can't be read aren't "none"
        for ((what, f) in listOf(
            "droplet ids" to mapOf("id" to "z", "name" to "z", "droplet_ids" to "111", "tags" to emptyList<String>(), "inbound_rules" to emptyList<Any>()),
            "tags" to mapOf("id" to "z", "name" to "z", "droplet_ids" to listOf(111), "tags" to 3, "inbound_rules" to emptyList<Any>()),
            "rules" to mapOf("id" to "z", "name" to "z", "droplet_ids" to listOf(111), "tags" to emptyList<String>(), "inbound_rules" to listOf("x")))) {
            s = stub("GET /droplets/111" to (200 to droplet(tags = emptyList())), fwList to (200 to j(mapOf("firewalls" to listOf(f), "links" to emptyMap<String, Any>()))),
                dropletList to (200 to dl2))
            check("DigitalOcean firewalls: $what of another shape", err(go { make(s).firewalls() }), CloudError.Unreadable(CloudProvider.digitalocean))
        }
        s = stub("GET /droplets/111" to (200 to droplet(tags = emptyList())),
            fwList to (200 to j(mapOf("firewalls" to listOf(fw("z", "z", listOf(111), emptyList(), listOf(rule("udp", "51820", emptyList(), extra = mapOf("tags" to listOf("office")))))), "links" to emptyMap<String, Any>()))))
        val tagOnly = ok(go { make(s).firewalls() })
        check("DigitalOcean firewalls: a rule only for a tag lets nobody else in", tagOnly?.let { FirewallPlan.opening(ServerPort("wireguard", "udp", 51820), it) },
            tagOnly?.let { FirewallPlan.Opening.Restricted(it[0]) })
    }

    @Test fun openAndClose() {
        val f = CloudFirewall("aaa-1", "alone", emptyList(), emptyList())
        var s = Stub(mapOf("POST /firewalls/aaa-1/rules" to listOf(204 to "", 204 to "")), T)
        ok(go { make(s).open(PortRule(51820, 51820, "udp"), f, "VPN Sync: WireGuard") })
        ok(go { make(s).open(PortRule(8000, 8100, "tcp"), f, "VPN Sync: Reality") })
        check("DigitalOcean open: requests", s.lines, listOf("POST /firewalls/aaa-1/rules", "POST /firewalls/aaa-1/rules"))
        check("DigitalOcean open: bodies, no note (it has no room)", s.reqs.map { it.body }, listOf(
            canon("""{"inbound_rules":[{"protocol":"udp","ports":"51820","sources":{"addresses":["0.0.0.0/0","::/0"]}}]}"""),
            canon("""{"inbound_rules":[{"protocol":"tcp","ports":"8000-8100","sources":{"addresses":["0.0.0.0/0","::/0"]}}]}""")))
        s = Stub(mapOf("POST /firewalls/aaa-1/rules" to listOf(204 to "")), T)
        ok(go { make(s).open(PortRule(51820, 51820, "udp", listOf("0.0.0.0/0"), emptyList()), f, "VPN Sync: WireGuard") })
        check("DigitalOcean open: the rule's own sources (IPv4 only, beside a rule for all of IPv6)", s.reqs.map { it.body },
            listOf(canon("""{"inbound_rules":[{"protocol":"udp","ports":"51820","sources":{"addresses":["0.0.0.0/0"]}}]}""")))
        val d = fw("ddd-4", "d", listOf(111), emptyList(), listOf(rule("tcp", "443"), rule("tcp", "0", action = "allow"), rule("tcp", "8080", emptyList(), extra = mapOf("droplet_ids" to listOf(5))),
            rule("tcp", "9090", emptyList(), extra = mapOf("tags" to listOf("web")))))
        fun stubD() = Stub(mapOf("GET /firewalls/ddd-4" to listOf(200 to j(mapOf("firewall" to d))), "DELETE /firewalls/ddd-4/rules" to listOf(204 to "")), T)
        val fd = CloudFirewall("ddd-4", "d", emptyList(), emptyList())
        s = stubD()
        ok(go { make(s).close(PortRule(443, 443, "tcp"), fd) })
        check("DigitalOcean close: the rule as the firewall has it", s.lines, listOf("GET /firewalls/ddd-4", "DELETE /firewalls/ddd-4/rules"))
        check("DigitalOcean close: body", s.reqs[1].body, canon("""{"inbound_rules":[{"protocol":"tcp","ports":"443","sources":{"addresses":["0.0.0.0/0","::/0"]}}]}"""))
        s = stubD()
        ok(go { make(s).close(PortRule(1, 65535, "tcp"), fd) })
        check("DigitalOcean close: all ports as the API wrote them, with its action", s.reqs[1].body,
            canon("""{"inbound_rules":[{"protocol":"tcp","ports":"0","action":"allow","sources":{"addresses":["0.0.0.0/0","::/0"]}}]}"""))
        for (port in listOf(8080, 9090)) {
            s = stubD()
            check("DigitalOcean close: sources that aren't addresses ($port) can't be named", err(go { make(s).close(PortRule(port, port, "tcp"), fd) }), CloudError.Unreadable(CloudProvider.digitalocean))
            check("DigitalOcean close: and nothing is deleted ($port)", s.lines, listOf("GET /firewalls/ddd-4"))
        }
        s = stubD()
        check("DigitalOcean close: a rule that is gone", err(go { make(s).close(PortRule(2222, 2222, "tcp"), fd) }), CloudError.NotFound(CloudProvider.digitalocean, "rule"))
        check("DigitalOcean close: a firewall id with a slash", err(go { make(s).close(PortRule(1, 1, "tcp"), CloudFirewall("a/b", "", emptyList(), emptyList())) }), CloudError.Unreadable(CloudProvider.digitalocean))
    }
}
