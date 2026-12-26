package local.vpnsync.store

import kotlin.test.Test
import kotlin.test.assertFailsWith
import kotlin.test.assertTrue
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.test.TestScope
import kotlinx.coroutines.test.advanceTimeBy
import kotlinx.coroutines.test.runCurrent
import local.vpnsync.cloud.Stub
import local.vpnsync.model.SETUP_PROBE_SCRIPT
import local.vpnsync.model.SSHError
import local.vpnsync.model.ServerPort
import local.vpnsync.model.SetupChoices
import local.vpnsync.model.SetupCommand
import local.vpnsync.model.SetupProbe
import local.vpnsync.model.StoreError
import local.vpnsync.model.check

/** Set Up This Server over the fake connection: the probe, the upload, the installer's output, the ports and the firewall. */
@OptIn(kotlinx.coroutines.ExperimentalCoroutinesApi::class)
class StoreSetupTest : StoreTest() {
    private val bundle = "the bundle's bytes".toByteArray()
    private val probeText = "OS=Debian GNU/Linux 12 (bookworm)\nOPENVPN=none\nWIREGUARD=none\nREALITY=none\nTOOLS=none\nPKG=apt\nPUBLIC_IP=203.0.113.9\n"
    private val status = "SNAPSHOT\t1\nPORT\topenvpn\tudp\t1194\nPORT\twireguard\tudp\t443\nPORT\treality\ttcp\t443\nPORT\tssh\ttcp\t22\nEND\n"

    private fun withBundle(body: suspend TestScope.() -> Unit) = storeTest {
        val was = ServerToolsBundle.load
        ServerToolsBundle.load = { bundle }
        try { body() } finally { ServerToolsBundle.load = was }
    }

    /** What the live view asks for, which starts again when a setup is done. */
    private fun live(command: String) = command.endsWith("--watch 3") || command.endsWith("--list")

    private suspend fun TestScope.tokyo(user: String = "ubuntu"): Store {
        val s = store()
        s.importExported(listOf(exported("Tokyo", user = user)))
        s.live["Tokyo"]!!.stop()
        return s
    }

    @Test fun theProbeIsTheCommandsOverTheAppsOwnSSH() = withBundle {
        val s = tokyo()
        connector.answers["bash -s"] = ok(probeText)
        val p = s.probeServer("Tokyo")
        check("what it found", p, SetupProbe.parse(probeText)!!)
        val c = connector.opened[0]
        check("sudo first, then the script as root", c.runs, listOf("sudo -n true", "sudo -n bash -s"))
        check("the fixed script is what is sent", c.inputs["sudo -n bash -s"]!!.decodeToString(), SETUP_PROBE_SCRIPT)
    }

    @Test fun theProbeSaysWhyItFailed() = withBundle {
        val s = tokyo()
        connector.answers["true"] = ok("", 1, "sudo: a password is required\n")
        check("a login that needs a password for sudo", assertFailsWith<StoreError.Failed> { s.probeServer("Tokyo") }.message,
            "The SSH user can't run sudo without a password. Use root or a user with passwordless sudo.")
        connector.answers.clear()
        connector.answers["bash -s"] = ok("", 1, "bash: line 1: curl: command not found\nbash: boom\n")
        check("the script failed", assertFailsWith<StoreError.Failed> { s.probeServer("Tokyo") }.message, "Couldn't reach Tokyo: bash: line 1: curl: command not found bash: boom")
        connector.answers["bash -s"] = ok("some other text")
        check("not its answer", assertFailsWith<StoreError.Failed> { s.probeServer("Tokyo") }.message, "Couldn't reach Tokyo: some other text")
        s.disconnect("Tokyo")
        connector.refuse = { SSHError.Timeout }
        check("a server that doesn't answer", assertFailsWith<StoreError.Failed> { s.probeServer("Tokyo") }.message, "Couldn't reach Tokyo: The server didn't answer in time.")
        check("never in the demo", assertFailsWith<StoreError.Failed> { store(demo = true).probeServer("Tokyo") }.message, "Not available with the made-up demo servers.")
    }

    /**
     * The server's side of a run, as the start script and the follower make it: the start says STARTED with the run's
     * name, and each follow is a stream of its own. [lines] are what the installer printed so far: each follow gets those
     * from where it asks, then [end] ("=RC 0") when it's set.
     */
    private inner class Server {
        var id: String? = null
        val scripts = mutableListOf<String>()
        var startAnswer: (String) -> local.vpnsync.model.CommandResult = { ok("STARTED $it\n") }
        val follows = mutableListOf<Pair<String, Channel<String>>>()
        val lines = mutableListOf<String>()
        var end: String? = "=RC 0"

        init {
            connector.respond = { cmd, stdin ->
                val text = stdin?.decodeToString()
                if (cmd.endsWith("bash -s") && text != null && "STARTED" in text) {
                    scripts += text
                    id = Regex("echo \"STARTED ([0-9a-f]{16})\"").find(text)!!.groupValues[1]
                    startAnswer(id!!)
                } else null
            }
            connector.linesFor = { _, cmd ->
                if ("/follow " in cmd) Channel<String>(Channel.UNLIMITED).also { ch ->
                    follows += cmd to ch
                    val from = cmd.substringAfterLast(' ').toInt()
                    lines.drop(from).forEach { ch.trySend("|$it") }
                    end?.let { ch.trySend(it); ch.close() }
                } else null
            }
        }

        fun follow(): Channel<String> = follows.last().second
        fun install(): String = Regex("bash \"\\$\\{?d\\}?/bundle/install.sh\"([^<]*)<").find(scripts.last())!!.groupValues[1].trim()
    }

    private fun follow(id: String, from: Int, sudo: String = "sudo -n ") = "${sudo}bash /var/lib/vpn-sync-setup/$id/follow $from"
    private fun upload(id: String) = "mkdir -m 700 /tmp/vpn-sync-bundle-$id && tar xzf - -C /tmp/vpn-sync-bundle-$id"

    @Test fun anInstallStartsOnTheServerByItselfAndIsFollowed() = withBundle {
        val s = tokyo()
        connector.answers["vpn-status"] = ok(status)
        val srv = Server()
        srv.lines += listOf("==> Installing helper packages (expect, qrencode, python3, vnstat)", "==> Installing OpenVPN (udp 1194) with Nyr's openvpn-install", "SETUP_OK")
        val c = s.connection("Tokyo") as FakeConnection
        val p = SetupProbe.parse(probeText)!!
        val choices = SetupChoices.defaults(p)
        val lines = mutableListOf<String>()
        val out = s.setUpServer("Tokyo", choices.arguments(p), "client") { lines += it }
        val id = srv.id!!
        runCurrent()
        check("sudo, the upload as the user, the start as root, the follower, its folder taken away, the ports", c.runs.filter { !live(it) },
            listOf("sudo -n true", upload(id), "sudo -n bash -s", follow(id, 0), "sudo -n rm -rf /var/lib/vpn-sync-setup/$id", "sudo -n /usr/local/sbin/vpn-status"))
        check("then the live view reads the server again", c.runs.filter { live(it) }, listOf("sudo -n /usr/local/sbin/vpn-status --watch 3", "sudo -n /usr/local/sbin/vpn-export-profiles --list"))
        check("the bundle went in on stdin", c.inputs[upload(id)]!!.decodeToString(), "the bundle's bytes")
        check("the installer's arguments", srv.install(), "--dns 3 --client client --openvpn-proto udp --openvpn-port 1194 --wireguard-port 443 --reality --reality-port 443")
        val script = srv.scripts.last()
        check("in a session of its own, or with nohup where there's no setsid", listOf("setsid bash", "nohup bash").all { it in script }, true)
        check("its output and exit code in root's folder, not over this connection", listOf("""</dev/null >>"${'$'}d/log" 2>&1""", """echo "${'$'}rc" >"${'$'}d/rc.new"""", "base=/var/lib/vpn-sync-setup", "chmod 700").all { it in script }, true)
        check("the output as it came", lines, listOf("Installing on Tokyo", "Uploading the tools", "Running the installer (a fresh OpenVPN install takes a few minutes)",
            "==> Installing helper packages (expect, qrencode, python3, vnstat)", "==> Installing OpenVPN (udp 1194) with Nyr's openvpn-install", "SETUP_OK", "The install finished"))
        check("the VPN ports, not SSH's", out.ports, listOf(ServerPort("openvpn", "udp", 1194), ServerPort("wireguard", "udp", 443), ServerPort("reality", "tcp", 443)))
        check("a server on no cloud: which ports to open", out.notes, listOf("Open these ports in the server's firewall, if it has one: UDP 1194, UDP 443, TCP 443."))
        check("nothing is kept once it's over", platform.prefs.string("setup.Tokyo"), null)
        check("the run says how it went", s.setups["Tokyo"]?.phase, SetupRun.Phase.Finished)
    }

    @Test fun updatingTheToolsRunsTheSameInstallerWithoutTheVPNs() = withBundle {
        val s = tokyo(user = "root")
        connector.answers["vpn-status"] = ok(status)
        val srv = Server()
        val c = s.connection("Tokyo") as FakeConnection
        s.setUpServer("Tokyo", SetupCommand.toolsOnly) { }
        runCurrent()
        val id = srv.id!!
        check("as root, without sudo", c.runs.filter { !live(it) }, listOf("true", upload(id), "bash -s", follow(id, 0, sudo = ""), "rm -rf /var/lib/vpn-sync-setup/$id", "/usr/local/sbin/vpn-status"))
        check("no VPN, no device, no DNS", srv.install(), "--no-openvpn --no-wireguard")
        check("no first device", s.setups["Tokyo"]?.client, null)
    }

    @Test fun anArgumentThatIsntAPlainWordNeverReachesTheServer() = withBundle {
        val s = tokyo()
        assertFailsWith<IllegalArgumentException> { s.setUpServer("Tokyo", listOf("--client", "x; rm -rf /")) { } }
        check("nothing was run", connector.opened.flatMap { it.runs }, emptyList<String>())
        check("and no run is kept", s.setups["Tokyo"], null)
    }

    @Test fun aFailedInstallSaysWhatTheServerSaid() = withBundle {
        val s = tokyo()
        val srv = Server()
        srv.lines += "!! OpenVPN installer failed; see /root/vpn-setup/openvpn-install.log"
        srv.end = "=RC 1"
        val lines = mutableListOf<String>()
        check("it stops there, with its last line", assertFailsWith<StoreError.Failed> { s.setUpServer("Tokyo", SetupCommand.toolsOnly) { lines += it } }.message,
            "The install failed on Tokyo. !! OpenVPN installer failed; see /root/vpn-setup/openvpn-install.log")
        check("with what it printed", lines.last(), "!! OpenVPN installer failed; see /root/vpn-setup/openvpn-install.log")
        val c = connector.opened[0]
        check("the ports aren't read", c.runs.none { it.contains("vpn-status") }, true)
        check("its folder is taken away", c.runs.last(), "sudo -n rm -rf /var/lib/vpn-sync-setup/${srv.id}")
        // a login with no sudo
        connector.answers["true"] = ok("", 1, "sudo: a password is required\n")
        check("no sudo", assertFailsWith<StoreError.Failed> { s.setUpServer("Tokyo", SetupCommand.toolsOnly) { } }.message,
            "The SSH user can't run sudo without a password. Use root or a user with passwordless sudo.")
        connector.answers.clear()
        connector.answers["tar xzf"] = ok("", 2, "tar: This does not look like a tar archive\n")
        check("an upload that fails", assertFailsWith<StoreError.Failed> { s.setUpServer("Tokyo", SetupCommand.toolsOnly) { } }.message, "The upload failed. tar: This does not look like a tar archive")
        check("nothing is kept", platform.prefs.string("setup.Tokyo"), null)
    }

    @Test fun aConnectionLostInTheMiddleIsMadeAgainAndFollowedOnFromWhereItWas() = withBundle {
        val s = tokyo()
        connector.answers["vpn-status"] = ok(status)
        val srv = Server()
        srv.end = null
        srv.lines += listOf("==> one", "==> two")
        val r = s.startSetUp("Tokyo", SetupCommand.toolsOnly)
        runCurrent()
        check("followed from the start", srv.follows.map { it.first }, listOf(follow(srv.id!!, 0)))
        check("kept until its end is known", platform.prefs.string("setup.Tokyo")?.contains(srv.id!!), true)
        // the connection goes: the installer goes on on the server
        (s.connection("Tokyo") as FakeConnection).drop()
        runCurrent()
        check("connecting again", r.phase, SetupRun.Phase.Reconnecting)
        srv.lines += "==> three"
        srv.end = "=RC 0"
        advanceTimeBy(6_000); runCurrent()
        check("on a new connection, from the third line", srv.follows.map { it.first }.last(), follow(srv.id!!, 2))
        check("done", r.phase, SetupRun.Phase.Finished)
        check("every line once", r.output.filter { it.startsWith("==>") }, listOf("==> one", "==> two", "==> three"))
        check("two connections", connector.opened.size, 2)
        check("nothing kept any more", platform.prefs.string("setup.Tokyo"), null)
        check("the end said in a toast, no sheet showed it", s.toast, "Tokyo is ready.")
    }

    @Test fun inTheBackgroundItWaitsAndFollowsOnWhenTheAppIsBack() = withBundle {
        platform.prefs.setBool("checkNewVersions", false)
        val s = tokyo()
        connector.answers["vpn-status"] = ok(status)
        val srv = Server()
        srv.end = null
        srv.lines += "==> one"
        val r = s.startSetUp("Tokyo", SetupCommand.toolsOnly)
        runCurrent()
        s.wentToBackground()
        advanceTimeBy(120_000); runCurrent()
        check("no connection while it's away", srv.follows.size to connector.opened.size, 1 to 1)
        check("still going", r.active, true)
        srv.end = "=RC 0"
        s.becameActive()
        advanceTimeBy(6_000); runCurrent()
        check("followed on from where it was", srv.follows.last().first, follow(srv.id!!, 1))
        check("done", r.phase, SetupRun.Phase.Finished)
        s.live["Tokyo"]!!.stop()
    }

    /** Left while the tools are uploaded: the installer is started all the same, and followed once the app is back. */
    @Test fun leftDuringTheUploadItIsStartedAllTheSame() = withBundle {
        platform.prefs.setBool("checkNewVersions", false)
        val s = tokyo()
        s.lockEnabled = true
        connector.takes = { if ("tar xzf" in it) 20_000L else 0L }
        connector.answers["vpn-status"] = ok(status)
        val srv = Server()
        val r = s.startSetUp("Tokyo", SetupCommand.toolsOnly)
        advanceTimeBy(5_000); runCurrent()
        s.wentToBackground()
        check("locked", s.locked, true)
        advanceTimeBy(60_000); runCurrent()
        check("started, not followed yet", srv.scripts.size to srv.follows.size, 1 to 0)
        check("nothing open", connector.opened.all { it.closed }, true)
        s.becameActive(); advanceTimeBy(2_000); runCurrent()
        check("followed, and done", r.phase, SetupRun.Phase.Finished)
        s.live["Tokyo"]!!.stop()
    }

    /** Left between the installer's end and the ports: they are read and said, and no live view starts behind the lock. */
    @Test fun leftAtItsEndThePortsAreStillRead() = withBundle {
        val s = tokyo()
        s.lockEnabled = true
        connector.takes = { if (it.endsWith("vpn-status")) 10_000L else 0L }
        connector.answers["vpn-status"] = ok(status)
        Server()
        val r = s.startSetUp("Tokyo", SetupCommand.toolsOnly)
        advanceTimeBy(5_000); runCurrent()
        s.wentToBackground()
        advanceTimeBy(60_000); runCurrent()
        check("the ports", r.outcome?.ports?.size, 3)
        check("nothing open", connector.opened.all { it.closed }, true)
    }

    @Test fun aServerThatCantBeReachedAnyMoreWhenItIsStarted() = withBundle {
        val s = tokyo()
        Server()
        connector.before = { if ("tar xzf" in it) { connector.opened.forEach { c -> c.closed = true }; connector.refuse = { SSHError.Timeout } } }
        check("nothing was installed, and it says so", assertFailsWith<StoreError.Failed> { s.setUpServer("Tokyo", SetupCommand.toolsOnly) { } }.message,
            "The connection to Tokyo was lost before the installer started. Nothing was installed: Check Again.")
        check("nothing kept", platform.prefs.string("setup.Tokyo"), null)
    }

    @Test fun anInstallerThatLeftNoExitCodeIsSaidAsSuch() = withBundle {
        val s = tokyo()
        val srv = Server()
        srv.lines += "==> Installing OpenVPN (udp 1194) with Nyr's openvpn-install"
        srv.end = "=GONE"
        check("what is known", assertFailsWith<StoreError.Failed> { s.setUpServer("Tokyo", SetupCommand.toolsOnly) { } }.message,
            "The installer on Tokyo stopped before it finished and left no exit code: the server may have restarted, or the installer was ended. A VPN it was installing may be only half set up. Check Again, then run Set Up again: it keeps what is already there.")
        check("the ports aren't read", connector.opened.flatMap { it.runs }.none { it.contains("vpn-status") }, true)
        check("its folder is taken away", connector.opened.flatMap { it.runs }.last(), "sudo -n rm -rf /var/lib/vpn-sync-setup/${srv.id}")
        check("and it's not kept", platform.prefs.string("setup.Tokyo"), null)
    }

    @Test fun aSecondStartIsRefusedOrIsTheSameRun() = withBundle {
        val s = tokyo()
        val srv = Server()
        srv.end = null
        val a = s.startSetUp("Tokyo", SetupCommand.toolsOnly)
        val b = s.startSetUp("Tokyo", listOf("--dns", "2"))
        check("this app starts no second one", a === b, true)
        runCurrent()
        check("one upload", connector.opened.flatMap { it.runs }.count { "tar xzf" in it }, 1)
        srv.follow().trySend("=RC 0"); srv.follow().close()
        runCurrent()
        // another device's run is going: the server says so and nothing starts
        srv.startAnswer = { ok("BUSY 0123456789abcdef\n") }
        check("refused", assertFailsWith<StoreError.Failed> { s.setUpServer("Tokyo", SetupCommand.toolsOnly) { } }.message,
            "Tokyo is being set up already, from this device or another. Wait until that has finished, then Check Again.")
        check("not followed", srv.follows.size, 1)
        check("not kept", platform.prefs.string("setup.Tokyo"), null)
        // the command's own install, the same
        srv.startAnswer = { ok("BUSY other\n") }
        assertFailsWith<StoreError.Failed> { s.setUpServer("Tokyo", SetupCommand.toolsOnly) { } }
        val script = srv.scripts.last()
        check("the server looks for both kinds", listOf("/tmp/vpn-sync-bundle/install.sh", "\"bash ${'$'}base/\"*\"/run\")").all { it in script }, true)
        check("and for a run that has only just started", script.contains("-lt 60"), true)
    }

    @Test fun aStartWhoseAnswerWasLostIsFollowedAllTheSame() = withBundle {
        val s = tokyo()
        val srv = Server()
        // it never got there: the server has no such run
        connector.before = { if (it == "sudo -n bash -s") throw SSHError.Closed }
        srv.end = null
        connector.linesFor = { _, cmd -> if ("/follow " in cmd) Channel<String>(1).also { it.close(SSHError.Command(127, "bash: /var/lib/vpn-sync-setup/x/follow: No such file or directory")) } else null }
        val r = s.startSetUp("Tokyo", SetupCommand.toolsOnly)
        advanceTimeBy(30_000); runCurrent()
        check("said", r.error, "This setup can't be found on Tokyo any more. Check Again to see what the server has.")
        check("not kept", platform.prefs.string("setup.Tokyo"), null)
    }

    @Test fun anUploadCutOffSaysNothingWasInstalled() = withBundle {
        val s = tokyo()
        Server()
        connector.before = { if ("tar xzf" in it) throw SSHError.Closed }
        check("said", assertFailsWith<StoreError.Failed> { s.setUpServer("Tokyo", SetupCommand.toolsOnly) { } }.message,
            "The connection to Tokyo was lost before the installer started. Nothing was installed: Check Again.")
    }

    @Test fun anAppThatWasEndedFollowsItsSetupAgain() = withBundle {
        val s = tokyo()
        val srv = Server()
        srv.end = null
        srv.lines += "==> one"
        s.startSetUp("Tokyo", SetupCommand.toolsOnly, "phone")
        runCurrent()
        val id = srv.id!!
        // Android ends the app; it's opened again
        s.end(); made.remove(s)
        srv.lines += "==> two"
        srv.end = "=RC 0"
        connector.answers["vpn-status"] = ok(status)
        val again = store()
        again.live["Tokyo"]!!.stop()
        runCurrent()
        val r = again.setups["Tokyo"]!!
        check("the same run, from its start", srv.follows.last().first, follow(id, 0))
        check("it says what it is", r.output.first(), "Following the setup that was started on Tokyo before.")
        check("done", r.phase, SetupRun.Phase.Finished)
        check("with what it was", r.resumed to r.client, true to "phone")
        check("forgotten", platform.prefs.string("setup.Tokyo"), null)
        again.live["Tokyo"]!!.stop()
    }

    @Test fun aServerThatCantBeFollowedForLongIsLeftToItselfAndPickedUpLater() = withBundle {
        val s = tokyo()
        val srv = Server()
        srv.end = null
        val r = s.startSetUp("Tokyo", SetupCommand.toolsOnly)
        runCurrent()
        connector.refuse = { SSHError.Timeout }
        (s.connection("Tokyo") as FakeConnection).drop()
        advanceTimeBy(60 * 60_000); runCurrent()
        check("given up on", r.phase, SetupRun.Phase.Failed)
        check("said", r.error, "Tokyo couldn't be reached for a long while. It goes on on the server by itself: open Set Up again later to see how it ended.")
        check("still kept", platform.prefs.string("setup.Tokyo")?.contains(srv.id!!), true)
        // opened again: followed again
        connector.refuse = { null }
        srv.end = "=RC 0"
        val again = s.resumeSetUp("Tokyo")!!
        connector.answers["vpn-status"] = ok(status)
        advanceTimeBy(1_000); runCurrent()
        check("done", again.phase, SetupRun.Phase.Finished)
        s.live["Tokyo"]!!.stop()
    }

    private val hetzner = "h_SECRET_token_0123456789abcdef"
    private val serverJson = """{"server":{"id":123,"status":"running","included_traffic":1,"outgoing_traffic":1,"ingoing_traffic":1,"public_net":{"ipv4":{"ip":"203.0.113.9","blocked":false},"firewalls":[{"id":8,"status":"applied"}]}}}"""
    private fun fw(vararg rules: String) = """{"firewall":{"id":8,"name":"alone","rules":[${rules.joinToString(",")}],"applied_to":[{"type":"server","server":{"id":123}}]}}"""
    private val ssh = """{"direction":"in","protocol":"tcp","port":"22","source_ips":["0.0.0.0/0","::/0"]}"""
    private val reality = """{"description":"VPN Sync: Reality","direction":"in","protocol":"tcp","port":"443","source_ips":["0.0.0.0/0","::/0"]}"""

    private fun TestScope.onHetzner(firewall: String): Pair<Store, Stub> {
        val stub = Stub(mapOf("GET /servers/123" to listOf(200 to serverJson), "GET /firewalls/8" to listOf(200 to firewall),
            "POST /firewalls/8/actions/set_rules" to listOf(201 to "{}")), hetzner)
        val s = Store(platform = platform, connector = connector, clock = { start.plusMillis(testScheduler.currentTime) },
            io = kotlinx.coroutines.Dispatchers.Main, main = kotlinx.coroutines.Dispatchers.Main, cloudTransport = stub).also { made += it }
        return Pair(s, stub)
    }

    @Test fun portsAreOpenedInTheProvidersFirewallWhereTheTokenIsHeld() = withBundle {
        val (s, stub) = onHetzner(fw(ssh, reality))
        val leaks = Stub.tokenLeaks; val wrong = Stub.wrongAuth
        s.importExported(listOf(exported("Tokyo", provider = "hetzner", providerID = "123")), tokens = mapOf("hetzner" to hetzner))
        s.live["Tokyo"]!!.stop()
        connector.answers["vpn-status"] = ok(status)
        Server()
        val out = s.setUpServer("Tokyo", SetupCommand.toolsOnly) { }
        check("one opened each, the allowed one said so", out.notes, listOf("UDP 1194 is open in the Hetzner firewall.", "UDP 443 is open in the Hetzner firewall.", "TCP 443 is already allowed in the Hetzner firewall."))
        check("two rules went in, one by one", stub.lines.count { it == "POST /firewalls/8/actions/set_rules" }, 2)
        val body = stub.reqs.last { it.method == "POST" }.body!!
        check("with the note that says VPN Sync made it", body.contains("VPN Sync: WireGuard") || body.contains("VPN Sync: OpenVPN"), true)
        check("the token only in the header", listOf(Stub.tokenLeaks - leaks, Stub.wrongAuth - wrong), listOf(0, 0))
    }

    @Test fun aFirewallThatGuardsOthersOrWasNarrowedIsLeftAlone() = withBundle {
        val shared = fw(ssh).replace("""[{"type":"server","server":{"id":123}}]""", """[{"type":"server","server":{"id":123}},{"type":"server","server":{"id":456}}]""")
        val stub = Stub(mapOf("GET /servers/123" to listOf(200 to serverJson), "GET /firewalls/8" to listOf(200 to shared),
            "GET /servers?per_page=50&page=1" to listOf(200 to """{"servers":[{"id":456,"name":"osaka"}],"meta":{"pagination":{"page":1,"per_page":50,"next_page":null}}}""")), hetzner)
        val s = Store(platform = platform, connector = connector, clock = { start }, io = kotlinx.coroutines.Dispatchers.Main,
            main = kotlinx.coroutines.Dispatchers.Main, cloudTransport = stub).also { made += it }
        s.importExported(listOf(exported("Tokyo", provider = "hetzner", providerID = "123")), tokens = mapOf("hetzner" to hetzner))
        s.live["Tokyo"]!!.stop()
        connector.answers["vpn-status"] = ok("PORT\twireguard\tudp\t443\n")
        Server()
        val out = s.setUpServer("Tokyo", SetupCommand.toolsOnly) { }
        check("it says so, and writes nothing", listOf(out.notes, stub.lines.any { it.startsWith("POST") }),
            listOf(listOf("The Hetzner firewall alone also guards osaka. This app leaves it as it is; VPN Sync on the Mac asks first."), false))
    }

    @Test fun aServerOnACloudWithoutItsKeyAsksForThePortsByHand() = withBundle {
        val s = store()
        s.importExported(listOf(exported("Tokyo", provider = "hetzner", providerID = "123"), exported("Oregon", host = "203.0.113.2", region = "us-west-2", instance = "i-1")))
        s.live.values.forEach { it.stop() }
        connector.answers["vpn-status"] = ok(status)
        val ports = listOf(ServerPort("openvpn", "udp", 1194), ServerPort("wireguard", "udp", 443))
        check("Hetzner", s.openSetupPorts("Tokyo", ports), listOf("This device has no Hetzner token for it. Open these ports in the firewall at Hetzner: UDP 1194, UDP 443."))
        check("Lightsail", s.openSetupPorts("Oregon", ports), listOf("This device has no Lightsail key for it. Open these ports on the instance's Networking tab: UDP 1194, UDP 443."))
        check("nothing to open", s.openSetupPorts("Oregon", emptyList()), emptyList<String>())
    }

    @Test fun aServerWithNoToolsShowsItOnItsLiveView() = withBundle {
        val s = tokyo()
        val live = s.live["Tokyo"]!!
        live.start(); runCurrent()
        val c = connector.opened[0]
        check("not known to lack them", live.toolsMissing, false)
        c.stream.close(SSHError.Command(1, "sudo: /usr/local/sbin/vpn-status: command not found"))
        runCurrent()
        check("it says so", live.toolsMissing, true)
        live.stop()
    }
}
