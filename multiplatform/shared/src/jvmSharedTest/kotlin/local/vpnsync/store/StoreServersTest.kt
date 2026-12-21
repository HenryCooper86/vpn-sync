package local.vpnsync.store

import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertFalse
import kotlin.test.assertNotNull
import kotlin.test.assertNull
import kotlin.test.assertTrue
import local.vpnsync.cloud.AWSKey
import local.vpnsync.cloud.CloudProvider
import local.vpnsync.model.SSHError
import local.vpnsync.model.StoreError
import local.vpnsync.model.check
import local.vpnsync.platform.PickedFile
import local.vpnsync.ssh.PortMemory
import local.vpnsync.ssh.SSHKeyError
import local.vpnsync.ssh.ServerBundle

/** Getting servers in and out: a .vpnsync file, the desktop's vpn-sync, a server by hand, an export for another device. */
class StoreServersTest : StoreTest() {
    private val secrets get() = platform.secrets.values
    private val prefs get() = platform.prefs

    @Test fun importTakesServersKeysAndTokens() = storeTest {
        val s = store()
        val n = s.importExported(listOf(exported("Tokyo"), exported("Oregon", host = "203.0.113.2", jump = "Tokyo", privateIP = "172.31.0.20")),
            AWSKey("AKIA1", "secret"), mapOf("hetzner" to "h-token", "vultr" to "", "nowhere" to "x"))
        check("how many", n, 2)
        check("sorted by name", s.servers.map { it.name }, listOf("Oregon", "Tokyo"))
        check("a live view each", s.live.keys.sorted(), listOf("Oregon", "Tokyo"))
        check("the keys are secrets", listOf(secrets["key.Tokyo"], secrets["key.Oregon"]), listOf(TestKeys.clientPEM, TestKeys.clientPEM))
        check("the Lightsail key", s.awsKey, AWSKey("AKIA1", "secret"))
        check("only the tokens this app knows, and no empty one", secrets.keys.filter { it.startsWith("cloud.") }, listOf("cloud.hetzner"))
        check("what's saved has no key in it", prefs.string("servers")!!.contains("PRIVATE KEY"), false)
        check("a new store reads them back", Store(platform = platform, connector = connector).also { it.end() }.servers.map { it.name }, listOf("Oregon", "Tokyo"))
    }

    @Test fun aTencentKeyPairIsSavedWithItsProviderAndAnUnknownWordIsLeftOut() = storeTest {
        val s = store()
        val pair = "VPNSYNCTESTKEYID0000000001:TestSecretKey0000000000000000000001"
        s.importExported(listOf(exported("Singapore", host = "203.0.113.9", provider = "tencent", providerID = "ap-singapore:lhins-abc12345"),
            exported("Odd", host = "203.0.113.10", provider = "linode", providerID = "7")),
            tokens = mapOf("tencent" to pair, "linode" to "t", "alibaba" to "not a key pair", "huawei" to ""))
        check("the pair is a secret under the provider's account, and nothing else is", secrets.filter { it.key.startsWith("cloud.") }, mapOf("cloud.tencent" to pair))
        check("the server's provider is Tencent, the other has none", listOf(s.provider("Singapore"), s.provider("Odd")), listOf(CloudProvider.tencent, null))
        check("this device has it", listOf(s.hasToken(CloudProvider.tencent), s.hasToken(CloudProvider.alibaba), s.canPower("Singapore")), listOf(true, false, true))
        check("what's saved has no secret in it", prefs.keys().mapNotNull { prefs.string(it) }.any { it.contains("TestSecretKey0000000000000000000001") }, false)
        // and it goes out again in an export, for the provider the chosen servers are on
        val pass = ServerBundle.makePassphrase()
        val out = ServerBundle.open(s.exportBundle(listOf("Singapore"), false, true, pass), pass)
        check("exported", listOf(out.tokens, out.servers.map { it.provider }), listOf(mapOf("tencent" to pair), listOf("tencent")))
        check("not for a server on another", ServerBundle.open(s.exportBundle(listOf("Odd"), false, true, pass), pass).tokens, null)
        s.removeToken(CloudProvider.tencent)
        check("the pair is gone", listOf(s.hasToken(CloudProvider.tencent), s.canPower("Singapore")), listOf(false, false))
    }

    @Test fun importRenamesWhatTheMacRenamed() = storeTest {
        val s = store()
        s.importExported(listOf(exported("Tokyo"), exported("Oregon", host = "203.0.113.2", hostKey = TestKeys.otherHostKey)))
        prefs.setString("ports.Tokyo", "[\"wireguard udp 51820\"]")
        prefs.setString("labels.Tokyo", "{\"tv\":\"TV\"}")
        prefs.setString("labels.Tokyo 2", "{\"own\":\"Own\"}")
        s.chosenServer = "Tokyo"
        s.reachLog("Tokyo").file.apply { parentFile.mkdirs(); writeText("1\tWi-Fi\tssh,tcp,22,ok\n") }
        s.importExported(listOf(exported("Tokyo 2")))
        check("the old name is gone", s.servers.map { it.name }, listOf("Oregon", "Tokyo 2"))
        check("and its live view", s.live.keys.sorted(), listOf("Oregon", "Tokyo 2"))
        check("and its key", secrets.containsKey("key.Tokyo"), false)
        check("what's kept moves", prefs.string("ports.Tokyo 2"), "[\"wireguard udp 51820\"]")
        check("unless the new name has its own", prefs.string("labels.Tokyo 2"), "{\"own\":\"Own\"}")
        check("nothing stays under the old name", prefs.keys().filter { it.endsWith(".Tokyo") }, emptyList<String>())
        check("the chosen server follows", s.chosenServer, "Tokyo 2")
        check("the blocking checks follow", s.reachLog("Tokyo 2").file.exists() && !s.reachLog("Tokyo").file.exists(), true)
    }

    @Test fun importRefusesAKeyItCantUseAndSavesNothing() = storeTest {
        val s = store()
        val bad = exported("Bad").copy(key = TestKeys.res("ed25519-passphrase"))
        assertFailsWith<SSHKeyError.Encrypted> { s.importExported(listOf(exported("Tokyo"), bad)) }
        check("no server", s.servers.isEmpty(), true)
        check("no key", secrets.isEmpty(), true)
    }

    @Test fun importPutsBackTheKeysWhenTheSecretStoreRefuses() = storeTest {
        val s = store()
        s.importExported(listOf(exported("Tokyo")))
        secrets["key.Tokyo"] = "the old key"
        val refusing = object : local.vpnsync.platform.Secrets by platform.secrets {
            override fun set(account: String, value: String) {
                if (account == "aws") throw IllegalStateException("the keyring is locked")
                platform.secrets.set(account, value)
            }
        }
        val p2 = object : local.vpnsync.platform.Platform by platform { override val secrets = refusing }
        val s2 = local.vpnsync.store.Store(platform = p2, connector = connector, main = kotlinx.coroutines.Dispatchers.Main, io = kotlinx.coroutines.Dispatchers.Main)
        try {
            val e = assertFailsWith<StoreError.Failed> { s2.importExported(listOf(exported("Tokyo"), exported("New")), AWSKey("A", "B")) }
            check("it says why, without the key", e.message, "Couldn't save the Lightsail key: the keyring is locked")
            check("the old key is back", secrets["key.Tokyo"], "the old key")
            check("a new one is gone", secrets.containsKey("key.New"), false)
        } finally { s2.end() }
    }

    @Test fun aFileWaitsForItsPassphrase() = storeTest {
        val s = store()
        s.startImport(null)
        check("an unreadable file says so", s.toast, "Couldn't read that file.")
        val file = ServerBundle.seal(listOf(exported("Tokyo")), passphrase = "ABCD-EFGH-JKLM-NPQR")
        s.startImport(PickedFile("servers.vpnsync", file))
        assertNotNull(s.pendingImport)
        assertFailsWith<local.vpnsync.ssh.ServerBundleError.WrongPassphrase> { s.openImport("WRONG") }
        check("still waiting after a wrong passphrase", s.pendingImport != null, true)
        check("typed loosely", s.openImport("abcd efgh jklm npqr"), 1)
        check("taken", s.servers.map { it.name }, listOf("Tokyo"))
        check("no longer waiting", s.pendingImport, null)
        check("said", s.toast, "Imported 1 server.")
    }

    @Test fun removeForgetsTheServerItsKeyAndWhatsKept() = storeTest {
        val s = store()
        s.importExported(listOf(exported("Tokyo", provider = "hetzner", providerID = "42")), tokens = mapOf("hetzner" to "t"))
        PortMemory.set(prefs, 8447, "Tokyo", "Wi-Fi")
        prefs.setString("devices.Tokyo", "[\"tv\"]")
        s.remove("Tokyo")
        check("gone", listOf(s.servers.size, s.live.size), listOf(0, 0))
        check("no key, and with the last server no token", secrets.isEmpty(), true)
        check("nothing kept", prefs.keys().filter { it.endsWith(".Tokyo") }, emptyList<String>())
        check("not saved again", s.stored().isEmpty(), true)
    }

    // MARK: by hand

    @Test fun addingByHandNeverSavesAHostKeyNobodyAccepted() = storeTest {
        val s = store()
        val offer = s.addServerByHand(" Home ", "198.51.100.9", 2222, "root", TestKeys.clientPEM)
        check("the host key it shows", offer.fingerprint, local.vpnsync.ssh.HostKey.fingerprint(TestKeys.hostKey))
        check("asked where", connector.hostKeysAsked, listOf(Pair("198.51.100.9", 2222)))
        check("the name without spaces", offer.name, "Home")
        check("nothing saved yet", listOf(s.servers.isEmpty(), secrets.isEmpty(), prefs.string("servers") == null), listOf(true, true, true))
        check("no login yet", connector.dials.isEmpty(), true)
        check("the key isn't in its text", offer.toString().contains("PRIVATE"), false)
    }

    @Test fun addingByHandLogsInWithThePinChecksTheToolsThenSaves() = storeTest {
        val s = store()
        connector.answers["vpn-update status"] = ok("TOOLS\t1.8.0\n")
        val offer = s.addServerByHand("Home", "198.51.100.9", 22, "ubuntu", TestKeys.clientPEM)
        check("said", s.acceptHostKey(offer), "Added Home.")
        check("one login, with the host key pinned", connector.dials.map { "${it.host}:${it.port} ${it.hostKey == TestKeys.hostKey}" }, listOf("198.51.100.9:22 true"))
        check("the tools were asked with sudo", connector.opened[0].runs, listOf("sudo -n /usr/local/sbin/vpn-update status"))
        check("that connection is closed", connector.opened[0].closed, true)
        check("saved with its pin", s.servers.map { "${it.name} ${it.user}@${it.host}:${it.port} ${it.hostKey == TestKeys.hostKey}" }, listOf("Home ubuntu@198.51.100.9:22 true"))
        check("and its key", secrets["key.Home"], TestKeys.clientPEM)
        check("a live view", s.live.containsKey("Home"), true)
        assertFailsWith<StoreError.Failed> { s.addServerByHand("Home", "198.51.100.10", 22, "root", TestKeys.clientPEM) }
    }

    @Test fun addingByHandWithoutTheToolsSavesItAndSaysItNeedsSettingUp() = storeTest {
        val s = store()
        connector.answers["vpn-update"] = ok("", 1, "sudo: /usr/local/sbin/vpn-update: command not found\n")
        val offer = s.addServerByHand("Bare", "198.51.100.9", 22, "ubuntu", TestKeys.clientPEM)
        val added = s.addServer(offer)
        check("what to do next", added, AddedServer("Added Bare. VPN Sync's server tools aren't on it yet: set it up next.", true))
        check("saved, with its key", listOf(s.servers.map { it.name }, secrets["key.Bare"]), listOf(listOf("Bare"), TestKeys.clientPEM))
        s.remove("Bare")
        // (root's shell says it another way)
        connector.answers.clear()
        connector.answers["vpn-update"] = ok("", 127, "bash: /usr/local/sbin/vpn-update: No such file or directory\n")
        check("as root", s.addServer(offer).needsSetUp, true)
        s.remove("Bare")
        connector.answers.clear()
        connector.answers["vpn-update"] = ok("TOOLS\t1.8.0\n")
        check("a server with them isn't sent to set up", s.addServer(offer), AddedServer("Added Bare.", false))
        s.remove("Bare")

        connector.answers.clear()
        connector.answers["vpn-update"] = ok("", 1, "sudo: a password is required\n")
        val e2 = assertFailsWith<StoreError.Failed> { s.acceptHostKey(offer) }
        assertTrue(e2.message!!.startsWith("Bare asks for a password for sudo."))

        connector.answers.clear()
        connector.refuse = { SSHError.HostKeyMismatch }
        assertFailsWith<SSHError.HostKeyMismatch> { s.acceptHostKey(offer) }
        check("still nothing saved", listOf(s.servers.isEmpty(), secrets.isEmpty()), listOf(true, true))
    }

    @Test fun addingByHandChecksWhatWasTyped() = storeTest {
        val s = store()
        suspend fun says(name: String, host: String, port: Int, user: String, key: String = TestKeys.clientPEM): String? =
            try { s.addServerByHand(name, host, port, user, key); null } catch (e: Exception) { e.message }
        check("no name", says(" ", "h", 22, "u"), "Give the server a name.")
        check("no address", says("a", "", 22, "u"), "Type the server's address.")
        check("an address with a space", says("a", "a b", 22, "u"), "Type the server's address.")
        check("a port out of range", says("a", "h", 0, "u"), "The SSH port is a number from 1 to 65535.")
        check("no user", says("a", "h", 22, ""), "Type the user to log in as.")
        check("not a key", says("a", "h", 22, "u", "ssh-ed25519 AAAA"), "This key's format can't be read. Use an OpenSSH, PEM (.pem) or PuTTY (.ppk) key.")
        check("the host key isn't asked for any of these", connector.hostKeysAsked.isEmpty(), true)
    }

    // MARK: export

    @Test fun anExportOpensAgain() = storeTest {
        val s = store()
        s.importExported(listOf(exported("Tokyo", provider = "hetzner", providerID = "42", altPort = 8447), exported("Oregon", host = "203.0.113.2")),
            AWSKey("AKIA1", "secret"), mapOf("hetzner" to "h-token", "vultr" to "v-token"))
        val pass = s.newPassphrase()
        val file = s.exportBundle(listOf("Tokyo"), includeAWS = true, includeTokens = true, passphrase = pass)
        val p = ServerBundle.open(file, pass)
        check("the chosen servers", p.servers.map { it.name }, listOf("Tokyo"))
        check("with their keys", p.servers[0].key, TestKeys.clientPEM)
        check("and what's known about them", listOf(p.servers[0].altPort, p.servers[0].provider, p.servers[0].providerID), listOf(8447, "hetzner", "42"))
        check("the Lightsail key", p.aws, AWSKey("AKIA1", "secret"))
        check("only the tokens of their providers", p.tokens, mapOf("hetzner" to "h-token"))
        val plain = ServerBundle.open(s.exportBundle(listOf("Tokyo", "Oregon"), includeAWS = false, includeTokens = false, passphrase = pass), pass)
        check("without them", listOf(plain.aws, plain.tokens, plain.servers.map { it.name }), listOf(null, null, listOf("Oregon", "Tokyo")))
        assertFailsWith<StoreError.Failed> { s.exportBundle(emptyList(), false, false, pass) }
        // a key gone from the keyring (by hand, outside the app; the next start sees it)
        secrets.remove("key.Oregon")
        assertFailsWith<StoreError.NoKey> { store().exportBundle(listOf("Oregon"), false, false, pass) }
    }

    /** The iPhone takes OpenSSH Ed25519 keys only, and refuses a whole file for one other key. */
    @Test fun anExportCarriesKeysTheIPhoneReads() = storeTest {
        val s = store()
        val ppk = TestKeys.res("ed25519.ppk")
        s.importExported(listOf(exported("Tokyo").copy(key = ppk), exported("Oregon", host = "203.0.113.2").copy(key = TestKeys.res("rsa-pem")),
            exported("Osaka", host = "203.0.113.3")))
        check("a PuTTY Ed25519 key works", s.keyWorksOnIPhone("Tokyo"), true)
        check("an RSA one doesn't", s.keyWorksOnIPhone("Oregon"), false)
        check("an OpenSSH one does", s.keyWorksOnIPhone("Osaka"), true)
        val pass = s.newPassphrase()
        val p = ServerBundle.open(s.exportBundle(listOf("Tokyo", "Oregon", "Osaka"), false, false, pass), pass)
        val keys = p.servers.associate { it.name to it.key }
        assertTrue(keys["Tokyo"]!!.startsWith("-----BEGIN OPENSSH PRIVATE KEY-----"), "rewritten for the iPhone")
        check("the same key", local.vpnsync.ssh.OpenSSHKey.parse(keys["Tokyo"]!!).publicKeyLine, TestKeys.res("ed25519.ppk.pub").trim())
        check("an OpenSSH key as it was", keys["Osaka"], TestKeys.clientPEM)
        check("RSA as it was", keys["Oregon"], TestKeys.res("rsa-pem"))
    }

    /** A keyring that doesn't answer isn't a key that is missing: the key says so, and what screens ask often stays quiet. */
    @Test fun aKeyringThatDoesntAnswerIsNotAMissingKey() {
        val down = object : local.vpnsync.platform.Secrets {
            override fun get(account: String): String? = throw local.vpnsync.platform.SecretsUnavailable()
            override fun set(account: String, value: String) = throw local.vpnsync.platform.SecretsUnavailable()
            override fun remove(account: String) {}
            override val where = "none"
        }
        val k = Keychain(down)
        assertEquals("The system's keyring isn't answering.", assertFailsWith<local.vpnsync.platform.SecretsUnavailable> { k.key("Tokyo") }.message)
        assertNull(k.token(CloudProvider.hetzner))
        assertNull(k.aws())
    }

    @Test fun tokensAndKeysCanBeRemoved() = storeTest {
        val s = store()
        s.importExported(listOf(exported("Tokyo", region = "ap-northeast-1", instance = "i-1"), exported("Helsinki", host = "203.0.113.3", provider = "hetzner", providerID = "7")),
            AWSKey("AKIA1", "secret"), mapOf("hetzner" to "h"))
        check("has them", listOf(s.hasToken(CloudProvider.lightsail), s.hasToken(CloudProvider.hetzner), s.hasToken(CloudProvider.vultr)), listOf(true, true, false))
        check("can stop and start", listOf(s.canPower("Tokyo"), s.canPower("Helsinki")), listOf(true, true))
        s.allowanceErrors["Tokyo"] = "x"
        s.removeLightsailKey()
        check("the key is gone", listOf(s.awsKey, s.allowanceErrors["Tokyo"]), listOf(null, null))
        s.removeToken(CloudProvider.hetzner)
        check("the token is gone", listOf(s.hasToken(CloudProvider.hetzner), s.canPower("Helsinki")), listOf(false, false))
    }

    @Test fun anAllowanceWithoutTheKeySaysWhatsMissing() = storeTest {
        val s = store()
        s.importExported(listOf(exported("Tokyo", region = "ap-northeast-1"), exported("Helsinki", host = "203.0.113.3", provider = "hetzner", providerID = "7"),
            exported("Drop", host = "203.0.113.4", provider = "digitalocean", providerID = "9")))
        s.refreshAllowance("Tokyo")
        s.refreshAllowance("Helsinki")
        s.refreshAllowance("Drop")
        check("Lightsail", s.allowanceErrors["Tokyo"], "This device doesn't have the Lightsail key or Tokyo's Lightsail details.")
        check("Hetzner", s.allowanceErrors["Helsinki"], "This device doesn't have the Hetzner token or Helsinki's Hetzner details.")
        check("DigitalOcean has none to read", s.allowanceErrors["Drop"], null)
    }

    @Test fun profilesCome() = storeTest {
        val s = store()
        s.importExported(listOf(exported("Tokyo")))
        val tar = java.io.ByteArrayOutputStream().apply {
            fun entry(name: String, body: String) {
                val h = ByteArray(512)
                name.toByteArray().copyInto(h, 0)
                String.format("%011o", body.length).toByteArray().copyInto(h, 124)
                h[156] = '0'.code.toByte()
                write(h); write(body.toByteArray()); write(ByteArray((512 - body.length % 512) % 512))
            }
            entry("tv/tv.conf", "[Interface]\n"); entry("tv/tv.png", "x"); write(ByteArray(1024))
        }.toByteArray()
        connector.answers["vpn-export-profiles --device 'tv'"] = local.vpnsync.model.CommandResult(0, tar, "")
        val files = local.vpnsync.model.Profiles.fetch("tv", "Tokyo", s)
        check("the profile, not the picture", files.map { it.name }, listOf("tv.conf"))
        check("in the app's own folder", files[0].url.parentFile, s.profilesDir)
        connector.answers["vpn-export-profiles --device 'tv'"] = ok("", 1, "")
        check("one that can't be had", assertFailsWith<StoreError.Failed> { local.vpnsync.model.Profiles.fetch("tv", "Tokyo", s) }.message, "Couldn't get tv's profiles.")
        s.wentToBackground()
        assertFalse(s.profilesDir.exists())
    }

    @Test fun portMemoryRemembersPerServerAndNetwork() {
        // ios tests: remembered()
        val d = platform.prefs
        val s = "tests"
        check("nothing yet", PortMemory.port(d, s, "wifi"), null)
        PortMemory.set(d, 8447, s, "wifi")
        check("remembered", PortMemory.port(d, s, "wifi"), 8447)
        check("not for another network", PortMemory.port(d, s, "cellular"), null)
        PortMemory.set(d, 22, s, "cellular"); PortMemory.set(d, 22, s, "wifi")
        check("each network has its own", listOf(PortMemory.port(d, s, "wifi"), PortMemory.port(d, s, "cellular")), listOf(22, 22))
        check("not for another server", PortMemory.port(d, s + "x", "wifi"), null)
        PortMemory.set(d, 8447, s, ""); check("a network with no name", PortMemory.port(d, s, ""), 8447)
        // the list stays short: a new network after 30 starts over, a known one never does
        for (i in 0 until 40) PortMemory.set(d, 8447, s, "net $i")
        val n = d.get(PortMemory.key(s), Kept.intMap)!!.size
        check("30 networks at most", n in 1..30, true)
        check("the last one is kept", PortMemory.port(d, s, "net 39"), 8447)
        val full = "full"
        for (i in 0 until 30) PortMemory.set(d, 8447, full, "net $i")
        PortMemory.set(d, 22, full, "net 5")
        check("a known network changes without a reset", listOf(PortMemory.port(d, full, "net 5"), PortMemory.port(d, full, "net 0"), PortMemory.port(d, full, "net 29")), listOf(22, 8447, 8447))
        check("the iPhone's key", PortMemory.key("Tokyo"), "sshPort.Tokyo")
        assertNull(PortMemory.port(d, "none", "wifi"))
        assertEquals(setOf("sshPort.tests", "sshPort.full"), d.keys().filter { it.startsWith("sshPort.") }.toSet())
    }
}
