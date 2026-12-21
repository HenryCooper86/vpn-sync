package local.vpnsync.cloud

import kotlin.test.Test
import kotlin.test.assertEquals
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import local.vpnsync.cloud.FirewallPlan.Opening
import local.vpnsync.model.ModelTest
import local.vpnsync.model.ServerPort

/** Port of cloudPlan() in tests/test_shared.swift: providers, ids and what may be changed. */
class CloudPlanTest : ModelTest() {
    private val tcp = ServerPort("reality", "tcp", 443)
    private val udp = ServerPort("wireguard", "udp", 51820)
    private fun rule(proto: String, a: Int, b: Int? = null, ours: Boolean? = null, v4: List<String> = listOf("0.0.0.0/0"), v6: List<String> = listOf("::/0"), inFw: String = "f") =
        PortRule(a, b ?: a, proto, v4, v6, firewall = inFw, ours = ours)
    private fun fw(others: List<String>, rules: List<PortRule>, id: String = "f") = CloudFirewall(id, id, others, rules)
    private fun closable(p: ServerPort, provider: CloudProvider, fws: List<CloudFirewall>) = FirewallPlan.closable(p, provider, fws).map { it.rule }

    @Test fun providersAndIds() {
        for ((p, ids) in listOf(CloudProvider.hetzner to ("42" to "x1"), CloudProvider.digitalocean to ("1234567890123456789" to "12345678901234567890"),
            CloudProvider.vultr to ("cb676a46-66fd-4dfb-b839-443f2e6c0b60" to "CB676A46-66fd-4dfb-b839-443f2e6c0b60"),
            CloudProvider.tencent to ("ap-singapore:lhins-abc12345" to "ap-singapore:lhins-ABC12345"),
            CloudProvider.alibaba to ("ap-southeast-1:3a658ca270df4df39f22e289b338cb21" to "ap-southeast-1:3A658CA270DF4DF39F22E289B338CB21"),
            CloudProvider.huawei to ("ap-southeast-3:cb676a46-66fd-4dfb-b839-443f2e6c0b60" to "ap-southeast-3:CB676A46-66fd-4dfb-b839-443f2e6c0b60"))) {
            check("${p.label}: an id", p.isValidID(ids.first), true); check("${p.label}: not an id", p.isValidID(ids.second), false)
            check("${p.label}: no id", p.isValidID(""), false); check("${p.label}: a path isn't one", p.isValidID("1/../2"), false)
        }
        // REGION:ID for Tencent, Alibaba and Huawei: the whole of it is checked, and nothing else goes through
        for (p in listOf(CloudProvider.tencent, CloudProvider.alibaba, CloudProvider.huawei)) {
            val good = when (p) { CloudProvider.tencent -> "lhins-abc12345"; CloudProvider.alibaba -> "3a658ca270df4df39f22e289b338cb21"; else -> "cb676a46-66fd-4dfb-b839-443f2e6c0b60" }
            for (bad in listOf(good, ":$good", "ap-singapore:", "ap:$good", "ap-singapore:$good\n", "ap-singapore:$good:x", "AP-SINGAPORE:$good", "ap_singapore:$good",
                "ap-singapore:../$good", "ap-singapore/x:$good", "ap-singapore:$good ", "ap-sing apore:$good", "a-b:$good", "ap-${"x".repeat(21)}:$good", "ap-a-b-c-d:$good")) {
                check("${p.label}: not an id: $bad", p.isValidID(bad), false)
            }
            check("${p.label}: a region with three parts", p.isValidID("us-east-1:$good"), true)
            check("${p.label}: a region with four", p.isValidID("us-east-1-a:$good"), true)
            check("${p.label}: of", CloudProvider.of(p.name, "ap-singapore:$good", null), p)
            check("${p.label}: of, a bad id", CloudProvider.of(p.name, good, null), null)
            check("${p.label}: keyed, and keeps its address", listOf(p.isKeyed, p.keepsAddress), listOf(true, true))
        }
        check("the others are not keyed", CloudProvider.entries.filter { !it.isKeyed }, listOf(CloudProvider.lightsail, CloudProvider.hetzner, CloudProvider.digitalocean, CloudProvider.vultr))
        check("regionAndID", CloudProvider.tencent.regionAndID("ap-singapore:lhins-abc12345"), Pair("ap-singapore", "lhins-abc12345"))
        check("regionAndID: of another provider", CloudProvider.hetzner.regionAndID("ap-singapore:lhins-abc12345"), null)
        check("Lightsail: any name", CloudProvider.lightsail.isValidID("tokyo-1"), true)
        check("of: hetzner", CloudProvider.of("hetzner", "42", null), CloudProvider.hetzner)
        check("of: a bad id isn't it", CloudProvider.of("hetzner", "x", null), null)
        check("of: bad id, a region", CloudProvider.of("vultr", "x", "ap-northeast-1"), CloudProvider.lightsail)
        check("of: no id", CloudProvider.of("digitalocean", null, null), null)
        check("of: a region is Lightsail", CloudProvider.of(null, null, "ap-northeast-1"), CloudProvider.lightsail)
        check("of: lightsail named", CloudProvider.of("lightsail", "x", null), null)
        check("of: unknown provider", CloudProvider.of("linode", "42", ""), null)
        check("of: nothing", CloudProvider.of(null, null, ""), null)
        check("out only", CloudProvider.entries.filter { it.countsOutOnly }, listOf(CloudProvider.hetzner, CloudProvider.vultr, CloudProvider.tencent, CloudProvider.alibaba))
        check("no allowance", CloudProvider.entries.filter { !it.hasAllowance }, listOf(CloudProvider.digitalocean, CloudProvider.huawei))
        check("with tokens", CloudProvider.withTokens, listOf(CloudProvider.hetzner, CloudProvider.digitalocean, CloudProvider.vultr, CloudProvider.tencent, CloudProvider.alibaba, CloudProvider.huawei))
        check("labels", listOf(CloudProvider.tencent, CloudProvider.alibaba, CloudProvider.huawei).map { it.label }, listOf("Tencent Cloud", "Alibaba Cloud", "Huawei Cloud"))
        check("console: Tencent", CloudProvider.tencent.consoleURL("ap-singapore:lhins-abc12345", null), "https://console.tencentcloud.com/lighthouse/instance/index")
        check("console: Alibaba", CloudProvider.alibaba.consoleURL("ap-southeast-1:3a658ca270df4df39f22e289b338cb21", null),
            "https://swasnext.console.alibabacloud.com/servers/ap-southeast-1/3a658ca270df4df39f22e289b338cb21")
        check("console: Alibaba, a bad id", CloudProvider.alibaba.consoleURL("ap-southeast-1:x", null), null)
        check("console: Huawei", CloudProvider.huawei.consoleURL(null, null), "https://console-intl.huaweicloud.com/")
        check("console: Lightsail", CloudProvider.lightsail.consoleURL(null, "ap-northeast-1"), "https://ap-northeast-1.console.aws.amazon.com/lightsail/webapp/home/instances")
        check("console: Lightsail, a bad region", CloudProvider.lightsail.consoleURL(null, "x/y"), null)
        check("console: DigitalOcean", CloudProvider.digitalocean.consoleURL("111", null), "https://cloud.digitalocean.com/droplets/111")
        check("console: DigitalOcean, a bad id", CloudProvider.digitalocean.consoleURL("../1", null), null)
        check("the provider's name is its word in the settings and in saved data", Json.encodeToString(CloudProvider.serializer(), CloudProvider.digitalocean), "\"digitalocean\"")
    }

    @Test fun closable() {
        val mine = fw(emptyList(), listOf(rule("udp", 51820, ours = true), rule("tcp", 22)))
        val shared = fw(listOf("osaka"), listOf(rule("udp", 51820, ours = true)))
        val theirs = fw(emptyList(), listOf(rule("udp", 51820, ours = false)))
        check("closable: Lightsail any exact rule", closable(udp, CloudProvider.lightsail, listOf(theirs)), listOf(theirs.rules[0]))
        check("closable: Lightsail, shared too", closable(udp, CloudProvider.lightsail, listOf(shared)).size, 1)
        check("closable: Hetzner ours", closable(udp, CloudProvider.hetzner, listOf(mine)), listOf(mine.rules[0]))
        check("closable: Vultr ours", FirewallPlan.closable(udp, CloudProvider.vultr, listOf(mine)).map { it.firewall }, listOf(mine))
        check("closable: not ours", closable(udp, CloudProvider.hetzner, listOf(theirs)), emptyList())
        check("closable: shared firewall", closable(udp, CloudProvider.vultr, listOf(shared)), emptyList())
        check("closable: shared, another alone", FirewallPlan.closable(udp, CloudProvider.hetzner, listOf(shared, mine)).map { it.firewall }, listOf(mine))
        check("closable: DigitalOcean never", closable(udp, CloudProvider.digitalocean, listOf(mine)), emptyList())
        check("closable: Tencent and Alibaba ours", listOf(CloudProvider.tencent, CloudProvider.alibaba).map { closable(udp, it, listOf(mine)) }, listOf(listOf(mine.rules[0]), listOf(mine.rules[0])))
        check("closable: Tencent and Alibaba, never a rule someone else made",
            listOf(CloudProvider.tencent, CloudProvider.alibaba).map { closable(udp, it, listOf(theirs, fw(emptyList(), listOf(rule("udp", 51820, ours = null))))) }, listOf(emptyList(), emptyList()))
        check("closable: another port", closable(tcp, CloudProvider.hetzner, listOf(mine)), emptyList())
        check("closable: a wider rule isn't exact", closable(udp, CloudProvider.lightsail, listOf(fw(emptyList(), listOf(rule("udp", 50000, 52000))))), emptyList())
        val two = fw(emptyList(), listOf(rule("udp", 51820, ours = true, v4 = listOf("203.0.113.4/32"), v6 = emptyList()), rule("udp", 51820, ours = true, v4 = emptyList(), v6 = listOf("::/0"))))
        check("closable: every rule of ours for the port, each to be saved", closable(udp, CloudProvider.hetzner, listOf(two)), two.rules)
        check("closable: not a Vultr rule for cloudflare (it couldn't be put back)",
            closable(udp, CloudProvider.vultr, listOf(fw(emptyList(), listOf(rule("udp", 51820, ours = true, v4 = listOf("source:cloudflare"), v6 = emptyList()))))), emptyList())
    }

    @Test fun opening() {
        val mine = fw(emptyList(), listOf(rule("udp", 51820, ours = true), rule("tcp", 22)))
        val shared = fw(listOf("osaka"), listOf(rule("udp", 51820, ours = true)))
        check("opening: none", FirewallPlan.opening(udp, emptyList()), Opening.NoFirewall)
        check("opening: allowed", FirewallPlan.opening(udp, listOf(mine)), Opening.Allowed)
        check("opening: allowed by a wider one", FirewallPlan.opening(udp, listOf(fw(listOf("x"), listOf(rule("udp", 50000, 52000))))), Opening.Allowed)
        check("opening: into", FirewallPlan.opening(tcp, listOf(shared, mine)), Opening.Into(mine))
        check("opening: shared only", FirewallPlan.opening(tcp, listOf(shared)), Opening.Shared(shared))
        check("opening: tcp isn't udp", FirewallPlan.opening(tcp, listOf(fw(emptyList(), listOf(rule("udp", 443))))), Opening.Into(fw(emptyList(), listOf(rule("udp", 443)))))
        // a rule open to a few sources: for exactly the port, the owner narrowed it (left as it is); as part of a wider
        // range, it says nothing about the port; one for all of IPv6 only lacks IPv4
        val office = fw(emptyList(), listOf(rule("udp", 51820, ours = true, v4 = listOf("203.0.113.4/32"), v6 = emptyList())))
        check("opening: narrowed for exactly the port", FirewallPlan.opening(udp, listOf(office)), Opening.Restricted(office))
        val officeAndV6 = fw(emptyList(), listOf(rule("udp", 51820, v4 = listOf("203.0.113.4/32"), v6 = listOf("::/0"))))
        check("opening: narrowed IPv4, all of IPv6", FirewallPlan.opening(udp, listOf(officeAndV6)), Opening.Restricted(officeAndV6))
        val tagged = fw(emptyList(), listOf(rule("udp", 51820, v4 = emptyList(), v6 = emptyList())))
        check("opening: only for tags or droplets (DigitalOcean)", FirewallPlan.opening(udp, listOf(tagged)), Opening.Restricted(tagged))
        val lan = fw(emptyList(), listOf(rule("udp", 1, 65535, v4 = listOf("10.0.0.0/16"), v6 = emptyList())))
        check("opening: a narrow wider range doesn't count", FirewallPlan.opening(udp, listOf(lan)), Opening.Into(lan))
        check("opening: and doesn't make a shared firewall changeable", FirewallPlan.opening(udp, listOf(fw(listOf("x"), lan.rules))), Opening.Shared(fw(listOf("x"), lan.rules)))
        val v6only = fw(emptyList(), listOf(rule("udp", 51820, ours = true, v4 = emptyList(), v6 = listOf("::/0"))))
        check("opening: all of IPv6 alone isn't allowed", FirewallPlan.opening(udp, listOf(v6only)), Opening.Into(v6only))
        check("new rule: IPv4 only beside one for all of IPv6", FirewallPlan.newRule(udp, CloudProvider.vultr, listOf(v6only), v6only).json["cidrs"].strings, listOf("0.0.0.0/0"))
        check("new rule: no IPv6 then", FirewallPlan.newRule(udp, CloudProvider.vultr, listOf(v6only), v6only).ipv6Cidrs, emptyList())
        check("new rule: Huawei too", FirewallPlan.newRule(udp, CloudProvider.huawei, listOf(v6only), v6only).ipv6Cidrs, emptyList())
        val n = FirewallPlan.newRule(tcp, CloudProvider.hetzner, listOf(mine), mine)
        check("new rule: both elsewhere", listOf(n.cidrs ?: emptyList(), n.ipv6Cidrs ?: emptyList()), listOf(listOf("0.0.0.0/0"), listOf("::/0")))
        for (p in listOf(CloudProvider.tencent, CloudProvider.alibaba)) {
            val k = FirewallPlan.newRule(udp, p, listOf(v6only), v6only)
            check("new rule: ${p.label}, 0.0.0.0/0 says IPv6 too", listOf(k.cidrs, k.ipv6Cidrs, k.protocol, k.fromPort, k.toPort), listOf(listOf("0.0.0.0/0"), listOf("::/0"), "udp", 51820, 51820))
        }
        check("new rule: Lightsail as before", FirewallPlan.newRule(tcp, CloudProvider.lightsail, listOf(lan), lan), PortRule.opening(tcp, lan.rules))
        val lightsailNarrow = fw(emptyList(), listOf(rule("udp", 51820, v4 = listOf("203.0.113.4/32"), v6 = emptyList(), inFw = "lightsail")), id = "lightsail")
        check("opening: Lightsail's rules as before", FirewallPlan.opening(udp, listOf(lightsailNarrow)), Opening.Allowed)
        check("closed: no firewall", FirewallPlan.isClosed(tcp, emptyList()), false)
        check("closed: no rule", FirewallPlan.isClosed(tcp, listOf(mine)), true)
        check("closed: a rule", FirewallPlan.isClosed(udp, listOf(mine)), false)
        check("closed: narrowed, or IPv6 only", listOf(FirewallPlan.isClosed(udp, listOf(office)), FirewallPlan.isClosed(udp, listOf(v6only)), FirewallPlan.isClosed(udp, listOf(lan))), listOf(true, true, true))
    }

    @Test fun whatAStartPutsBack() {
        val mine = fw(emptyList(), listOf(rule("udp", 51820, ours = true), rule("tcp", 22)))
        val office = fw(emptyList(), listOf(rule("udp", 51820, ours = true, v4 = listOf("203.0.113.4/32"), v6 = emptyList())))
        val lan = fw(emptyList(), listOf(rule("udp", 1, 65535, v4 = listOf("10.0.0.0/16"), v6 = emptyList())))
        val tagged = fw(emptyList(), listOf(rule("udp", 51820, v4 = emptyList(), v6 = emptyList())))
        val v6only = fw(emptyList(), listOf(rule("udp", 51820, ours = true, v4 = emptyList(), v6 = listOf("::/0"))))
        val saved = rule("udp", 51820, ours = true)
        fun halves(r: PortRule?) = r?.let { listOf(it.cidrs ?: emptyList(), it.ipv6Cidrs ?: emptyList()) }
        check("missing: the IPv4 half a stop took away (its IPv6 half stayed)", halves(FirewallPlan.missing(saved, listOf(v6only))), listOf(listOf("0.0.0.0/0"), emptyList()))
        val v4only = fw(emptyList(), listOf(rule("udp", 51820, ours = true, v6 = emptyList())))
        check("missing: the IPv6 half an open didn't add", halves(FirewallPlan.missing(saved, listOf(v4only))), listOf(emptyList(), listOf("::/0")))
        check("missing: all of it back", FirewallPlan.missing(saved, listOf(mine)) == null, true)
        check("missing: no firewall any more", FirewallPlan.missing(saved, emptyList()) == null, true)
        val narrow = rule("udp", 51820, ours = true, v4 = listOf("203.0.113.4/32"), v6 = emptyList())
        check("missing: a narrowed rule, as it was", FirewallPlan.missing(narrow, listOf(fw(emptyList(), listOf(rule("tcp", 22))))), narrow)
        check("missing: a narrowed rule is back", FirewallPlan.missing(narrow, listOf(office)) == null, true)
        check("missing: a rule saved without sources, covered", FirewallPlan.missing(PortRule(51820, 51820, "udp"), listOf(lan)) == null, true)
        check("sources", listOf(FirewallPlan.sources(narrow), FirewallPlan.sources(rule("tcp", 1, v4 = listOf("source:cloudflare"), v6 = emptyList())), FirewallPlan.sources(tagged.rules[0])),
            listOf("203.0.113.4/32", "cloudflare", null))
        check("note", FirewallPlan.note("wireguard"), "VPN Sync: WireGuard")
        check("ours", listOf(FirewallPlan.isOurs("VPN Sync: x"), FirewallPlan.isOurs("mine"), FirewallPlan.isOurs(null)), listOf(true, false, false))
    }

    @Test fun theClients() {
        check("the clients", CloudServers.make(CloudProvider.hetzner, "42", null, null, "t") is HetznerServer, true)
        check("no token, no client", CloudServers.make(CloudProvider.vultr, "cb676a46-66fd-4dfb-b839-443f2e6c0b60", null, null, null) == null, true)
        check("a bad id, no client", CloudServers.make(CloudProvider.digitalocean, "../x", null, null, "t") == null, true)
        check("Lightsail needs its key and a region", listOf(
            CloudServers.make(CloudProvider.lightsail, "tokyo", "ap-northeast-1", AWSKey("a", "b"), null) is LightsailServer,
            CloudServers.make(CloudProvider.lightsail, "tokyo", "ap-northeast-1", null, null) == null,
            CloudServers.make(CloudProvider.lightsail, "tokyo", "../x", AWSKey("a", "b"), null) == null), listOf(true, true, true))
    }

    @Test fun lists() {
        // a page that comes round again, and a list that never ends
        val asked = mutableListOf<Int>()
        ok(go { CloudJSON.pages(1) { n -> asked.add(n); Pair(listOf(JsonObject(mapOf("n" to JsonPrimitive(n)))), if (n == 3) 1 else n + 1) } })
        check("pages stop at a page they had", asked, listOf(1, 2, 3))
        var count = 0
        val many = ok(go { CloudJSON.pages(1) { n -> count++; Pair(listOf(JsonObject(mapOf("n" to JsonPrimitive(n)))), n + 1) } })
        check("at most 100 pages", listOf(count, many?.size ?: 0), listOf(100, 100))
        check("ports", listOf(CloudJSON.span("443")?.second, CloudJSON.span("8000-8100")?.first, CloudJSON.span("8000:8100")?.second, CloudJSON.span(null as String?)?.second,
            CloudJSON.span("0")?.second, CloudJSON.span("all")?.first, CloudJSON.span("any")?.second), listOf(443, 8000, 8100, 65535, 65535, 1, 65535))
        check("not ports", listOf(CloudJSON.span("x") == null, CloudJSON.span("9-3") == null, CloudJSON.span("70000") == null), listOf(true, true, true))
        check("a number is a port", CloudJSON.span(JsonPrimitive(443)), Pair(443, 443))
        check("an id is a number or a string", listOf(CloudJSON.id(JsonPrimitive(42)), CloudJSON.id(JsonPrimitive("cb67")), CloudJSON.id(JsonPrimitive(true)), CloudJSON.id(JsonPrimitive(""))),
            listOf("42", "cb67", null, null))
        check("a name is one line without commas", CloudJSON.name(JsonPrimitive("a,b\n  c"), "?"), "a b c")
    }

    @Test fun errorWordsAreInTheAppsLanguage() {
        check("refused", CloudError.Refused(CloudProvider.hetzner).errorDescription, "Hetzner refused the token: a wrong one, or deleted.")
        check("refused, Vultr", CloudError.Refused(CloudProvider.vultr).errorDescription, "Vultr refused the API key: a wrong key, or this device's address isn't in the key's access control.")
        check("not allowed", CloudError.NotAllowed(CloudProvider.hetzner, "no write").errorDescription,
            "Hetzner: the token isn't allowed to do this (no write). VPN Sync on the Mac says what it needs: Settings → Cloud.")
        check("not found", CloudError.NotFound(CloudProvider.vultr, "gone").errorDescription, "Vultr: not found (gone).")
        check("busy", CloudError.RateLimited(CloudProvider.digitalocean).errorDescription, "DigitalOcean is busy (its rate limit was reached). Try again in a few minutes.")
        check("unreadable", CloudError.Unreadable(CloudProvider.hetzner).errorDescription, "Hetzner answered in a way VPN Sync doesn't understand.")
        check("the message is the description", CloudError.Api(CloudProvider.hetzner, "boom").message, "Hetzner: boom")
        check("instance words", listOf("stopping", "pending", "running", "stopped", "unknown", "migrating").map { CloudInstance(it, null, false).label },
            listOf("stopping…", "starting…", "running", "stopped", "unknown", "migrating"))
    }

    @Test fun savedRulesKeepTheirShape() {
        val r = PortRule(51820, 51820, "udp", listOf("203.0.113.4/32"), emptyList(), firewall = "8", ours = true, ids = listOf("3"))
        val back = Json.decodeFromString(PortRule.serializer(), Json.encodeToString(PortRule.serializer(), r))
        assertEquals(r, back)
        assertEquals("""{"fromPort":51820,"toPort":51820,"protocol":"udp"}""", Json.encodeToString(PortRule.serializer(), PortRule(51820, 51820, "udp")))
        assertEquals("UDP 8000-8100", PortRule(8000, 8100, "udp").label)
    }
}
