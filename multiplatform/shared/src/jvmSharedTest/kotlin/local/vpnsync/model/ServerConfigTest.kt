package local.vpnsync.model

import local.vpnsync.ssh.ExportedServer
import java.time.Instant
import kotlin.test.Test
import kotlinx.serialization.json.Json

/** Ports of merging(), providers(), order(), toolOutput(), profiles(), commands(), shortcuts() and demo() in tests/test_ios.swift. */
class ServerConfigTest : ModelTest() {
    private fun exported(name: String, host: String = "203.0.113.1", key: String = "ssh-ed25519 AAAA1", jump: String? = null, instance: String? = null, alt: Int? = null) =
        ExportedServer(name = name, host = host, user = "ubuntu", port = 22, jump = jump, privateIP = if (jump == null) null else "172.31.0.9", lastIP = null,
            hostKey = key, key = "pem", altPort = alt, region = if (instance == null) null else "ap-northeast-1", instance = instance)
    private fun saved(e: ExportedServer, lastIP: String? = null, alt: Int? = null) =
        ServerConfig(name = e.name, host = e.host, user = e.user, port = e.port, jump = e.jump, privateIP = e.privateIP, lastIP = lastIP, hostKey = e.hostKey,
            region = e.region, instance = e.instance, altPort = alt)

    // MARK: importing servers (ServerList.merge)

    @Test fun merging() {
        val tokyo = exported("Tokyo")
        val oregon = exported("Oregon", host = "203.0.113.2", key = "ssh-ed25519 AAAA2")
        val first = ServerList.merge(emptyList(), listOf(oregon, tokyo))
        check("sorted by name", first.servers.map { it.name }, listOf("Oregon", "Tokyo"))
        check("nothing was renamed", first.renamed.isEmpty(), true)
        check("what was in the file", first.servers[1], saved(tokyo))

        // the same name: replaced (new address, new key), nothing kept of the old one but the second SSH port while the key is the same
        val old = listOf(saved(tokyo, lastIP = "198.51.100.9", alt = 8447))
        var again = tokyo.copy(host = "203.0.113.50")
        var m = ServerList.merge(old, listOf(again))
        check("same name replaces", m.servers.map { it.host }, listOf("203.0.113.50"))
        check("it isn't a rename", m.renamed.isEmpty(), true)
        check("the second port is kept while the key is", m.servers[0].altPort, 8447)
        check("the last IP is the file's, not the old one", m.servers[0].lastIP, null)
        again = again.copy(hostKey = "ssh-ed25519 AAAA9")
        check("a new key forgets the second port", ServerList.merge(old, listOf(again)).servers[0].altPort, null)
        again = again.copy(hostKey = tokyo.hostKey, altPort = 9000)
        check("the file's second port wins", ServerList.merge(old, listOf(again)).servers[0].altPort, 9000)

        // names that differ in capitals are two servers
        m = ServerList.merge(listOf(saved(tokyo)), listOf(exported("tokyo", host = "203.0.113.7", key = "ssh-ed25519 AAAA7")))
        check("capitals make another name", m.servers.map { it.name }.sorted(), listOf("Tokyo", "tokyo"))
        check("and nothing replaced", m.renamed.isEmpty(), true)
        m = ServerList.merge(listOf(saved(exported("Tokyo 10")), saved(exported("Tokyo 2", host = "203.0.113.3", key = "ssh-ed25519 AAAA3"))), emptyList())
        check("numbers sort as numbers", m.servers.map { it.name }, listOf("Tokyo 2", "Tokyo 10"))
        check("an empty file changes nothing", m.servers.size, 2)

        // renamed on the Mac: same key and the same address
        val renamed = tokyo.copy(name = "Tokyo 2")
        m = ServerList.merge(listOf(saved(tokyo, alt = 8447), saved(oregon)), listOf(renamed))
        check("a renamed server replaces the old name", m.servers.map { it.name }, listOf("Oregon", "Tokyo 2"))
        check("and says which", m.renamed.map { "${it.old}>${it.new}" }, listOf("Tokyo>Tokyo 2"))
        // what's kept under the old name goes to the new one, and the iPad's choice with it
        val d = mutableMapOf<String, Any?>("chosenServer" to "Tokyo", "ports.Tokyo" to listOf(1, 2), "labels.Tokyo 2" to "mine", "labels.Tokyo" to "old")
        ServerList.moveKept("Tokyo", "Tokyo 2", listOf("ports.", "labels."), d)
        check("rename: the iPad's chosen server follows", d["chosenServer"], "Tokyo 2")
        check("rename: its keys move", listOf(d["ports.Tokyo 2"], d["ports.Tokyo"]), listOf(listOf(1, 2), null))
        check("rename: the new name's own stay", listOf(d["labels.Tokyo 2"], d["labels.Tokyo"]), listOf("mine", null))
        d["chosenServer"] = "Oregon"
        ServerList.moveKept("Tokyo 2", "Tokyo 3", emptyList(), d)
        check("rename: another chosen server stays", d["chosenServer"], "Oregon")
        // ... or the same Lightsail instance (its address changed too)
        val a = exported("A", host = "203.0.113.1", instance = "i-1")
        val b = exported("B", host = "203.0.113.99", instance = "i-1").copy(hostKey = a.hostKey)
        m = ServerList.merge(listOf(saved(a)), listOf(b))
        check("the same instance, a new address", listOf(m.servers.map { it.name }, m.renamed.map { it.old }), listOf(listOf("B"), listOf("A")))
        // ... but not when nothing but the key matches, or the key is another one
        m = ServerList.merge(listOf(saved(a)), listOf(exported("B", host = "203.0.113.99", instance = "i-2")))
        check("another instance and address is another server", m.servers.map { it.name }, listOf("A", "B"))
        m = ServerList.merge(listOf(saved(a)), listOf(exported("B", host = "203.0.113.1", key = "ssh-ed25519 AAAA8")))
        check("the same address with another key is another server", m.servers.map { it.name }, listOf("A", "B"))
        m = ServerList.merge(listOf(saved(exported("A", instance = null))), listOf(exported("B", host = "203.0.113.5", instance = null)))
        check("no instance on either, another address", m.servers.map { it.name }, listOf("A", "B"))
        // one machine twice in the file (two names for it): both stay
        m = ServerList.merge(emptyList(), listOf(exported("Tokyo"), exported("Tokyo backup")))
        check("one machine twice in the file", listOf(m.servers.size, m.renamed.size), listOf(2, 0))
        m = ServerList.merge(listOf(saved(exported("Tokyo"))), listOf(exported("Tokyo"), exported("Tokyo backup")))
        check("and the saved one is the first of them", listOf(m.servers.size, m.renamed.size), listOf(2, 0))
        // the old name is in the file itself: a different server now
        m = ServerList.merge(listOf(saved(tokyo)), listOf(exported("Tokyo 2"), tokyo))
        check("the old name is still in the file", m.servers.map { it.name }, listOf("Tokyo", "Tokyo 2"))
        // the file drops a server: it stays on the phone (Remove is Settings')
        m = ServerList.merge(listOf(saved(tokyo), saved(oregon)), listOf(tokyo))
        check("servers not in the file stay", m.servers.map { it.name }, listOf("Oregon", "Tokyo"))
        // the Lightsail details come from the file
        m = ServerList.merge(listOf(saved(tokyo)), listOf(exported("Tokyo", instance = "i-9")))
        check("the instance is the file's", listOf(m.servers[0].instance, m.servers[0].region), listOf("i-9", "ap-northeast-1"))
        m = ServerList.merge(listOf(saved(exported("Tokyo", instance = "i-9"))), listOf(tokyo))
        check("and gone when the file has none", m.servers[0].instance, null)
    }

    // MARK: Hetzner, DigitalOcean and Vultr (ServerConfig, ServerList.merge)

    @Test fun providers() {
        // a saved file from 1.6.0 has neither field
        val old = """[{"name":"Tokyo","host":"203.0.113.1","user":"ubuntu","port":22,"hostKey":"ssh-ed25519 AAAA1","region":"ap-northeast-1","instance":"i-1"}]"""
        val cfg = Json.decodeFromString<List<ServerConfig>>(old)
        check("a 1.6.0 file still decodes", cfg.size, 1)
        check("with no provider", listOf(cfg.first().provider, cfg.first().providerID), listOf(null, null))
        check("and it round trips", Json.decodeFromString<List<ServerConfig>>(Json.encodeToString(kotlinx.serialization.builtins.ListSerializer(ServerConfig.serializer()), cfg)), cfg)
        // merge carries the provider and its id
        val h = exported("Helsinki", host = "203.0.113.20", key = "ssh-ed25519 AAAAH").copy(provider = "hetzner", providerID = "4711")
        var m = ServerList.merge(emptyList(), listOf(h))
        check("merge keeps the provider and id", listOf(m.servers[0].provider, m.servers[0].providerID), listOf("hetzner", "4711"))
        // and the file's value wins, none included
        m = ServerList.merge(m.servers, listOf(exported("Helsinki", host = "203.0.113.20", key = "ssh-ed25519 AAAAH")))
        check("a file without them clears them", listOf(m.servers[0].provider, m.servers[0].providerID), listOf(null, null))
        // the same provider and id under a new name and a new address: renamed
        val a = ServerList.merge(emptyList(), listOf(h)).servers[0]
        var b = exported("Falkenstein", host = "203.0.113.99", key = "ssh-ed25519 AAAAH").copy(provider = "hetzner", providerID = "4711")
        m = ServerList.merge(listOf(a), listOf(b))
        check("the same provider id is the same server", listOf(m.servers.map { it.name }, m.renamed.map { it.old }), listOf(listOf("Falkenstein"), listOf("Helsinki")))
        // another id, or the same id at another provider, is another server
        b = b.copy(providerID = "4712")
        m = ServerList.merge(listOf(a), listOf(b))
        check("another id is another server", m.servers.map { it.name }, listOf("Falkenstein", "Helsinki"))
        b = b.copy(providerID = "4711", provider = "digitalocean")
        m = ServerList.merge(listOf(a), listOf(b))
        check("another provider is another server", m.servers.map { it.name }, listOf("Falkenstein", "Helsinki"))
    }

    // MARK: the order connections are tried in (ServerList.jump, ServerConfig.hosts)

    @Test fun order() {
        fun s(name: String, jump: String? = null, ip: String? = null, last: String? = null, host: String = "203.0.113.1") =
            ServerConfig(name = name, host = host, user = "u", port = 22, jump = jump, privateIP = ip, lastIP = last, hostKey = "k")
        check("the last IP, then the host", s("a", last = "198.51.100.1").hosts, listOf("198.51.100.1", "203.0.113.1"))
        check("the same one once", s("a", last = "203.0.113.1").hosts, listOf("203.0.113.1"))
        check("no last IP", s("a").hosts, listOf("203.0.113.1"))
        check("shown under the name", listOf(s("a", last = "198.51.100.1").address, s("a").address), listOf("198.51.100.1", "203.0.113.1"))

        val list = listOf(s("Tokyo"), s("Oregon", jump = "Tokyo", ip = "172.31.0.20"))
        check("through the jump server", ServerList.jump("Oregon", list)?.name, "Tokyo")
        check("to its private address", ServerList.jump("Oregon", list)?.ip, "172.31.0.20")
        check("a server without one", ServerList.jump("Tokyo", list) == null, true)
        check("an unknown server", ServerList.jump("Nowhere", list) == null, true)
        check("the jump server isn't saved (a different case)", ServerList.jump("Oregon", listOf(list[1], s("tokyo"))) == null, true)
        check("no private address", ServerList.jump("Oregon", listOf(s("Tokyo"), s("Oregon", jump = "Tokyo"))) == null, true)
        check("itself", ServerList.jump("A", listOf(s("A", jump = "A", ip = "10.0.0.1"))) == null, true)
        val circle = listOf(s("A", jump = "B", ip = "10.0.0.1"), s("B", jump = "A", ip = "10.0.0.2"))
        check("a circle", listOf(ServerList.jump("A", circle) == null, ServerList.jump("B", circle) == null), listOf(true, true))
        val three = listOf(s("A", jump = "B", ip = "10.0.0.1"), s("B", jump = "C", ip = "10.0.0.2"), s("C", jump = "B", ip = "10.0.0.3"))
        check("a circle it isn't in", ServerList.jumpsInACircle("A", three), true)
        check("a chain is fine", ServerList.jump("A", listOf(s("A", jump = "B", ip = "10.0.0.1"), s("B", jump = "C", ip = "10.0.0.2"), s("C")))?.name, "B")
        check("an empty list", ServerList.jumpsInACircle("A", emptyList()), false)
    }

    // MARK: what the tools print

    @Test fun toolOutput() {
        val list = "DEVICE\ttv\t1\t1\t0\nDEVICE\tphone\t1\t0\t0\nDEVICE\told\nsomething\n\nDEVICE\tpc\t0\t1\t0\t1\n"
        check("the device list", DeviceInfo.parse(list).map { it.name }, listOf("tv", "phone", "pc"))
        check("a line from older tools", DeviceInfo.parse("DEVICE\ttv\t1\t1\n").isEmpty(), true)
        check("an error isn't a device", DeviceInfo.parse("vpn-export-profiles: command not found").isEmpty(), true)
        check("a name with a space", DeviceInfo.parse("DEVICE\tliving room\t1\t1\t0\n").map { it.name }, listOf("living room"))

        // who is shown: profiles, anyone online, anyone with usage or a limit; online first
        val u = UsageState(usage = mapOf("old" to DeviceUsage(todayDown = 1)), limits = mapOf("capped" to UsageLimit(daily = 10)))
        val all = DeviceInfo.all(listOf(DeviceInfo("Zed"), DeviceInfo("tv"), DeviceInfo("tv 10"), DeviceInfo("tv 2")), setOf("Zed", "ghost"), u)
        check("online first, then by name", all.map { it.name }, listOf("ghost", "Zed", "capped", "old", "tv", "tv 2", "tv 10"))
        check("each once", DeviceInfo.all(listOf(DeviceInfo("tv")), setOf("tv"), null).map { it.name }, listOf("tv"))
        check("no devices", DeviceInfo.all(emptyList(), emptySet(), null).isEmpty(), true)
        check("capitals are other devices", DeviceInfo.all(listOf(DeviceInfo("tv")), setOf("TV"), null).map { it.name }, listOf("TV", "tv"))

        // vpn-endpoint-sync --dry-run
        val stale = ProfileCheck.endpoint("  trying x ok\npublic IP is 203.0.113.9; 3 file(s) need updating:\n  a.conf\nENDPOINT=203.0.113.9\n")
        check("the address and the stale files", listOf(stale.ip, "${stale.stale}"), listOf("203.0.113.9", "3"))
        val fresh = ProfileCheck.endpoint("up to date: all configs use 203.0.113.9\nENDPOINT=203.0.113.9\n")
        check("up to date", listOf(fresh.ip, "${fresh.stale}"), listOf("203.0.113.9", "0"))
        val v6 = ProfileCheck.endpoint("ENDPOINT=2001:db8::5\n")
        check("an IPv6 address", v6.ip, "2001:db8::5")
        val both = ProfileCheck.endpoint("up to date: all configs use 203.0.113.9\nIPV6=2001:db8::5\nENDPOINT=203.0.113.9\n")
        check("with IPv6, its address", listOf(both.ip, both.ipv6, both.host), listOf("203.0.113.9", "2001:db8::5", null))
        check("without IPv6, none", fresh.ipv6, null)
        check("no answer", listOf(ProfileCheck.endpoint("").ip, ProfileCheck.endpoint("vpn-endpoint-sync: no public IP\n").ip), listOf(null, null))
        check("a count that isn't one", ProfileCheck.endpoint("public IP is 203.0.113.9; many file(s)\n").stale, 0)
        val named = ProfileCheck.endpoint("public IP is 203.0.113.9; 2 file(s) need updating:\n  a.conf\nHOST=mytokyo.duckdns.org\nENDPOINT=203.0.113.9\n")
        check("with dynamic DNS, the name too", listOf(named.ip, named.host, named.stale.toString()), listOf("203.0.113.9", "mytokyo.duckdns.org", "2"))
        check("and no name without it", fresh.host, null)

        // vpn-export-profiles --hashes, and what changed between two checks
        val h = "FILE\ttv\topenvpn\taa\nFILE\ttv\twireguard\tbb\nFILE\ttv\thysteria2\tcc\nFILE\tphone\twireguard\tdd\nFILE\tshort\tx\nFILE\ttab\tx\ty\tz\nNOPE\ta\tb\tc\n"
        val now = ProfileCheck.hashes(h)
        check("fingerprints by device and VPN", now, mapOf("tv" to mapOf("openvpn" to "aa", "wireguard" to "bb", "hysteria2" to "cc"), "phone" to mapOf("wireguard" to "dd")))
        check("nothing", ProfileCheck.hashes("").isEmpty(), true)
        val same = ProfileCheck.changes(now, now)
        check("nothing changed", listOf(same.added.isEmpty(), same.removed.isEmpty(), same.updated.isEmpty()), listOf(true, true, true))
        val before = now.toMutableMap()
        before["gone 10"] = mapOf("wireguard" to "x"); before["gone 2"] = mapOf("wireguard" to "x")
        before["tv"] = before["tv"]!! + mapOf("wireguard" to "other", "reality" to "r"); before.remove("phone")
        val c = ProfileCheck.changes(before, now)
        check("added", c.added, listOf("phone"))
        check("removed, in the order of numbers", c.removed, listOf("gone 2", "gone 10"))
        check("changed or gone from a device", c.updated.map { "${it.name}: ${it.vpns.joinToString(",")}" }, listOf("tv: Reality,WireGuard"))
        check("the first check has nothing before it", ProfileCheck.changes(emptyMap(), now).added, listOf("phone", "tv"))

        // vpn-update apply
        check("updated programs", updatedPrograms("fetching\nUPDATED\txray\t26.10.2\t26.11.9\nCURRENT\tsing-box\t1.14.6\nUPDATED\tsing-box\t-\t1.15.0\n").map { "${it.id} ${it.version}" },
            listOf("xray 26.11.9", "sing-box 1.15.0"))
        check("nothing newer", updatedPrograms("CURRENT\txray\t26.11.9\n").isEmpty(), true)
        check("a short line", updatedPrograms("UPDATED\txray\t1\n").isEmpty(), true)
    }

    // MARK: profile files (Tar, ProfileFile)

    /** One entry of a tar file (ustar), padded to 512-byte blocks. */
    private fun entry(name: String, body: String = "", type: Int = '0'.code, prefix: String = "", sizeField: String? = null): ByteArray {
        val h = ByteArray(512)
        fun put(s: String, off: Int) { s.toByteArray(Charsets.UTF_8).forEachIndexed { i, b -> h[off + i] = b } }
        put(name, 0)
        put(sizeField ?: "%011o".format(body.toByteArray(Charsets.UTF_8).size), 124)
        h[156] = type.toByte()
        put("ustar", 257); put(prefix, 345)
        val n = body.toByteArray(Charsets.UTF_8).size
        return h + body.toByteArray(Charsets.UTF_8) + ByteArray((512 - n % 512) % 512)
    }
    private fun tar(vararg entries: ByteArray): ByteArray = entries.fold(ByteArray(0)) { a, b -> a + b } + ByteArray(1024)
    private fun read(d: ByteArray): List<Pair<String, ByteArray>>? = try { Tar.read(d) } catch (e: StoreError) { null }

    @Test fun profiles() {
        val t = tar(entry("tv/", type = '5'.code), entry("tv/tv.conf", "[Interface]\n"), entry("tv/tv.ovpn", "client\n"), entry("tv/tv.png", "x"))
        val files = read(t) ?: emptyList()
        check("files from a tar", files.map { it.first }, listOf("tv/tv.conf", "tv/tv.ovpn", "tv/tv.png"))
        check("their text", files.map { it.second.decodeToString() }, listOf("[Interface]\n", "client\n", "x"))
        check("an empty tar", (read(ByteArray(1024)) ?: listOf("x" to ByteArray(0))).isEmpty(), true)
        check("no tar at all", (read(ByteArray(0)) ?: listOf("x" to ByteArray(0))).isEmpty(), true)
        check("a file of exactly one block", read(tar(entry("a.txt", "x".repeat(512)), entry("b.txt", "y")))?.map { it.first }, listOf("a.txt", "b.txt"))
        val long = "d".repeat(150) + "/tv.conf"
        check("a long name (GNU)", read(tar(entry("././@LongLink", long + "\u0000", type = 'L'.code), entry("short", "z")))?.map { it.first }, listOf(long))
        check("a long name is for one file only", read(tar(entry("././@LongLink", long + "\u0000", type = 'L'.code), entry("a", "1"), entry("b", "2")))?.map { it.first }, listOf(long, "b"))
        check("a name with a prefix", read(tar(entry("tv.conf", "z", prefix = "Links/hysteria2")))?.map { it.first }, listOf("Links/hysteria2/tv.conf"))
        check("a link and a pax header are not files", read(tar(entry("x", "g=1\n", type = 'x'.code), entry("l", type = '2'.code), entry("f", "1")))?.map { it.first }, listOf("f"))
        check("a file with the old type byte", read(tar(entry("f", "1", type = 0)))?.map { it.first }, listOf("f"))
        check("cut short", read(tar(entry("f", "x".repeat(600))).copyOfRange(0, 700)) == null, true)
        check("a size that isn't a number is empty", read(tar(entry("f", "abc", sizeField = "zzz")))?.first()?.second?.size, 0)
        check("a size in spaces and a NUL", read(tar(entry("f", "abc", sizeField = "     3\u0000")))?.first()?.second?.size, 3)

        // where each one is kept
        fun place(p: String): String { val r = ProfileFile.place(p); return "${r.addon ?: "-"}: ${r.file}" }
        check("a profile", place("tv/tv.conf"), "-: tv.conf")
        check("at the top", place("tv.ovpn"), "-: tv.ovpn")
        check("an add-on's link", place("Links/hysteria2/tv.txt"), "hysteria2: hysteria2-tv.txt")
        check("inside a folder", place("tv/Links/tuic/tv.txt"), "tuic: tuic-tv.txt")
        check("the Reality link", place("tv/tv.txt"), "-: tv.txt")
        check("Links alone", place("Links/tv.txt"), "-: tv.txt")
        check("an add-on's profile", place("Links/amneziawg/tv.conf"), "amneziawg: amneziawg-tv.conf")
        // names that would be more than one file on some system (a server isn't trusted with the computer's folders)
        check("Windows' separator", place("..\\..\\Startup\\x.bat"), "-: ")
        check("a drive", place("C:x.conf"), "-: ")
        check("a hidden file", place("tv/.bashrc"), "-: ")
        check("a control character", place("tv/a\u0007.conf"), "-: ")
        check("an add-on's name with a separator", place("Links/..\\x/tv.txt"), "..\\x: ")

        fun file(n: String, addon: String? = null) = ProfileFile(java.io.File("/tmp/$n"), addon)
        val sorted = ProfileFile.sorted(listOf(file("a.txt"), file("a.conf", "amneziawg"), file("a.ovpn"), file("hysteria2-a.txt", "hysteria2"), file("a.conf"), file("a.zip")))
        check("WireGuard, OpenVPN, add-on profiles, links, anything else", sorted.map { it.name }, listOf("a.conf", "a.ovpn", "a.conf", "a.txt", "hysteria2-a.txt", "a.zip"))
        check("the add-on one is second of the .conf files", sorted.map { it.addon ?: "-" }, listOf("-", "-", "amneziawg", "-", "hysteria2", "-"))
        check("labels", listOf(file("a.conf").label, file("a.ovpn").label, file("a.conf", "amneziawg").label, file("a.zip").label), listOf("WireGuard", "OpenVPN", "AmneziaWG", "zip"))
        check("link labels", listOf(file("a.txt", "hysteria2").label, file("a.txt").label), listOf("Hysteria2 link", "VLESS + Reality link"))
    }

    @Test fun savingProfiles() {
        val dir = java.nio.file.Files.createTempDirectory("profiles").toFile().resolve("p")
        val saved = Profiles.save(listOf("tv/" to ByteArray(0), "tv/tv.conf" to "[Interface]\n".toByteArray(), "tv/tv.png" to byteArrayOf(1), "Links/hysteria2/tv.txt" to "link".toByteArray(), ".." to byteArrayOf(2), "..\\..\\x.bat" to byteArrayOf(3)), dir)
        check("what was kept", saved.map { it.name }, listOf("tv.conf", "hysteria2-tv.txt"))
        check("with its text", saved[0].url.readText(), "[Interface]\n")
        check("nothing beside the folder", dir.parentFile.list()!!.toList(), listOf("p"))
        Profiles.clear(dir)
        check("and removed", dir.exists(), false)
        check("the command", Profiles.command("Mum's phone"), "/usr/local/sbin/vpn-export-profiles --device 'Mum'\\''s phone'")
    }

    // MARK: what a command says when it failed (CommandResult)

    private fun result(code: Int, out: String = "", err: String = "") = CommandResult(code, out.toByteArray(Charsets.UTF_8), err)

    @Test fun commands() {
        check("quoting", shellQuoted("tv"), "'tv'")
        check("a quote in a name", shellQuoted("Mum's phone"), "'Mum'\\''s phone'")
        check("spaces and a dollar", shellQuoted("a b $(x)"), "'a b $(x)'")
        check("nothing", shellQuoted(""), "''")

        check("not installed", result(127, "", "sudo: vpn-update: command not found").tooOld("vpn-update", "security"), true)
        check("no such file", result(1, "", "bash: /usr/local/sbin/vpn-ssh-port: No such file or directory").tooOld("vpn-ssh-port", "on"), true)
        check("an older tool answers with its usage", result(64, "", "usage: vpn-update status|apply ID\n").tooOld("vpn-update", "security"), true)
        check("its own usage for this command isn't old", result(64, "", "usage: vpn-update security\n").tooOld("vpn-update", "security"), false)
        check("another failure", result(1, "", "something broke").tooOld("vpn-update", "security"), false)
        check("success", result(0, "ok").tooOld("vpn-update", "security"), false)
        check("its last two lines, without its name", result(1, "", "a\nb\nvpn-usage: no device named x\n").reason("vpn-usage"), "b no device named x")
        check("from its output when stderr is empty", result(1, "no space left\n").reason("vpn-usage"), "no space left")
        check("a closed connection", result(-1).reason("vpn-usage"), SSHError.Closed.message)
        check("nothing said", result(3).reason("vpn-usage"), SSHError.Command(3, "").message)
        check("the text", result(0, "café\n").text, "café\n")
        check("what a command printed before it died", SSHError.Command(1, "x\ny\nz").message, "y z")
        check("an error that was never sent", NotSent(SSHError.Timeout).message, SSHError.Timeout.message)
        check("a result with the same bytes is equal", result(0, "ok") == result(0, "ok"), true)
        check("the store's words", listOf(StoreError.UnknownServer("x").message, StoreError.NoKey("x").message, StoreError.Failed("boom").message, toolsTooOld("Tokyo")),
            listOf("No server named x.", "The key for x is missing; import the servers again.", "boom", "Tokyo's tools are too old for this. Choose Set Up This Server… in its menu to update them."))
    }

    // MARK: Shortcuts: who's online (onlineLabels)

    @Test fun shortcuts() {
        fun snapshot(lines: List<String>) = (listOf("SNAPSHOT\t1800000000") + lines + "END").joinToString("\n")
        val on = snapshot(listOf("SERVICE\twireguard\tactive\t1", "WG\tphone\t203.0.113.5:51000\t10.7.0.2\t10\t20\t1800000000", "WG\tzed\t203.0.113.6:51000\t10.7.0.3\t10\t20\t1800000000",
            "WG\told\t-\t10.7.0.4\t1\t1\t0", "OVPN\tTV 10\t198.51.100.4\t10.8.0.2\t5\t5\t1799999000", "OVPN\tTV 2\t198.51.100.5\t10.8.0.3\t5\t5\t1799999000"))
        check("who is online, sorted like numbers", onlineLabels(on, emptyMap()), listOf("phone", "TV 2", "TV 10", "zed"))
        check("a label instead of the name", onlineLabels(on, mapOf("phone" to "Mum's phone", "zed" to "Dad")), listOf("Dad", "Mum's phone", "TV 2", "TV 10"))
        check("no one", onlineLabels(snapshot(listOf("SERVICE\twireguard\tactive\t1")), emptyMap()), emptyList())
        check("an answer that isn't a snapshot", onlineLabels("vpn-status: command not found\n", emptyMap()) == null, true)
        check("an empty answer", onlineLabels("", emptyMap()) == null, true)
        check("no line break after END", onlineLabels(on, emptyMap())?.size, 4)
        val withUsage = on.replace("\nEND", "\nUSAGEAT\t1\t2026-12-01\nLABEL\tzed\tFrom the server\nEND")
        check("the server's labels win over saved ones", onlineLabels(withUsage, mapOf("zed" to "Saved"))?.contains("From the server"), true)
        check("a snapshot cut off before its END", onlineLabels("SNAPSHOT\t1\nWG\ta\t-\t10.7.0.2\t1\t1\t1800000000\n", emptyMap()) == null, true)
    }

    // MARK: the made-up servers (DemoAnswers)

    @Test fun demo() {
        DemoAnswers.reset()
        fun run(s: String, c: String): String = DemoAnswers.run(s, c).text
        val usage = DemoAnswers.run("Tokyo", "sudo -n /usr/local/sbin/vpn-usage report")
        check("a usage report", listOf(usage.code == 0, UsageState.parse(usage.text) != null), listOf(true, true))
        check("the device list", DeviceInfo.parse(run("Tokyo", "/usr/local/sbin/vpn-export-profiles --list")).size, DemoData.server("Tokyo")!!.devices.size)
        check("an unknown server has none", DeviceInfo.parse(run("Nowhere", "/usr/local/sbin/vpn-export-profiles --list")).isEmpty(), true)
        check("an unknown command just succeeds", listOf(DemoAnswers.run("Tokyo", "/usr/local/sbin/vpn-nothing x").code == 0, run("Tokyo", "/usr/local/sbin/vpn-nothing x").isEmpty()), listOf(true, true))
        check("a snapshot", onlineLabels(run("Tokyo", "/usr/local/sbin/vpn-status"), emptyMap()) != null, true)
        check("an unknown server's address", ProfileCheck.endpoint(run("Nowhere", "vpn-endpoint-sync --dry-run")).ip, "198.51.100.1")
        check("the server's address", ProfileCheck.endpoint(run("Tokyo", "vpn-endpoint-sync --dry-run")).ip, DemoData.server("Tokyo")!!.ip)

        // the second SSH port: on and off are kept, per server
        check("Frankfurt has one", SSHPort.parse(run("Frankfurt", "vpn-ssh-port status")), SSHPortAnswer(SSHPort.usual))
        check("Tokyo has none", SSHPort.parse(run("Tokyo", "vpn-ssh-port status")), SSHPortAnswer(null))
        check("turned on", SSHPort.parse(run("Tokyo", "/usr/local/sbin/vpn-ssh-port on 2222")), SSHPortAnswer(2222))
        check("and it stays", SSHPort.parse(run("Tokyo", "vpn-ssh-port status")), SSHPortAnswer(2222))
        check("not on another server", SSHPort.parse(run("Oregon", "vpn-ssh-port status")), SSHPortAnswer(null))
        check("turned off", SSHPort.parse(run("Tokyo", "vpn-ssh-port off")), SSHPortAnswer(null))
        check("on without a port", SSHPort.parse(run("Tokyo", "vpn-ssh-port on")), SSHPortAnswer(SSHPort.usual))
        run("Tokyo", "vpn-ssh-port off")

        // updates: applying one is remembered, and so is the security install
        val before = ServerUpkeep.parse(run("Oregon", "vpn-update status"))!!
        check("something to update", listOf(before.updates, before.security), listOf(1, 2))
        check("what was updated", updatedPrograms(run("Oregon", "vpn-update apply 'xray'")).map { it.id }, listOf("xray"))
        val after = ServerUpkeep.parse(run("Oregon", "vpn-update status"))!!
        check("nothing left", after.updates, 0)
        check("the version is now the new one", after.programs.firstOrNull { it.id == "xray" }?.installed, "26.11.9")
        check("another server still has it", ServerUpkeep.parse(run("Frankfurt", "vpn-update status"))!!.updates, 1)
        val sec = SecurityInstall.parse(run("Oregon", "vpn-update security"))
        check("security updates installed", sec, SecurityInstall(2, 0, false))
        check("none left", ServerUpkeep.parse(run("Oregon", "vpn-update status"))!!.security, 0)
        check("the other server still has them", ServerUpkeep.parse(run("Frankfurt", "vpn-update status"))!!.security, 2)

        // setup links: invited until some hours from now
        check("an invitation", SetupLink.address(run("Tokyo", "vpn-sub invite 'tv' --hours 2")) != null, true)
        val invites = run("Tokyo", "vpn-sub invites").split("\n").filter { it.isNotEmpty() }.map { it.split("\t") }
        check("it is listed", "${invites.size} ${invites.firstOrNull()?.get(0) ?: ""} ${invites.firstOrNull()?.get(1) ?: ""}", "1 INVITE tv")
        val until = swiftDouble(invites.firstOrNull()?.get(2) ?: "") ?: 0.0
        check("for two hours", Math.abs(until - (Instant.now().epochSecondsD + 7200)) < 5, true)
        check("not on another server", run("Frankfurt", "vpn-sub invites"), "")
        run("Tokyo", "vpn-sub uninvite 'tv'")
        check("withdrawn", run("Tokyo", "vpn-sub invites"), "")
        check("a link", Subscription.address(run("Tokyo", "vpn-sub link 'tv'")) != null, true)

        // changed profiles show on every other check
        fun hashes() = ProfileCheck.hashes(run("Tokyo", "vpn-export-profiles --hashes"))
        val one = hashes()
        val two = hashes()
        val three = hashes()
        val first = DemoData.server("Tokyo")!!.devices[0].name
        check("every device has two profiles", one.values.map { it.size }, List(one.size) { 2 })
        check("the first one's WireGuard changes", listOf(ProfileCheck.changes(one, two).updated.map { it.name }, ProfileCheck.changes(two, three).updated.map { it.name }), listOf(listOf(first), listOf(first)))
        check("and is the same when nothing flipped", ProfileCheck.changes(one, three).updated.isEmpty(), true)
        DemoAnswers.reset()

        check("a rekey", run("Tokyo", "vpn-rekey 'tv' x"), "REKEYED=tv")
        check("only the first server has an AmneziaWG profile", listOf(DemoAnswers.profiles("tv", "Tokyo").size, DemoAnswers.profiles("tv", "Oregon").size), listOf(1, 0))
        val awg = DemoAnswers.profiles("tv", "Tokyo")[0]
        check("its place", ProfileFile.place(awg.file).file, "amneziawg-tv.conf")
        check("with its own keys and no WireGuard address", listOf(awg.text.contains("Jc = 5"), awg.text.contains("10.7.0.")), listOf(true, false))
        // Tar negative size rejection & ProfileFile.place traversal safety
        val negHdr = ByteArray(1024)
        "a.ov".toByteArray().copyInto(negHdr, 0)
        "-1".toByteArray().copyInto(negHdr, 124)
        negHdr[156] = '0'.code.toByte()
        check("Tar rejects negative size", read(negHdr) == null, true)
        check("ProfileFile.place sanitizes traversal", listOf(ProfileFile.place("../etc/passwd").file, ProfileFile.place("..").file, ProfileFile.place(".").file, ProfileFile.place("").file),
            listOf("passwd", "", "", ""))
    }
}
