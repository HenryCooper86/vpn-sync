package local.vpnsync.model

import java.time.Instant
import kotlin.test.Test
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.jsonPrimitive

/** The care features' parsing, wording and what's sent: the cases of tests/test_shared.swift's serverCare(). */
class ServerCareModelTest : ModelTest() {
    private val out = "AUDIT\tok\tssh_password\tSSH password login is disabled (key-only)\nAUDIT\twarn\tauto_updates\tAutomatic security updates are not enabled — x\n" +
        "AUDIT\tfail\tfile_perms\tOthers can read secrets: /etc/vpn-sync/notify.json (644)\nAUDIT\tok\tfail2ban\tfail2ban active (14 SSH IPs banned total)\n" +
        "AUDIT\tok\tports\tPublic TCP listening ports: 22 443\nAUDIT\twarn\treality_port\tReality is on TCP 8443 (and 8444): on another port\n" +
        "AUDIT\twarn\treality_site\tReality looks like www.apple.com: looking like one of Apple's sites gets a server's IP address blocked. Find a better site\n" +
        "AUDIT\tok\tmptcp\tMPTCP is off in the kernel\nAUDIT\tweird\tsomething\tNew thing\nnoise\nAUDIT\tok\n"

    @Test fun theAudit() {
        val found = SecurityAudit.parse(out)
        check("every AUDIT line, and no other", found.map { it.id }, listOf("ssh_password", "auto_updates", "file_perms", "fail2ban", "ports", "reality_port", "reality_site", "mptcp", "something"))
        check("levels, an unknown one is a warning", found.map { it.level.raw }, listOf("ok", "warn", "fail", "ok", "ok", "warn", "warn", "ok", "warn"))
        check("worded: ssh", found[0].text, "SSH password login is off (key only)")
        check("worded: fail2ban's figure", found[3].text, "fail2ban is running (14 SSH addresses banned so far)")
        check("worded: ports", found[4].text, "Public TCP ports listening: 22 443")
        check("worded: Reality's port", found[5].text, "Reality is on TCP 8443: on another port than 443 a server's address is blocked more easily")
        check("worded: Reality's site", found[6].text, "Reality looks like www.apple.com: looking like one of Apple's sites gets a server's address blocked")
        check("worded: MPTCP", found[7].text, "MPTCP is off in the kernel")
        check("an unknown one as the server put it", listOf(found[2].text, found[8].text), listOf("Others can read secrets: /etc/vpn-sync/notify.json (644)", "New thing"))
        check("how many need a look", SecurityAudit.problems(found), 5)
        check("summary", listOf(SecurityAudit.summary(found), SecurityAudit.summary(found.take(1)), SecurityAudit.summary(emptyList())),
            listOf("5 checks need a look.", "All 1 checks passed.", "Nothing was checked."))
        check("not an audit", SecurityAudit.parse("vpn-audit: usage").isEmpty(), true)
    }

    private fun json(d: ByteArray?): Map<String, String>? = d?.let { (Json.parseToJsonElement(it.decodeToString()) as JsonObject).mapValues { e -> e.value.jsonPrimitive.content } }

    @Test fun alerts() {
        val al = ServerAlerts.parse("NOTIFY\ton\tntfy\tTokyo\t1765000000\t-\nWATCH\tOregon\tup\t0\t1.2.3.4\t22\nHEARTBEAT\thc-ping.com\t0\tthe service answered 404\n")!!
        check("alerts on", "${al.kind} ${al.isOn} ${al.watching.size} ${al.heartbeat} ${al.heartbeatError} ${al.error == null} ${al.sent == Instant.ofEpochSecond(1765000000)}", "ntfy true 1 hc-ping.com the service answered 404 true true")
        check("alerts off", ServerAlerts.parse("NOTIFY\toff\n")!!.isOn, false)
        check("not alerts", ServerAlerts.parse("usage: vpn-notify"), null)
        check("the alerts' words", listOf(al.summary, ServerAlerts().summary, ServerAlerts(kind = "telegram").kindName), listOf("On, with ntfy", "Off", "Telegram"))
        check("ntfy's settings", json(AlertsSetup.settings(AlertsSetup.Kind.ntfy, "Tokyo", "en", " https://ntfy.sh/topic\n", " tk_abc\n", "")),
            mapOf("kind" to "ntfy", "label" to "Tokyo", "lang" to "en", "url" to "https://ntfy.sh/topic", "token" to "tk_abc"))
        check("Telegram's settings", json(AlertsSetup.settings(AlertsSetup.Kind.telegram, "Tokyo", "zh-Hans", "", "123456:ABC", "42")),
            mapOf("kind" to "telegram", "label" to "Tokyo", "lang" to "zh-Hans", "token" to "123456:ABC", "chat" to "42"))
        check("the webhook's settings", json(AlertsSetup.settings(AlertsSetup.Kind.webhook, "Tokyo", "en", "https://example.com/x", "ignored", "ignored")),
            mapOf("kind" to "webhook", "label" to "Tokyo", "lang" to "en", "url" to "https://example.com/x"))
        check("not ready: http, nothing, a bot without its chat", listOf(
            AlertsSetup.settings(AlertsSetup.Kind.webhook, "T", "en", "http://x", "", "") == null,
            AlertsSetup.settings(AlertsSetup.Kind.ntfy, "T", "en", "", "", "") == null,
            AlertsSetup.settings(AlertsSetup.Kind.telegram, "T", "en", "", "1:x", " ") == null), listOf(true, true, true))
        check("a secret with a quote in it stays one value", json(AlertsSetup.settings(AlertsSetup.Kind.telegram, "T", "en", "", "a\"b'c", "1"))?.get("token"), "a\"b'c")
        check("the keys are sorted, as the Swift writes them", AlertsSetup.settings(AlertsSetup.Kind.webhook, "T", "en", "https://x", "", "")!!.decodeToString(),
            """{"kind":"webhook","label":"T","lang":"en","url":"https://x"}""")
        check("language", listOf(AlertsSetup.language("zh-Hans"), AlertsSetup.language("zh-Hant"), AlertsSetup.language("en"), AlertsSetup.language(null)), listOf("zh-Hans", "zh-Hans", "en", "en"))
        check("the heartbeat", listOf(" https://hc-ping.com/abc \n", "http://hc-ping.com/abc", "https://", "https://a b").map { json(AlertsSetup.heartbeat(it))?.get("url") ?: "" },
            listOf("https://hc-ping.com/abc", "", "", ""))
    }

    @Test fun dynamicDNS() {
        val duck = DynamicDNS.Provider.duckdns
        val cf = DynamicDNS.Provider.cloudflare
        check("DuckDNS names", listOf("mytokyo", "mytokyo.duckdns.org", "my-tokyo", "a.b.c", "x'y", "", "a b", "$(id)").map { DynamicDNS.validName(it, duck) },
            listOf(true, true, true, false, false, false, false, false))
        check("Cloudflare names", listOf("vpn.example.com", "vpn", "1.2.3.4", "a.b-c.d", "a..b", "a.b;ls", "vpn.example.com ").map { DynamicDNS.validName(it, cf) },
            listOf(true, false, false, true, false, false, true))
        check("the token as one line", listOf(DynamicDNS.tokenInput(" ab cd\n ef\t")!!.decodeToString(), if (DynamicDNS.tokenInput(" \n") == null) "none" else "some"), listOf("abcdef\n", "none"))
        check("the arguments", listOf(DynamicDNS.setArguments(duck, " mytokyo "), DynamicDNS.setArguments(cf, "vpn.example.com")), listOf("duckdns 'mytokyo'", "cloudflare 'vpn.example.com'"))
        check("a name is quoted whatever is in it", DynamicDNS.setArguments(duck, "a'b"), "duckdns 'a'\\''b'")
        val dd = DynamicDNS.parse("DDNS\ton\tduckdns\tmytokyo.duckdns.org\t198.51.100.24\t198.51.100.24\t0\t-\n")!!.dns!!
        check("it leads here", listOf(dd.statusText, dd.providerName), listOf("It leads to 198.51.100.24, the server's IP.", "DuckDNS"))
        val off = dd.copy(leads = emptyList())
        check("it doesn't yet", off.statusText, "It doesn't lead to the server's IP 198.51.100.24 yet. The server moves it by itself within 15 minutes.")
        check("the last update failed", off.copy(problem = "token refused").statusText, "The last update failed: token refused. It's tried again every 15 minutes.")
        val own = DynamicDNS.Provider.own
        check("names of your own", listOf("vpn.example.com", "vpn", "1.2.3.4", "a..b", "a.b;ls", "vpn.example.com ").map { DynamicDNS.validName(it, own) },
            listOf(true, false, false, false, false, true))
        check("kept in small letters, no last dot", DynamicDNS.fullName(" VPN.Example.com. ", own), "vpn.example.com")
        check("the arguments for one", DynamicDNS.setArguments(own, " vpn.example.com "), "own 'vpn.example.com'")
        val mine = DynamicDNS.parse("DDNS\ton\town\tvpn.example.com\t198.51.100.24\t198.51.100.24\t0\t-\n")!!.dns!!
        check("your own, leading here", listOf(mine.statusText, mine.providerName, mine.allGood), listOf("It leads to 198.51.100.24, the server's IP.", "Your own name", true))
        val elsewhere = DynamicDNS.parse("DDNS\ton\town\tvpn.example.com\t198.51.100.24\t203.0.113.9\t0\tit leads to 203.0.113.9, not to this server's IP 198.51.100.24\n")!!.dns!!
        val change = "It doesn't lead to the server's IP 198.51.100.24. It's a name of your own: change its record where you keep your DNS."
        check("your own, leading elsewhere: the problem isn't said again", listOf(elsewhere.statusText, elsewhere.allGood), listOf(change, false))
        check("your own, nowhere", elsewhere.copy(leads = emptyList(), problem = null).statusText, change)
        val back = mine.copy(problem = "it leads to nothing, not to this server's IP 198.51.100.24")
        check("your own goes by where it leads alone", listOf(back.statusText, back.allGood), listOf("It leads to 198.51.100.24, the server's IP.", true))
        check("another provider's problem counts", dd.copy(problem = "token refused").allGood, false)
        check("off", DynamicDNS.parse("DDNS\toff\n"), DynamicDNS.Status(null))
        check("neither", DynamicDNS.parse("usage: vpn-ddns"), null)
    }

    @Test fun thePassphrase() {
        val p = BackupFile.Problem.entries
        check("a passphrase", listOf(BackupFile.problem("", ""), BackupFile.problem("short", "short"), BackupFile.problem("long enough pass", "long enough pasz"), BackupFile.problem("long enough pass", "long enough pass")),
            listOf(p[0], p[1], p[2], null))
        check("ten characters, not bytes", listOf(BackupFile.problem("口令口令口令口令口令", "口令口令口令口令口令"), BackupFile.problem("口令口令口令口令口", "口令口令口令口令口")), listOf(null, p[1]))
        check("the passphrase's words", listOf(BackupFile.words(p[1]), BackupFile.words(p[2])), listOf("Use a passphrase of at least 10 characters.", "The two passphrases differ."))
        check("the file's name is the command's", BackupFile.fileName("Tokyo", Instant.parse("2026-12-16T04:10:00Z"), java.time.ZoneId.of("Asia/Shanghai")), "VPNSync-Tokyo-2026-12-16-1210.vpnbackup")
        check("and can't leave its folder", BackupFile.safeFileName("../a/b\\c", Instant.EPOCH, java.time.ZoneOffset.UTC), "VPNSync-.._a_b_c-1970-01-01-0000.vpnbackup")
    }

    @Test fun theGuard() {
        check("guard on", ServerGuard.onArguments(2_199_023_255_552, false, 1_400_000_000_000, listOf("pixel-8", "alex-iphone")),
            "on --allowance 2199023255552 --counts both --used 1400000000000 --keep alex-iphone,pixel-8")
        check("guard on, only data out, none kept", ServerGuard.onArguments(1000, true, 5, emptyList()), "on --allowance 1000 --counts out --used 5")
        check("names the server can't keep are left out", ServerGuard.keepable(listOf("ok_1", "a b", "x;y", "this-name-is-too-long", "", "a,b", "Zed")), listOf("Zed", "ok_1"))
        check("guard used, the UTC month", listOf(ServerGuard.usedArguments(100, Instant.ofEpochSecond(1_767_225_599)), ServerGuard.usedArguments(100, Instant.ofEpochSecond(1_767_225_600))),
            listOf("used 100 2025-12", "used 100 2026-01"))
        val g = ServerGuard.parse("GUARD\ton\t2199023255552\tout\t1400\t2026-12\t1765000000\t2\talex-iphone,pixel-8\n")!!
        check("guard status", "${g.on} ${g.outOnly} ${g.kept.size} ${g.paused}", "true true 2 2")
        check("guard off", ServerGuard.parse("GUARD\toff\n")?.on, false)
        check("an older vpn-usage has no GUARD line", ServerGuard.parse("usage: vpn-usage report"), null)
        check("words", listOf(g.keptText, g.pausedText, ServerGuard().keptText), listOf("Never paused: alex-iphone, pixel-8.", "It has paused 2 devices until the next month.", "No device is kept: it would pause all of them."))
    }

    @Test fun thePrivacySwitches() {
        val three = ServerPrivacy.parse("PRIVACY\tapart\ton\tsame\t-\nPRIVACY\tdns\ton\tcloudflare\t-\nnoise\nPRIVACY\tlogs\toff\t7\t-\nPRIVACY\tinternals\ton\t-\t-\nPRIVACY\tnew\ton\t-\t-\n")!!
        check("three of four", "${three.onCount} ${three.headline} ${three.allGood} ${three.samePerson} ${three.provider} ${three.days}", "3 3 of 4 on false true cloudflare 7")
        check("what's missing", three.summary("Tokyo"), "Logs stay until the server needs the space.")
        val full = ServerPrivacy.parse("PRIVACY\tapart\ton\tall\t-\nPRIVACY\tdns\ton\tquad9\tQuad9 doesn't answer\nPRIVACY\tlogs\ton\t1\t-\nPRIVACY\tinternals\ton\t-\t-\n")!!
        check("all on, and one doesn't work", "${full.allOn} ${full.allGood} ${full.samePerson} ${full.summary("Tokyo")}", "true false false Quad9 doesn't answer right now, so sites may not open.")
        check("AdGuard Home's", ServerPrivacy.parse("PRIVACY\tdns\toff\tadguard\t-\n")?.let { "${it.adGuard} ${it.provider} ${it.onCount} ${it.headline}" }, "true quad9 0 Nothing is on yet")
        check("not an answer", ServerPrivacy.parse("vpn-privacy: usage\nPRIVACY\tapart\tmaybe\t-\t-\n"), null)
        val k = ServerPrivacy.Key.entries
        check("the words for each change", listOf(
            ServerPrivacy.command(k[0], true), ServerPrivacy.command(k[0], true, samePerson = false), ServerPrivacy.command(k[1], true, "mullvad"), ServerPrivacy.command(k[1], false, "mullvad"),
            ServerPrivacy.command(k[2], true, "3"), ServerPrivacy.command(k[2], false), ServerPrivacy.command(k[3], true),
        ).map { it.joinToString(" ") }, listOf("apart on", "apart on --same-person off", "dns mullvad", "dns off", "logs 3", "logs off", "internals on"))
        check("a refusal", ServerPrivacy.refusal("  server: Quad9 doesn't answer this server over TLS (port 853); everything is as it was"), "Quad9 doesn't answer this server, so nothing was changed. Try another provider.")
        check("another refusal", ServerPrivacy.refusal("vpn-sync: lost the connection"), null)
    }
}
