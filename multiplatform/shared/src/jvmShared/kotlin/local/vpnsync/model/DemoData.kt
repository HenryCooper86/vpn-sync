package local.vpnsync.model

import java.time.DayOfWeek
import java.time.Instant
import java.util.Base64
import java.util.Locale
import kotlin.math.cos
import kotlin.math.floor
import kotlin.math.sin

// Made-up servers, devices and traffic for screenshots and trying the apps without a server:
// the same lines vpn-status and vpn-usage print, computed from the clock so speeds move
// smoothly and some devices connect and disconnect. Names are invented; server addresses are
// from the documentation range (198.51.100.0/24) and device addresses are GeoIP test addresses.

object DemoData {
    data class Device(
        val name: String,
        val vpn: String,            // OpenVPN, WireGuard
        val ip: String,             // where it connects from
        val platform: String?,      // what an OpenVPN client reports
        val app: String?,
        val down: Double,           // typical download, bytes/s
        val up: Double,
        val phase: Double,
        /** online in this many of every 6 slots of `slot` seconds (6 = always, 0 = never) */
        val presence: Int,
        val monthMB: Double,        // data before today, this month
    )
    data class Limit(val name: String, val daily: Long, val monthly: Long, val pause: Boolean)
    data class Paused(val name: String, val reason: String)
    data class Server(
        val name: String,
        val ip: String,
        val jump: String?,
        val devices: List<Device>,
        val limits: List<Limit>,
        val paused: List<Paused>,
    )

    val servers: List<Server> = listOf(
        Server("Tokyo", "198.51.100.24", null, listOf(
            Device("macbook-pro", "WireGuard", "89.160.20.112", null, null, 2_400_000.0, 310_000.0, 0.0, 6, 41_000.0),
            Device("alex-iphone", "WireGuard", "81.2.69.142", null, null, 640_000.0, 90_000.0, 1.3, 6, 12_800.0),
            Device("pixel-8", "OpenVPN", "216.160.83.56", "android", "OpenVPN Connect 3.4.2", 380_000.0, 60_000.0, 2.1, 6, 6_900.0),
            Device("living-room-tv", "WireGuard", "2.125.160.216", null, null, 3_100_000.0, 45_000.0, 0.7, 4, 58_000.0),
            Device("ipad", "WireGuard", "81.2.69.160", null, null, 150_000.0, 20_000.0, 3.0, 0, 2_100.0),
            Device("work-laptop", "OpenVPN", "89.160.20.128", "win", "OpenVPN Connect 3.5.0", 0.0, 0.0, 0.0, 0, 20_300.0),
            Device("guest", "WireGuard", "216.160.83.61", null, null, 90_000.0, 12_000.0, 4.2, 2, 650.0),
        ), listOf(Limit("work-laptop", 0, 20L * 1_073_741_824, true), Limit("guest", 1_073_741_824, 0, false)),
           listOf(Paused("work-laptop", "monthly"))),
        Server("Frankfurt", "198.51.100.77", null, listOf(
            Device("office-pc", "OpenVPN", "89.160.20.115", "win", "OpenVPN Connect 3.5.0", 820_000.0, 240_000.0, 0.4, 6, 22_400.0),
            Device("nas", "WireGuard", "2.125.160.218", null, null, 120_000.0, 1_400_000.0, 1.9, 6, 96_000.0),
            Device("router", "WireGuard", "81.2.69.150", null, null, 0.0, 0.0, 0.0, 0, 0.0),
        ), emptyList(), emptyList()),
        Server("Oregon", "198.51.100.140", "Tokyo", listOf(
            Device("dev-box", "WireGuard", "216.160.83.58", null, null, 510_000.0, 160_000.0, 2.6, 6, 8_300.0),
            Device("kids-tablet", "WireGuard", "216.160.83.62", null, null, 900_000.0, 40_000.0, 1.1, 5, 6_550.0),
        ), listOf(Limit("kids-tablet", 0, 8L * 1_073_741_824, true)), emptyList()),
    )

    fun server(name: String): Server? = servers.firstOrNull { it.name == name }

    /** The device that's in use from several places, and their networks (of the GeoIP test addresses). */
    const val placesDevice = "pixel-8"
    val placesNetworks = listOf("216.160.83.0", "89.160.20.0", "81.2.69.0")

    /** Counters start at midnight (UTC), so they only reset once a day. */
    private fun origin(t: Double): Double = floor(t / 86_400) * 86_400

    /**
     * Seconds a device has been online up to `t` (on a timeline where it's online `presence`
     * of every 6 slots), so its counters stand still while it's offline.
     */
    fun onlineClock(d: Device, t: Double): Double {
        if (d.presence >= 6) return t
        if (d.presence <= 0) return origin(t)
        val cycle = slot * 6
        val on = d.presence.toDouble() * slot
        val k = floor(t / cycle)
        val r = t - k * cycle
        return k * on + minOf(r, on)
    }

    /** How long each presence slot lasts: short, so connects and disconnects show up often. */
    const val slot = 50.0

    fun online(d: Device, t: Double): Boolean {
        if (d.presence <= 0) return false
        if (d.presence >= 6) return true
        val n = (t / slot).toInt() % 6
        return n < d.presence
    }

    /** Bytes since `origin`: closed-form integral of a slow wave plus a faster one, always positive so counters only grow. */
    fun counter(base: Double, phase: Double, t: Double, from: Double? = null): Long {
        if (!(base > 0)) return 0
        val o = from ?: origin(t)
        val a = base * 0.65
        val b = base * 0.35
        val c = base * 0.25
        val f = { x: Double -> a * x - b * 37 * cos(x / 37 + phase) - c * 9.3 * cos(x / 9.3 + phase * 2) }
        return maxOf(0.0, f(t) - f(o)).toLong()
    }

    /**
     * A device's byte counter (from the server's view: up = received, down = sent), counting
     * only while it's online.
     */
    fun deviceCounter(d: Device, up: Boolean, t: Double): Long =
        counter(if (up) d.up else d.down, d.phase, onlineClock(d, t), onlineClock(d, origin(t)))

    /** A made-up source port for a demo device. */
    fun demoPort(i: Int): Int = 49_152 + (i * 7_919) % 16_000

    fun vpnIP(s: Server, i: Int, d: Device): String = when (d.vpn) {
        "OpenVPN" -> "10.8.0.${i + 2}"
        else -> "10.7.0.${i + 2}"
    }

    /** One vpn-status snapshot (with TOTALS/DAY/DEVINFO/usage when `full`). */
    fun snapshot(name: String, now: Instant = Instant.now(), full: Boolean = true): List<String> {
        val s = server(name) ?: return listOf("END")
        val t = now.epochSecondsD
        val ti = t.toLong()
        val up = ti - 12 * 86_400 - 3_700
        val out = mutableListOf("SNAPSHOT\t$ti", "SERVICE\topenvpn\tactive\t$up", "SERVICE\twireguard\tactive\t$up")
        if (s.name == "Tokyo") {
            out += listOf("SERVICE\treality\tactive\t$up", "ADDON\thysteria2\tvpn\tHysteria2", "SERVICE\thysteria2\tactive\t$up",
                "ADDON\tadguard\tservice\tAdGuard Home", "SERVICE\tadguard\tactive\t$up")
        }
        if (full) out.add("UPKEEP\t0\t2\t1\t${ServerTools.version}\t0")
        out.add("HEALTH\t${7 + ti % 9}\t${412 * 1_048_576L}\t${909 * 1_048_576L}\t${(7.4 * 1_073_741_824).toLong()}\t${(38.6 * 1_073_741_824).toLong()}\t0.14")
        val fileTime = ti - ti % 10
        out.add("OVPNTIME\t$fileTime")
        // TCP counters that grow with time: about 0.4% of segments sent again (Link quality)
        val segs = (t * 820).toLong() % 4_000_000_000L
        out.add("NETQ\t$segs\t${segs / 240}\t${18 + s.devices.count { online(it, t) } * 3}")
        for ((i, d) in s.devices.withIndex()) {
            val on = online(d, t)
            val rx = deviceCounter(d, true, t)
            val tx = deviceCounter(d, false, t)
            when {
                d.vpn == "OpenVPN" && on -> {
                    val ft = fileTime.toDouble()
                    out.add("OVPN\t${d.name}\t${d.ip}\t${vpnIP(s, i, d)}\t${deviceCounter(d, true, ft)}\t${deviceCounter(d, false, ft)}\t${ti - 5_400 - i * 600}\t${demoPort(i)}")
                }
                d.vpn == "WireGuard" -> {
                    // offline peers keep their last handshake (minutes or days ago)
                    val hs = if (on) ti - 20 - i * 7 else (if (d.presence > 0) ti - 200 - i * 30 else ti - 3 * 86_400 - i * 3_600)
                    out.add("WG\t${d.name}\t${if (on) d.ip else "-"}\t${vpnIP(s, i, d)}\t$rx\t$tx\t$hs\t${if (on) demoPort(i).toString() else "-"}")
                }
            }
        }
        if (full) {
            out += listOf("PORT\topenvpn\ttcp\t443", "PORT\twireguard\tudp\t51820")
            if (s.name == "Tokyo") out += listOf("PORT\treality\ttcp\t8443", "PORT\thysteria2\tudp\t8444")
            out.add("PORT\tssh\ttcp\t22")
            val u = usage(name, now)
            out += u
            // each way through the network card: what the VPNs counted, plus the server's own (updates, DNS, other
            // services), so that Traffic shows a slice of "Other"
            var countedToday = 0.0
            var countedMonth = 0.0
            for (l in u) if (l.startsWith("USAGE\t")) {
                val f = l.split("\t")
                countedToday += (swiftDouble(f[2]) ?: 0.0) + (swiftDouble(f[3]) ?: 0.0)
                countedMonth += (swiftDouble(f[4]) ?: 0.0) + (swiftDouble(f[5]) ?: 0.0)
            }
            val today = countedToday * 1.12
            val month = countedMonth * 1.12
            out.add("TOTALS\tens5\t${(today * 1.01).toLong()}\t${today.toLong()}\t${(month * 1.01).toLong()}\t${month.toLong()}")
            for (k in 29 downTo 0) {
                val day = now.local().minusDays(k.toLong())
                // a typical day: every device's average speed over the hours it's usually on
                val typical = s.devices.fold(0.0) { a, d -> a + (d.down + d.up) * 0.65 * d.presence.toDouble() / 6 * 86_400 * 0.45 }
                val weekend = day.dayOfWeek == DayOfWeek.SATURDAY || day.dayOfWeek == DayOfWeek.SUNDAY
                val wave = 0.8 + 0.3 * sin(k.toDouble() / 2.3 + name.length.toDouble()) + (if (weekend) 0.35 else 0.0)
                val total = if (k == 0) today else wave * typical
                out.add("DAY\t${ServerDay.string(day.toInstant())}\t${(total * 0.53).toLong()}\t${(total * 0.47).toLong()}")
            }
            for (d in s.devices) { val p = d.platform; val a = d.app; if (p != null && a != null) out.add("DEVINFO\t${d.name}\t$p\t$a") }
        }
        out.add("END")
        return out
    }

    /**
     * The vpn-usage report: today = a base plus a slice of the live counters (so it grows, but
     * at a believable pace all day), month = today + monthMB.
     */
    fun usage(name: String, now: Instant = Instant.now()): List<String> {
        val s = server(name) ?: return emptyList()
        val t = now.epochSecondsD
        val today = ServerDay.string(now)
        val out = mutableListOf("USAGEAT\t${t.toLong()}\t$today")
        for (d in s.devices) if (d.monthMB > 0 || d.presence > 0) {
            val base = d.monthMB * 1_048_576 / 22
            val down = (base * 0.9).toLong() + deviceCounter(d, false, t) / 12
            val up = (base * 0.1).toLong() + deviceCounter(d, true, t) / 12
            val mDown = down + (d.monthMB * 1_048_576 * 0.9).toLong()
            val mUp = up + (d.monthMB * 1_048_576 * 0.1).toLong()
            out.add("USAGE\t${d.name}\t$down\t$up\t$mDown\t$mUp")
        }
        for (l in s.limits) out.add("LIMIT\t${l.name}\t${l.daily}\t${l.monthly}\t${if (l.pause) "pause" else "alert"}")
        for (p in s.paused) out.add("PAUSED\t${p.name}\t${p.reason}\t$today")
        // the last device is a guest's
        if (s.devices.size >= 4) {
            // two of them belong to one person, with a limit together; one has a label, a cap and hours
            val a = s.devices[0].name
            val b = s.devices[1].name
            val c = s.devices[3].name
            out += listOf("PERSON\t$a\tAlex", "PERSON\t$b\tAlex", "PLIMIT\tAlex\t0\t${107_374_182_400L}\talert",
                "LABEL\t$c\tLiving room", "CAP\t$c\t20000\t5000", "HOURS\t$c\t1-5 07:00-22:00;6-7 08:00-23:30",
                "PPLACES\tAlex\t2\talert")
            // one is in use from three places, within a limit that would pause it at a fourth
            s.devices.firstOrNull { it.name == placesDevice }?.let { d ->
                out += listOf("PLACES\t${d.name}\t3\tpause", "INUSE\t${d.name}\t3\t${placesNetworks.joinToString(",")}")
            }
        }
        // today by the hour, quiet at night and busiest in the evening (Traffic by hour)
        val hourNow = now.local().hour
        val shapes = listOf(0.18, 0.1, 0.06, 0.05, 0.05, 0.08, 0.22, 0.45, 0.6, 0.52, 0.48, 0.5, 0.62, 0.55, 0.5, 0.52,
            0.6, 0.72, 0.88, 1.0, 0.97, 0.85, 0.62, 0.35)
        for (h in 0..hourNow) {
            val shape = shapes[h]
            val mb = shape * (90 + 25 * sin(h.toDouble() * 1.7 + name.length.toDouble())) * maxOf(1, s.devices.size).toDouble() / 4
            out.add("HOUR\t%02d\t%s\t%s".format(Locale.ROOT, h, cFormat(mb * 0.88 * 1_048_576, 0), cFormat(mb * 0.12 * 1_048_576, 0)))
        }
        if (s.paused.isNotEmpty()) s.devices.lastOrNull()?.let { d ->
            out.add("EXPIRY\t${d.name}\t${ServerDay.string(now.plusSeconds(12 * 86_400.0))}")
        }
        return out
    }

    private class Seg(var from: Int, var to: Int, var why: String)

    /** vpn-report show: an ordinary day, with one unstable device. */
    fun report(name: String, now: Instant = Instant.now()): List<String> {
        val s = server(name) ?: return emptyList()
        val t = now.epochSecond
        val from = t - 86_400
        val out = mutableListOf("REPORT\t$t\t$from\t${t - 5 * 86_400}\t${t - 20}")
        for ((i, d) in s.devices.withIndex()) {
            val v = d.vpn.lowercase()
            val net = d.ip.split(".").filter { it.isNotEmpty() }.dropLast(1).joinToString(".") + ".0"
            // (start, end, why it ended) in minutes from the start of the day shown
            var segs: List<Seg>
            var verdict = "good"
            var issues = listOf<String>()
            var networks = 1
            fun seg(vararg x: Pair<Pair<Int, Int>, String>) = x.map { Seg(it.first.first, it.first.second, it.second) }
            when {
                paused(s, d) -> { segs = seg((0 to 412) to "left"); verdict = "paused"; issues = listOf("info\tpaused\tmonthly") }
                d.presence == 0 -> { segs = emptyList(); verdict = "unused" }
                d.presence == 6 && d.vpn == "OpenVPN" && s.name == "Tokyo" -> {
                    segs = seg((0 to 203) to "timeout", (207 to 391) to "timeout", (394 to 640) to "server", (641 to 702) to "timeout",
                        (754 to 931) to "reset", (936 to 1_120) to "timeout", (1_123 to 1_440) to "open")
                    verdict = "unstable"; networks = 3
                    issues = listOf("warn\tinterrupted\t4", "warn\ttimeouts\t4", "info\tserver\t1")
                    if (d.name == placesDevice) issues = issues + "warn\tplaces\t3"
                }
                d.presence == 6 && d.vpn == "WireGuard" -> {
                    segs = if (i % 2 == 0) seg((0 to 1_440) to "open") else seg((0 to 488) to "quiet", (521 to 1_440) to "open")
                    networks = 2 - i % 2
                }
                d.presence == 6 -> { segs = seg((0 to 640) to "server", (641 to 1_440) to "open"); issues = listOf("info\tserver\t1") }
                else -> {
                    segs = seg((0 to 95) to "quiet", (610 to 702) to "quiet", (1_090 to 1_440) to (if (online(d, t.toDouble())) "open" else "quiet"))
                    if (segs[2].why == "quiet") segs[2].to = 1_434
                }
            }
            val onlineSecs = segs.fold(0) { a, g -> a + (g.to - g.from) * 60 }
            val gaps = segs.zip(segs.drop(1)).map { (a, b) -> (b.from - a.to) * 60 }
            val drops = segs.filter { it.why != "open" }
            out.add("DEV\t${d.name}\t$verdict\t$onlineSecs\t${maxOf(0, segs.size - 1)}\t${drops.size}\t${gaps.count { it <= 600 }}\t${gaps.maxOrNull() ?: 0}\t${if (segs.isEmpty()) 0 else networks}\t${if (segs.lastOrNull()?.why == "open") 1 else 0}")
            for (g in segs) out.add("SEG\t${d.name}\t$v\t${from + g.from * 60}\t${from + g.to * 60}\t${g.why}\t$net")
            for ((r, n) in drops.groupBy { it.why }.map { (k, x) -> Pair(k, x.size) }
                .sortedWith(compareByDescending<Pair<String, Int>> { it.second }.thenBy { it.first })) out.add("REASON\t${d.name}\t$r\t$n")
            for (x in issues) out.add("ISSUE\t${d.name}\t$x")
        }
        out += listOf("ISSUE\t-\tinfo\tstrangers\t214", "SVC\topenvpn\t1\t0\t41\tactive", "SVC\twireguard\t0\t0\t0\tactive")
        if (s.name == "Tokyo") out += listOf("SVC\treality\t0\t0\t0\tactive", "SVC\thysteria2\t0\t0\t0\tactive")
        out += listOf("EV\t${from + 640 * 60}\tsvc\topenvpn\tstop", "EV\t${from + 640 * 60 + 41}\tsvc\topenvpn\tstart")
        for (p in s.paused) out.add("EV\t${from + 412 * 60}\tpause\t${p.name}\t${p.reason}")
        return out + "END"
    }
    private fun paused(s: Server, d: Device): Boolean = s.paused.any { it.name == d.name }

    /** vpn-update's answers. */
    fun upkeep(): List<String> =
        listOf("REBOOT\t0", "SECURITY\t2", "UPTIME\t${9 * 86_400}", "TOOLS\t${ServerTools.version}", "UPDATE\txray\tXray (Reality)\t26.10.2\t26.11.9\t1", "UPDATE\tsing-box\tsing-box (Hysteria2)\t1.14.6\t1.14.6\t0")

    /** vpn-report networks: one network that cuts WireGuard. */
    fun networks(now: Instant = Instant.now()): List<String> {
        val t = now.epochSecond
        return listOf("HERE\t203.0.113.0", "NET\t203.0.113.0\twireguard\t5\t4\t900\t${t - 600}\tcuts", "NET\t203.0.113.0\topenvpn\t3\t0\t14000\t${t - 4000}\tworks",
            "NET\t203.0.113.0\treality\t9\t0\t21000\t${t - 1200}\tworks",
            "NET\t198.51.100.0\twireguard\t12\t0\t86000\t${t - 90000}\tworks", "END")
    }

    /** The site the demo servers' Reality starts out on. */
    const val coverSite = "www.microsoft.com"

    /** vpn-reality sites: a few that do well and a few that don't, [current] among them. */
    fun coverSites(current: String): List<String> {
        val all = listOf(
            "www.asus.com" to 14, "www.microsoft.com" to 21, "www.samsung.com" to 38, "www.amazon.com" to 55, "www.nvidia.com" to 71,
        ).sortedBy { it.second }
        val bad = listOf("www.lovelive-anime.jp" to "tls13", "www.oracle.com" to "h2", "www.yahoo.co.jp" to "noanswer")
        return listOf("CURRENT\t$current") + all.map { "SITE\t${it.first}\tok\t${it.second}\t-" } +
            (if (all.none { it.first == current }) listOf("SITE\t$current\tok\t30\t-") else emptyList()) +
            bad.map { "SITE\t${it.first}\tno\t${if (it.second == "noanswer") "-" else "40"}\t${it.second}" }
    }

    /** vpn-sub invite's answer. */
    fun setupLink(device: String, server: String): String =
        "https://${server(server)?.ip ?: "198.51.100.1"}:8446/p/" +
            (device + "-setup-demo-demo-demo-demo-demo-demo-demo-demo-demo").filter { it.isLetterOrDigit() || it == '-' }.take(43)

    /**
     * What vpn-addon strong status says: these devices use the stronger disguise. The first of the sample's own is there
     * with it, every other one waits for its new profile.
     */
    fun disguise(server: String, stronger: List<String>, at: Instant = Instant.now()): List<String> {
        val now = at.epochSecond
        val all = server(server)?.devices.orEmpty()
        val first = all.firstOrNull()?.name
        return listOf("STRONG\t${if (stronger.isEmpty()) "off" else "51831"}") + all.map { d ->
            val old = if (d.presence > 0) now - (if (d.presence > 4) 20 else 26 * 3600) else 0
            val on = d.name in stronger
            "DEVICE\t${d.name}\t${if (on) "stronger" else "standard"}\t$old\t${if (on && d.name == first) now - 30 else 0}\t" +
                "${if (on) now - (if ("tv" in d.name) 200_000 else 3600) else 0}"
        }
    }

    /** What vpn-sub sites says for a choice ("but cn bank.example.com"); without one, the sample's own. */
    fun sites(choice: String): List<String> {
        var w = choice.split(" ").filter { it.isNotEmpty() }
        if (w.isEmpty() || w == listOf("server")) w = listOf("but", "cn", "bank.example.com", "work.example.com")
        val groups = listOf("cn", "streaming", "ai", "social")
        return listOf("SITES\t${w[0]}\tdevice") + w.drop(1).map { "SITE\t" + (if (it in groups) "@" else "") + it } + listOf(
            "SITEGROUP\tcn\tcn baidu.com bilibili.com jd.com qq.com taobao.com weibo.com zhihu.com",
            "SITEGROUP\tstreaming\tnetflix.com youtube.com disneyplus.com spotify.com twitch.tv",
            "SITEGROUP\tai\tchatgpt.com openai.com claude.ai gemini.google.com perplexity.ai",
            "SITEGROUP\tsocial\tinstagram.com x.com facebook.com whatsapp.com reddit.com tiktok.com",
        )
    }

    fun pocketIDName(server: String): String = server.lowercase() + ".example.org"

    /** vpn-addon info's answers for the services with a panel. Pocket ID's admin has no passkey yet. */
    fun serviceInfo(id: String, server: String): List<String> = when (id) {
        "adguard" -> listOf("PANEL=http://10.7.0.1", "USER=admin", "PASSWORD=demo-password", "NOTE=Open the panel while connected to this server's VPN.")
        "pocketid" -> {
            val name = pocketIDName(server)
            listOf("PANEL=https://$name:8449", "SIGNIN=https://$name:8449/lc/demoSignInLink",
                "NOTE=Open the sign-in link and add a passkey within 10 minutes. It signs you in as admin, works once, and stops working after an hour; until there is a passkey, a new one is made each time this is shown.")
        }
        else -> emptyList()
    }

    /** vpn-sub's answers: subscriptions are on, and every device has an address. */
    fun subscription(what: String, device: String, server: String): List<String> {
        val ip = server(server)?.ip ?: "198.51.100.1"
        if (what == "status") return listOf("SUB\ton\t8446\t$ip\t${Instant.now().epochSecond + 5 * 86400}")
        val mark = (device + "-" + what + "-demo-demo-demo-demo-demo-demo-demo-demo-demo").filter { it.isLetterOrDigit() || it == '-' }
        return listOf("https://$ip:8446/s/" + mark.take(43))
    }

    /** vpn-usage history: seven months, with a rhythm (weekends are busier), of all devices or only some. */
    fun history(name: String, only: List<String> = emptyList(), now: Instant = Instant.now()): List<String> {
        val s = server(name) ?: return emptyList()
        val usage = usage(name).mapNotNull { l ->
            val f = l.split("\t")
            if (f[0] == "USAGE" && f.size > 3) Triple(f[1], f[2].toLongOrNull() ?: 0L, f[3].toLongOrNull() ?: 0L) else null
        }
        val todayName = ServerDay.string(now)
        val today = DayNumber.of(todayName) ?: return emptyList()
        val out = mutableListOf("HISTORYAT\t${now.epochSecond}\t$todayName")
        val months = java.util.TreeMap<String, java.util.TreeMap<String, Pair<Long, Long>>>()
        // how busy a day was for the i-th device
        fun busy(n: Int, i: Int): Double {
            var h = (n * 31L + i * 7919L) * 6364136223846793005L
            h = h xor (h ushr 29)
            val chance = java.lang.Long.remainderUnsigned(h, 1000L).toDouble() / 1000
            val weekend = when (DayNumber.weekday(n)) { 5 -> 1.9; 6 -> 1.6; 4 -> 1.2; else -> 0.8 }
            return if (chance < 0.06) 0.0 else weekend * (0.55 + 0.45 * (n - today + 205).toDouble() / 205) * (0.5 + chance)
        }
        // (so that this month's days come to what usage() says of it)
        val first = today - (todayName.takeLast(2).toIntOrNull() ?: 1) + 1
        val sums = s.devices.indices.map { i -> (first until today).sumOf { busy(it, i) } }
        for (n in (today - 205)..today) {
            var down = 0L
            var up = 0L
            for ((i, d) in s.devices.withIndex()) {
                if (only.isNotEmpty() && d.name !in only) continue
                val a: Long
                val b: Long
                if (n == today) {
                    val u = usage.firstOrNull { it.first == d.name }
                    a = u?.second ?: 0L; b = u?.third ?: 0L
                } else {
                    val mb = d.monthMB / (if (sums[i] > 0) sums[i] else 22.0) * busy(n, i)
                    a = (mb * 0.9 * 1_048_576).toLong(); b = (mb * 0.1 * 1_048_576).toLong()
                }
                down += a; up += b
                val m = DayNumber.string(n).take(7)
                val by = months.getOrPut(m) { java.util.TreeMap() }
                val was = by[d.name] ?: (0L to 0L)
                by[d.name] = (was.first + a) to (was.second + b)
            }
            out.add("DAY\t${DayNumber.string(n)}\t$down\t$up")
        }
        for ((m, by) in months) for ((n, v) in by) out.add("MONTH\t$m\t$n\t${v.first}\t${v.second}")
        return out
    }

    /** vpn-export-profiles --list */
    fun deviceList(name: String): List<String> {
        val s = server(name) ?: return emptyList()
        return s.devices.map { "DEVICE\t${it.name}\t1\t1\t0" }
    }

    /** A demo profile file and what's in it. */
    data class ProfileText(val file: String, val text: String)

    /** Fake profile files for a device (no real keys); also one added in the demo (vpn-sync --add). */
    fun profiles(device: String, server: String): List<ProfileText> {
        val s = server(server) ?: return emptyList()
        val i = s.devices.indexOfFirst { it.name == device }.let { if (it < 0) s.devices.size else it }
        fun key(seed: String): String {
            var h = 1469598103934665603uL
            for (b in (seed + device + server).toByteArray(Charsets.UTF_8)) h = (h xor (b.toULong() and 0xFFuL)) * 1099511628211uL
            val bytes = ByteArray(32)
            for (n in 0 until 32) {
                h = h * 6364136223846793005uL + 1442695040888963407uL
                bytes[n] = ((h shr 33) and 0xFFuL).toByte()
            }
            return Base64.getEncoder().encodeToString(bytes)
        }
        return listOf(
            ProfileText("$device.conf", """
                [Interface]
                Address = 10.7.0.${i + 2}/24, fddd:2c4:2c4:2c4::${i + 2}/64
                DNS = 1.1.1.1, 1.0.0.1
                PrivateKey = ${key("wg-priv")}

                [Peer]
                PublicKey = ${key("wg-server")}
                PresharedKey = ${key("wg-psk")}
                AllowedIPs = 0.0.0.0/0, ::/0
                Endpoint = ${s.ip}:443
                PersistentKeepalive = 25

                """.trimIndent()),
            ProfileText("$device.ovpn", """
                client
                dev tun
                proto tcp
                remote ${s.ip} 443
                resolv-retry infinite
                nobind
                persist-key
                persist-tun
                remote-cert-tls server
                auth SHA512
                ignore-unknown-option block-outside-dns
                verb 3

                """.trimIndent() + listOf("ca" to "CERTIFICATE", "cert" to "CERTIFICATE", "key" to "PRIVATE KEY").joinToString("") { (tag, label) ->
                    // (the shape of the server's, so that the app takes it; the bytes say only that they are the sample's)
                    val text = Base64.getEncoder().encodeToString("VPN Sync sample, not a real one: $tag of $device on $server.".padEnd(240, '.').toByteArray(Charsets.UTF_8))
                    "<$tag>\n-----BEGIN $label-----\n${text.chunked(64).joinToString("\n")}\n-----END $label-----\n</$tag>\n"
                } + "<tls-crypt>\n-----BEGIN OpenVPN Static key V1-----\n" + (0 until 16).joinToString("") { "%02x".format(it).repeat(16) + "\n" } +
                    "-----END OpenVPN Static key V1-----\n</tls-crypt>\n"),
        )
    }
}
