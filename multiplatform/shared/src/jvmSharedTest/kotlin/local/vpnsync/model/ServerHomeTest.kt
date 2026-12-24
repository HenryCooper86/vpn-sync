package local.vpnsync.model

import kotlin.test.Test

/** Reach Home's parsing, wording and what's sent (shared/ServerHome.swift's cases), and the sample servers' answers. */
class ServerHomeTest : ModelTest() {
    private val out = "HOME\ton\tlinux\traspberry-pi\t192.168.1.0/24\t1765000000\t-\nHOMEWHO\t@Alex\nHOMEWHO\tpixel-8\n" +
        "HOMEDEV\t192.168.1.20\tfiles\tnas\tfamily-files\t10.80.77.10\ton\nHOMEDEV\t192.168.1.31\tprinter\tprinter\t-\t10.80.77.11\toff\n" +
        "HOMEDEV\t192.168.1.50\ttoaster\tdevice\tThe Toaster\t10.80.77.12\ton\nHOMEDEV\tshort\nnoise\n"

    @Test fun theLines() {
        val h = ServerHome.parse(out)!!
        check("home", listOf(h.state, h.way, h.host, h.network, h.problem), listOf(ServerHome.State.on, ServerHome.Way.linux, "raspberry-pi", "192.168.1.0/24", null))
        check("who", h.who, listOf("@Alex", "pixel-8"))
        check("things, an unknown kind is a web page", h.things.map { "${it.kind} ${it.domain} ${it.on} ${it.here}" },
            listOf("files nas.home true 10.80.77.10", "printer printer.home false 10.80.77.11", "web device.home true 10.80.77.12"))
        check("what they open with", h.things.map { it.url }, listOf("smb://nas.home", null, "http://device.home"))
        check("what a phone calls them", h.things.map { it.label }, listOf("Family files", "Printer", "The Toaster"))
        check("shared", h.shared, 2)
        check("off", ServerHome.parse("HOME\toff\t-\t-\t-\t0\t-\n"), ServerHome())
        check("no HOME line", ServerHome.parse("usage: vpn-home"), null)
        check("an odd name from the server opens nothing", h.things[0].copy(name = "a b;c").url, null)
    }

    @Test fun whoCanReach() {
        val h = ServerHome.parse(out)!!
        val people = mapOf("iphone" to "Alex", "laptop" to "Alex", "tv" to "Maya")
        check("a person's devices all count", h.devices(listOf("iphone", "laptop", "tv", "pixel-8", "other")) { people[it] }, listOf("iphone", "laptop", "pixel-8"))
        check("how many", listOf(h.whoText(3), h.whoText(1), h.whoText(0), ServerHome().whoText(0)), listOf(
            "3 devices. Everyone else sees nothing of your home.", "1 device. Everyone else sees nothing of your home.",
            "Nobody yet: who you chose has no device here.", "Nobody yet. Choose who can."))
    }

    @Test fun words() {
        check("headlines", ServerHome.State.entries.map { ServerHome(it).headline },
            listOf("No home yet", "Waiting for home to connect", "Home is connected", "Home isn't connected"))
        check("home's name", listOf(ServerHome(host = "pi").homeName, ServerHome(way = ServerHome.Way.router).homeName, ServerHome().homeName), listOf("pi", "Your router", "Home"))
        check("lost", ServerHome(ServerHome.State.lost, host = "pi").problemText("Tokyo"), "pi hasn't answered for a few minutes. Is it on, and online?")
        check("problems", listOf("its rules aren't in the firewall; x", "the .home names aren't answered now", "something else", null).map { ServerHome(ServerHome.State.on, problem = it).problemText("Tokyo") },
            listOf("Its firewall rules are missing; the server puts them back within a minute.", "The .home names don't work right now. Tokyo starts them again by itself.", "something else", null))
        check("refusals", listOf("vpn-home: home isn't connected now", "home's network isn't known yet", "nas is another one's name", "not a home network: 8.8.8.0/24", "this server's system has no WireGuard of its own", "other").map { ServerHome.refusal(it) != null },
            listOf(true, true, true, true, true, false))
        check("the code is all but the lines", ServerHome.code("vpn-sync: note\n  installing\necho abc | sudo bash\n$out"), "echo abc | sudo bash\nnoise")
        check("router's settings keep their blank line", ServerHome.code("[Interface]\nA = 1\n\n[Peer]\nB = 2\n\nHOME\twaiting\trouter\t-\t-\t0\t-\n"), "[Interface]\nA = 1\n\n[Peer]\nB = 2")
        check("names", listOf("Family Files", " NAS.home ", "café!", "--a--b--", "…", "x".repeat(40)).map { ServerHome.name(it) },
            listOf("family-files", "nas", "caf", "a-b", null, "x".repeat(32)))
    }

    @Test fun whatIsSent() {
        check("setup", listOf(ServerHome.setUpWords(ServerHome.Way.linux, "x"), ServerHome.setUpWords(ServerHome.Way.router, "192.168.1.0/24"),
            ServerHome.setUpWords(ServerHome.Way.router, "192.168.1.0/24; reboot"), ServerHome.setUpWords(ServerHome.Way.mac, "")).map { it?.joinToString(" ") },
            listOf("setup linux", "setup router --lan '192.168.1.0/24'", null, null))
        check("networks", listOf("192.168.1.0/24", "10.0.0.0/22", "172.16.5.0/29", "8.8.8.0/24", "192.168.1.0/16", "192.168.1.0", "").map { ServerHome.isNetwork(it) },
            listOf(true, true, true, false, false, false, false))
        check("this device's network", listOf(
            ServerHome.networkOf(byteArrayOf(192.toByte(), 168.toByte(), 1, 37), 24), ServerHome.networkOf(byteArrayOf(10, 1, 6, 9), 22),
            ServerHome.networkOf(byteArrayOf(8, 8, 8, 8), 24), ServerHome.networkOf(byteArrayOf(10, 0, 0, 1), 8),
        ), listOf("192.168.1.0/24", "10.1.4.0/22", null, null))
        check("share", listOf(
            ServerHome.shareWords("192.168.1.20", true), ServerHome.shareWords("192.168.1.20", false, "files"),
            ServerHome.shareWords("192.168.1.20'; x", true), ServerHome.shareWords("192.168.1.20", true, "a b"),
        ).map { it?.joinToString(" ") }, listOf("share '192.168.1.20' on", "share '192.168.1.20' off 'files'", null, null))
        check("who", ServerHome.whoWords(listOf("pixel-8", "@O'Brien Family", "bad name", "@", "x;y")).joinToString(" "), "who 'pixel-8' '@O'\\''Brien Family'")
        check("nobody", ServerHome.whoWords(emptyList()), listOf("who", "none"))
    }

    /** The sample's home: a Raspberry Pi with two things shared, as demo/main.swift's "at-home". */
    @Test fun theSample() {
        DemoAnswers.reset()
        fun run(command: String) = DemoAnswers.run("Tokyo", "/usr/local/sbin/vpn-home $command").text
        fun home(command: String) = ServerHome.parse(run(command))!!
        val h = home("status")
        check("connected", listOf(h.state, h.host, h.who), listOf(ServerHome.State.on, "raspberry-pi", listOf("@Alex")))
        check("its things", h.things.map { "${it.name} ${it.called} ${it.on}" }, listOf("nas family-files true", "printer null true", "camera front-door false"))
        check("shared and renamed", home("share '192.168.1.40' on 'door'").things.map { "${it.name} ${it.on}" }.last(), "door true")
        check("by name", home("share 'door' off").things.last().on, false)
        check("who", home("who '@Alex' 'pixel-8'").who, listOf("@Alex", "pixel-8"))
        check("nobody", home("who none").who, emptyList<String>())
        check("off", home("off"), ServerHome())
        val set = run("setup linux")
        check("the command", ServerHome.code(set).startsWith("echo ") && ServerHome.code(set).endsWith("sudo bash"), true)
        check("then it waits", listOf(home("status").state, home("status").way), listOf(ServerHome.State.waiting, ServerHome.Way.linux))
        check("the router's settings", ServerHome.code(run("setup router --lan '192.168.1.0/24'")).startsWith("[Interface]\n"), true)
        check("asked again", ServerHome.code(run("code")).contains("[Peer]"), true)
        check("Oregon's tools are older", DemoAnswers.run("Oregon", "/usr/local/sbin/vpn-home status").code, 127)
        DemoAnswers.reset()
    }
}
