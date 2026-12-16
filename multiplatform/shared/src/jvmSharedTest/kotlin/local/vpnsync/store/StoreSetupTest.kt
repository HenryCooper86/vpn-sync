package local.vpnsync.store

import kotlin.test.Test
import kotlin.test.assertFailsWith
import kotlin.test.assertTrue
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.test.TestScope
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
class StoreSetupTest : StoreTest() {
    private val bundle = "the bundle's bytes".toByteArray()
    private val probeText = "OS=Debian GNU/Linux 12 (bookworm)\nOPENVPN=none\nWIREGUARD=none\nREALITY=none\nTOOLS=none\nPKG=apt\nPUBLIC_IP=203.0.113.9\n"
    private val status = "SNAPSHOT\t1\nPORT\topenvpn\tudp\t1194\nPORT\twireguard\tudp\t443\nPORT\treality\ttcp\t443\nPORT\tssh\ttcp\t22\nEND\n"
    private val unpack = "rm -rf /tmp/vpn-sync-bundle && mkdir -m 700 /tmp/vpn-sync-bundle && tar xzf - -C /tmp/vpn-sync-bundle"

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

    @Test fun anInstallUploadsTheBundleRunsTheInstallerAndReadsThePorts() = withBundle {
        val s = tokyo()
        connector.answers["vpn-status"] = ok(status)
        val c = s.connection("Tokyo") as FakeConnection
        listOf("==> Installing helper packages (expect, qrencode, python3, vnstat)", "==> Installing OpenVPN (udp 1194) with Nyr's openvpn-install", "SETUP_OK").forEach { c.stream.trySend(it) }
        c.stream.close()
        val p = SetupProbe.parse(probeText)!!
        val choices = SetupChoices.defaults(p)
        val lines = mutableListOf<String>()
        val out = s.setUpServer("Tokyo", choices.arguments(p)) { lines += it }
        val install = "sudo -n bash /tmp/vpn-sync-bundle/install.sh --dns 3 --client client --openvpn-proto udp --openvpn-port 1194 --wireguard-port 443 --reality --reality-port 443 2>&1; rc=\$?; rm -rf /tmp/vpn-sync-bundle; exit \$rc"
        runCurrent()
        check("sudo, the upload as the user, the installer, the ports", c.runs.filter { !live(it) }, listOf("sudo -n true", unpack, install, "sudo -n /usr/local/sbin/vpn-status"))
        check("then the live view reads the server again", c.runs.filter { live(it) }, listOf("sudo -n /usr/local/sbin/vpn-status --watch 3", "sudo -n /usr/local/sbin/vpn-export-profiles --list"))
        check("the bundle went in on stdin", c.inputs[unpack]!!.decodeToString(), "the bundle's bytes")
        check("the output as it came", lines, listOf("Installing on Tokyo", "Uploading the tools", "Running the installer (a fresh OpenVPN install takes a few minutes)",
            "==> Installing helper packages (expect, qrencode, python3, vnstat)", "==> Installing OpenVPN (udp 1194) with Nyr's openvpn-install", "SETUP_OK", "The install finished"))
        check("the VPN ports, not SSH's", out.ports, listOf(ServerPort("openvpn", "udp", 1194), ServerPort("wireguard", "udp", 443), ServerPort("reality", "tcp", 443)))
        check("a server on no cloud: which ports to open", out.notes, listOf("Open these ports in the server's firewall, if it has one: UDP 1194, UDP 443, TCP 443."))
    }

    @Test fun updatingTheToolsRunsTheSameInstallerWithoutTheVPNs() = withBundle {
        val s = tokyo(user = "root")
        connector.answers["vpn-status"] = ok(status)
        val c = s.connection("Tokyo") as FakeConnection
        c.stream.close()
        s.setUpServer("Tokyo", SetupCommand.toolsOnly) { }
        runCurrent()
        check("as root, without sudo", c.runs.filter { !live(it) }, listOf("true", unpack, "bash /tmp/vpn-sync-bundle/install.sh --no-openvpn --no-wireguard 2>&1; rc=\$?; rm -rf /tmp/vpn-sync-bundle; exit \$rc", "/usr/local/sbin/vpn-status"))
    }

    @Test fun anArgumentThatIsntAPlainWordNeverReachesTheServer() = withBundle {
        val s = tokyo()
        assertFailsWith<IllegalArgumentException> { s.setUpServer("Tokyo", listOf("--client", "x; rm -rf /")) { } }
        check("nothing was run", connector.opened.flatMap { it.runs }, emptyList<String>())
    }

    @Test fun aFailedInstallSaysWhatTheServerSaid() = withBundle {
        val s = tokyo()
        val c = s.connection("Tokyo") as FakeConnection
        c.stream.trySend("!! OpenVPN installer failed; see /root/vpn-setup/openvpn-install.log")
        c.stream.close(SSHError.Command(1, ""))
        val lines = mutableListOf<String>()
        check("it stops there", assertFailsWith<StoreError.Failed> { s.setUpServer("Tokyo", SetupCommand.toolsOnly) { lines += it } }.message, "The install failed on Tokyo.")
        check("with what it printed", lines.last(), "!! OpenVPN installer failed; see /root/vpn-setup/openvpn-install.log")
        check("the ports aren't read", c.runs.none { it.contains("vpn-status") }, true)
        // a login with no sudo
        connector.answers["true"] = ok("", 1, "sudo: a password is required\n")
        check("no sudo", assertFailsWith<StoreError.Failed> { s.setUpServer("Tokyo", SetupCommand.toolsOnly) { } }.message,
            "The SSH user can't run sudo without a password. Use root or a user with passwordless sudo.")
        connector.answers.clear()
        connector.answers["tar xzf"] = ok("", 2, "tar: This does not look like a tar archive\n")
        check("an upload that fails", assertFailsWith<StoreError.Failed> { s.setUpServer("Tokyo", SetupCommand.toolsOnly) { } }.message, "The upload failed. tar: This does not look like a tar archive")
    }

    @Test fun aDroppedConnectionIsSaidAndCanBeRunAgain() = withBundle {
        val s = tokyo()
        connector.answers["vpn-status"] = ok(status)
        val c = s.connection("Tokyo") as FakeConnection
        c.stream.trySend("==> Installing helper packages")
        c.stream.close(SSHError.Closed)
        check("it may still be at it", assertFailsWith<StoreError.Failed> { s.setUpServer("Tokyo", SetupCommand.toolsOnly) { } }.message,
            "The connection to Tokyo was lost. It may still be setting up: wait a few minutes, then Check Again. Setup keeps what is already there.")
        // the same for a connection that went silent
        val c2 = s.connection("Tokyo") as FakeConnection
        c2.stream.close(SSHError.Timeout)
        assertFailsWith<StoreError.Failed> { s.setUpServer("Tokyo", SetupCommand.toolsOnly) { } }
        // and the next run opens a new one and works
        val c3 = s.connection("Tokyo") as FakeConnection
        assertTrue(c3 !== c2, "a new connection")
        c3.stream.close()
        check("again", s.setUpServer("Tokyo", SetupCommand.toolsOnly) { }.ports.size, 3)
    }

    @Test fun aConnectionThatWentBeforeTheInstallerIsOpenedAgain() = withBundle {
        val s = tokyo()
        connector.answers["vpn-status"] = ok(status)
        // it drops right after the upload: the installer was never sent, so it's sent once more over a new connection
        connector.before = { if (it == unpack) connector.opened[0].closed = true }
        launch { while (connector.opened.size < 2) delay(1); connector.opened[1].stream.close() }
        check("done", s.setUpServer("Tokyo", SetupCommand.toolsOnly) { }.ports.size, 3)
        check("two connections", connector.opened.size, 2)
        check("the installer ran on the second", connector.opened[1].runs.first { it.contains("install.sh") }.startsWith("sudo -n bash /tmp/vpn-sync-bundle/install.sh"), true)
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
        val c = s.connection("Tokyo") as FakeConnection
        c.stream.close()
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
        (s.connection("Tokyo") as FakeConnection).stream.close()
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
