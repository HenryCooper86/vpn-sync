package local.vpnsync.model

import java.time.Instant
import kotlin.test.Test
import local.vpnsync.model.ServerDisguise.Device.State

/** Stronger Disguise: what the server says, each device's state at its limits, a profile's kind, and the silent ports. */
class ServerDisguiseTest {
    private val now = Instant.ofEpochSecond(1_700_000_000)
    private fun ago(s: Long) = now.minusSeconds(s)
    private fun device(stronger: Boolean, seen: Instant? = null, since: Instant? = null) = ServerDisguise.Device("a", stronger, seen, null, since)

    @Test fun read() {
        val t = now.epochSecond
        val d = ServerDisguise.parse(
            "adding it\nSTRONG\t51831\nDEVICE\tphone\tstronger\t${t - 500}\t${t - 30}\t${t - 900}\nDEVICE\tlaptop\tstronger\t${t - 500}\t0\t${t - 900}\n" +
                "DEVICE\ttv\tstandard\t${t - 40}\t0\t0\nDEVICE\tshort\tstandard\n",
        )!!
        check("the port", d.port, 51831)
        check("how many", listOf(d.stronger, d.devices.size), listOf(2, 3))
        check("seen on the one in use", d.devices.map { it.seen }, listOf(ago(30), null, ago(40)))
        check("and on the standard one", d.devices[0].seenStandard, ago(500))
        check("waiting", d.pending.map { it.name }, listOf("laptop"))
        check("nobody on it", ServerDisguise.parse("STRONG\toff\n"), ServerDisguise())
        check("not an answer", ServerDisguise.parse("usage: vpn-addon list"), null)
        check("no AmneziaWG", ServerDisguise.missing("vpn-addon: AmneziaWG isn't installed"), true)
    }

    @Test fun states() {
        check("within 3 minutes", device(false, ago(179)).state(now), State.Connected)
        check("at 3 minutes", device(true, ago(180)).state(now), State.Seen(ago(180)))
        check("less than a day", device(true, since = ago(86_399)).state(now), State.Send)
        check("after a day", device(true, since = ago(86_400)).state(now), State.Old)
        check("no date", device(true).state(now), State.Send)
        check("never", device(false).state(now), State.Never)
        check("who waits", listOf(device(true).waits, device(false).waits, device(true, now).waits), listOf(true, false, false))
        check("said", listOf(device(false, now).say(now), device(false, ago(7200)).say(now), device(true).say(now), device(true, since = ago(90_000)).say(now)),
            listOf("Connected", "Last seen 2 hours ago", "Send the new profile to finish", "Not connected yet. Its app may be too old."))
    }

    @Test fun whichProfile() {
        check("stronger", ServerDisguise.isStronger("[Interface]\nS1 = 1\nS2 = 2\nS3 = 3\n"), true)
        check("standard", ServerDisguise.isStronger("[Interface]\nS1 = 1\nS2 = 2\n"), false)
        val two = "[Interface]\nS1 = 1\nS2 = 2\nS3 = 3\n"
        check("which version", listOf(two, two + "HeaderProtectionKey = x\n", "[Interface]\nS1 = 1\n").map { ServerDisguise.isOld(it) }, listOf(true, false, false))
    }

    @Test fun aNewerOneIsOut() {
        val on = "DEVICE\tpixel\tstronger\t0\t0\t0\n"; val off = "DEVICE\tpixel\tstandard\t0\t0\t0\n"
        fun read(s: String) = ServerDisguise.parse(s)!!.let { Triple(it.port, it.old, it.renewable) }
        check("version 2", read("STRONG\t51831\told\n$on"), Triple(51831, true, true))
        check("nobody on it", read("STRONG\t51831\told\n$off"), Triple(51831, true, false))
        check("version 3.1", read("STRONG\t51831\n$on"), Triple(51831, false, false))
        check("none", read("STRONG\toff\n$off"), Triple(null, false, false))
    }

    @Test fun homeAndRelayPorts() {
        val ports = ServerPort.parse("PORT\thome\tudp\t51822\nPORT\trelay\tudp\t51900\nPORT\twireguard\tudp\t51820\n")
        check("named", ports.map { portLabel(it.vpn) }, listOf("Reach Home", "Two Servers in a Row", "WireGuard"))
        check("they stay silent", ports.map { it.silent }, listOf(true, true, false))
    }

    @Test fun theSampleRemembers() {
        DemoAnswers.reset()
        fun run(args: String, server: String = "Tokyo") = DemoAnswers.run(server, "sudo -n /usr/local/sbin/vpn-addon strong $args", now)
        fun on() = ServerDisguise.parse(run("status").text)!!.devices.filter { it.stronger }.map { it.name }
        val first = ServerDisguise.parse(run("status").text)!!
        check("two on the stronger one, one waits", listOf(first.stronger, first.pending.size), listOf(2, 1))
        val (a, b) = first.devices.map { it.name }
        run("not '$a'"); check("back", on(), listOf(b))
        run("not '$b'"); check("nobody", ServerDisguise.parse(run("status").text)!!.port, null)
        run("use '$a'"); check("again", on(), listOf(a))
        check("not an old one", ServerDisguise.parse(run("renew").text)!!.old, false)
        check("nor its profile", DemoAnswers.profiles(a, "Tokyo").map { ServerDisguise.isOld(it.text) }, listOf(false))
        check("its profile", DemoAnswers.profiles(a, "Tokyo").map { ServerDisguise.isStronger(it.text) }, listOf(true))
        check("another's", DemoAnswers.profiles(b, "Tokyo").map { ServerDisguise.isStronger(it.text) }, listOf(false))
        DemoAnswers.disguiseMissing = true
        check("none", run("status").code, 66)
        check("too old", run("status", DemoAnswers.oldTools).tooOld("vpn-addon", "strong"), true)
        DemoAnswers.reset()
    }
}
