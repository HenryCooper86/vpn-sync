package local.vpnsync.platform

import java.io.File
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertNotNull
import kotlin.test.assertNull
import kotlin.test.assertTrue
import local.vpnsync.Strings

/** The servers a `vpn-sync` command keeps, from a fixture folder (resources/local-vpn-sync). */
class LocalVpnSyncTest {
    private val root = File(javaClass.getResource("/local-vpn-sync")!!.toURI())
    private val home = File(root, "home")
    private val config = File(root, "vpn-sync")
    private fun res(name: String) = javaClass.getResource("/keys/$name")!!.readText()
    private fun pub(name: String) = res("$name.pub").trim().split(" ").take(2).joinToString(" ")

    init { Strings.language = Strings.Language.English }

    private val found by lazy { LocalVpnSync.scan(config, home).associateBy { it.name } }

    @Test fun findsEveryServerFile() {
        // not the temporary files, nor the side files next to them
        assertEquals(listOf("Inner", "nohost", "nokey", "nopin", "old", "provider-bad", "tokyo"), LocalVpnSync.scan(config, home).map { it.name })
        assertEquals(listOf("Inner", "old", "provider-bad", "tokyo"), LocalVpnSync.servers(config, home).map { it.name })
    }

    @Test fun aLightsailServer() {
        val s = assertNotNull(found["tokyo"]?.server)
        assertEquals("203.0.113.10", s.host)
        assertEquals("ubuntu", s.user)
        assertEquals(22, s.port)
        assertEquals(443, s.altPort)
        assertEquals("203.0.113.11", s.lastIP)
        assertNull(s.jump)
        // Ed25519 is chosen over the RSA key pinned before it
        assertEquals(pub("ed25519"), s.hostKey)
        assertEquals(res("ed25519"), s.key)
        assertEquals("ap-northeast-1", s.region)
        assertEquals("Tokyo-1", s.instance)
        assertNull(s.provider)
        assertNull(s.providerID)
        assertTrue("OPENSSH" !in s.toString())
    }

    @Test fun aServerBehindAnotherOnHetzner() {
        val s = assertNotNull(found["Inner"]?.server)
        assertEquals("tokyo", s.jump)
        assertEquals("172.26.0.5", s.privateIP)
        assertEquals("172.26.0.5", s.host)              // (no address of its own)
        assertEquals("root", s.user)                    // (a comment after the value)
        assertEquals(2222, s.port)
        assertNull(s.altPort)                           // (the same as the port)
        assertEquals(pub("ecdsa256"), s.hostKey)        // pinned hashed, under its name in lower case
        assertEquals(res("ed25519"), s.key)             // (~/ in the key's path)
        assertEquals("hetzner", s.provider)
        assertEquals("12345", s.providerID)
        assertNull(s.region)                            // a provider wins over a Lightsail region
        assertNull(s.instance)
        assertNull(s.lastIP)
    }

    @Test fun aProviderWithABadIdIsNoCloud() {
        val s = assertNotNull(found["provider-bad"]?.server)
        assertNull(s.provider)
        assertNull(s.providerID)
        assertNull(s.region)
        assertEquals("ubuntu", s.user)
    }

    @Test fun theKeyedProvidersAreKnownByTheirRegionAndId() {
        val good = mapOf("tencent" to "ap-singapore:lhins-abc12345", "alibaba" to "ap-southeast-1:3a658ca270df4df39f22e289b338cb21",
            "huawei" to "ap-southeast-3:cb676a46-66fd-4dfb-b839-443f2e6c0b60")
        val bad = listOf("lhins-abc12345", "ap-singapore:", "AP-SINGAPORE:lhins-abc12345", "ap-singapore:lhins-abc12345:x", "ap-singapore:../x", "42", "1:2")
        fun read(provider: String, id: String): Pair<String?, String?> {
            val dir = kotlin.io.path.createTempDirectory("vpnsync-keyed").toFile()
            try {
                config.copyRecursively(dir, overwrite = true)
                File(dir, "Inner.conf").writeText(File(config, "Inner.conf").readText().replace("PROVIDER=hetzner", "PROVIDER=$provider").replace("PROVIDER_ID=12345", "PROVIDER_ID=$id"))
                val s = assertNotNull(LocalVpnSync.scan(dir, home).first { it.name == "Inner" }.server)
                return Pair(s.provider, s.providerID)
            } finally { dir.deleteRecursively() }
        }
        for ((p, id) in good) {
            assertEquals(Pair(p, id), read(p, id), p)
            for (b in bad) assertEquals(Pair<String?, String?>(null, null), read(p, b), "$p $b")      // (as with a bad Hetzner id: no cloud)
        }
        assertEquals(Pair<String?, String?>(null, null), read("linode", "ap-singapore:lhins-abc12345"))
        // (another provider's id doesn't fit: Tencent's is not Alibaba's)
        assertEquals(Pair<String?, String?>(null, null), read("alibaba", good.getValue("tencent")))
    }

    @Test fun whyTheOthersCanNotBeImported() {
        assertEquals("no host key pinned", found["nopin"]?.problem)
        assertEquals("key file not found", found["nokey"]?.problem)
        assertEquals(null, found["old"]?.problem)          // a PEM key (Lightsail's .pem) is read
        assertEquals("incomplete settings", found["nohost"]?.problem)
    }

    @Test fun noFolderNoServers() {
        assertTrue(LocalVpnSync.scan(File(root, "nowhere"), home).isEmpty())
    }

    @Test fun theFolder() {
        val h = File("/home/me")
        assertEquals(File(h, ".config/vpn-sync"), LocalVpnSync.configDir(emptyMap(), h))
        assertEquals(File("/srv/vs"), LocalVpnSync.configDir(mapOf("VPN_SYNC_CONFIG_DIR" to "/srv/vs"), h))
    }

    @Test fun assignmentsAsBashLeavesThem() {
        val h = File("/home/me")
        val v = LocalVpnSync.config("""
            # comment
            HOST=1.2.3.4 # where
            SSH_KEY="${'$'}HOME/k.pem"
            A='${'$'}HOME stays'
            B=~/x
            HOST=5.6.7.8
            export C=c
            not an assignment
        """.trimIndent(), h)
        assertEquals("5.6.7.8", v["HOST"])
        assertEquals("/home/me/k.pem", v["SSH_KEY"])
        assertEquals("\$HOME stays", v["A"])
        assertEquals("/home/me/x", v["B"])
        assertEquals("c", v["C"])
    }

    @Test fun pinsWithAPort() {
        val known = File(config, "known_hosts").readText()
        assertEquals(pub("ed25519"), LocalVpnSync.pinned(known, "old"))
        assertNull(LocalVpnSync.pinned(known, "nopin"))      // (only a revoked one)
        assertNull(LocalVpnSync.pinned(known, "tok"))
    }
}
