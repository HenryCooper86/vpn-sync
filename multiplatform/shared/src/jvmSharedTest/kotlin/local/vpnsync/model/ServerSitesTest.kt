package local.vpnsync.model

import kotlin.test.Test

/** Choose Sites: what the server says, the words sent back, what counts as a site and where one goes (the Swift cases). */
class ServerSitesTest {
    private val text = "SITES\tbut\tdevice\nSITE\t@cn\nSITE\tbank.example.com\nSITE\t@nothing\nSITE\tnot a site\n" +
        "SITEGROUP\tcn\tcn baidu.com qq.com\nSITEGROUP\tstreaming\tnetflix.com\nSOMETHING\tnew\n"
    private val s = ServerSites.parse(text)!!
    private val all = s.copy(mode = ServerSites.Mode.everything)

    @Test fun read() {
        check("the choice", listOf(s.mode.name, "${s.chosen}"), listOf("but", "true"))
        check("groups and the device's own", s.groups.map { it.name } + s.own, listOf("cn", "bank.example.com"))
        check("what's in a group", s.known[ServerSites.Group.cn], listOf("cn", "baidu.com", "qq.com"))
        check("the server's choice", ServerSites.parse("SITES\teverything\tserver\n")?.chosen, false)
        check("no SITES line, or a mode from a newer server", listOf(ServerSites.parse("SITE\t@cn\n"), ServerSites.parse("SITES\tsomehow\tdevice\n")), listOf(null, null))
        check("subscriptions off", listOf(ServerSites.off("vpn-sub: subscriptions are off"), ServerSites.off("vpn-sub: no device named x here")), listOf(true, false))
    }

    @Test fun words() {
        check("the command's words", s.words, listOf("but", "cn", "bank.example.com"))
        check("the server tool's words", s.toolWords, listOf("but", "@cn", "bank.example.com"))
        val two = s.copy(groups = setOf(ServerSites.Group.social, ServerSites.Group.cn, ServerSites.Group.ai))
        check("groups in one order", two.toolWords, listOf("but", "@cn", "@ai", "@social", "bank.example.com"))
        check("everything has no words after it", listOf(all.words, all.toolWords), listOf(listOf("everything"), listOf("everything")))
        check("everything is the same whatever was picked", all.same(all.copy(own = emptyList())), true)
        check("another pick isn't the same", s.same(two), false)
        val none = s.copy(groups = emptySet(), own = emptyList())
        check("all but nothing isn't a choice", listOf(none.complete, s.complete, all.complete), listOf(false, true, true))
    }

    @Test fun whatIsASite() {
        check(
            "typed or copied",
            listOf("https://www.Example.com/a?b=1#c", " example.com. ", "example.com:8443", "http://a.b-c.example.org/", "bücher.de").map { ServerSites.site(it) },
            listOf("example.com", "example.com", "example.com", "a.b-c.example.org", "xn--bcher-kva.de"),
        )
        check(
            "what isn't a site",
            listOf("", "example", "-a.com", "a-.com", "a..com", "1.2.3.4", "a b.com", "a.com;reboot", "@cn", "\$(x).com", "a.".repeat(61) + "com", "é..com", "ü".repeat(70) + ".de")
                .filter { ServerSites.site(it) != null },
            emptyList(),
        )
    }

    @Test fun whereASiteGoes() {
        fun went(x: ServerSites) = listOf("baidu.com", "map.baidu.com", "notbaidu.com", "https://bank.example.com/x", "example.com", "netflix.com")
            .map { if (x.throughVPN(it) == true) "vpn" else "direct" }
        check("all but some", went(s), listOf("direct", "direct", "vpn", "direct", "vpn", "vpn"))
        check("only some", went(s.copy(mode = ServerSites.Mode.only)), listOf("vpn", "vpn", "direct", "vpn", "direct", "direct"))
        check("everything", went(all), listOf("vpn", "vpn", "vpn", "vpn", "vpn", "vpn"))
        check("nowhere for what isn't a site", listOf(s.throughVPN(""), all.throughVPN("hello")), listOf(null, null))
    }

    @Test fun theSampleRemembers() {
        DemoAnswers.reset()
        fun run(args: String, server: String = "Tokyo") = DemoAnswers.run(server, "sudo -n /usr/local/sbin/vpn-sub sites $args")
        fun read(args: String) = ServerSites.parse(run(args).text)!!
        val first = read("'alex-iphone'")
        check("the sample's choice", listOf(first.mode.name) + first.groups.map { it.name } + first.own, listOf("but", "cn", "bank.example.com", "work.example.com"))
        var choice = ServerSites(mode = ServerSites.Mode.only, groups = setOf(ServerSites.Group.ai, ServerSites.Group.cn), own = listOf("bank.example.com"))
        check("saved", read("'alex-iphone' 'only' '@cn' '@ai' 'bank.example.com'").same(choice), true)
        check("and remembered", read("'alex-iphone'").same(choice), true)
        check("not for another device", read("'guest'").mode, ServerSites.Mode.but)
        choice = choice.copy(mode = ServerSites.Mode.everything)
        check("everything", read("'alex-iphone' 'everything'").same(choice), true)
        val old = run("'alex-iphone'", DemoAnswers.oldTools)
        check("too old", old.code != 0 && old.tooOld("vpn-sub", "sites"), true)
        DemoAnswers.reset()
    }
}
