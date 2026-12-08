package local.vpnsync.probe

import java.util.Base64
import kotlin.test.Test
import local.vpnsync.model.ModelTest
import local.vpnsync.model.ServerPort
import local.vpnsync.model.check

fun hex(b: ByteArray) = b.joinToString("") { "%02x".format(it.toInt() and 0xFF) }
fun unhex(s: String) = ByteArray(s.length / 2) { s.substring(it * 2, it * 2 + 2).toInt(16).toByte() }
fun bytes(n: Int, f: (Int) -> Int) = ByteArray(n) { f(it).toByte() }

/**
 * Ports of the probe cases in tests/test_shared.swift. The `swift` values are what shared/Probe.swift itself
 * printed for fixed inputs (the same file with its random parts and its clock given): server key from
 * bytes 1..32, probe key 0x40.., ephemeral 0x80.., sender 0x01020304, time 1800000000.123456.
 */
class ProbeTest : ModelTest() {
    private val serverPublic = unhex("07a37cbc142093c8b755dc1b10e86cb426374ad16aa853ed0bdfc0b2b86d1c7c")
    private val serverPrivate = bytes(32) { it + 1 }
    private val probePrivate = bytes(32) { 0x40 + it }
    private val ephemeral = bytes(32) { 0x80 + it }

    // MARK: BLAKE2s

    @Test fun blake2s() {
        // RFC 7693 BLAKE2s-256("abc")
        check("BLAKE2s RFC 7693 vector", hex(BLAKE2s.hash("abc".toByteArray())), "508c5e8c327c14e2e1a72ba34eeb452f37458b209ed63a294d999b4c86675982")
        check("keyed, 16 bytes out (as Probe.swift)", hex(BLAKE2s.hash(ByteArray(0), key = byteArrayOf(1, 2, 3), outLen = 16)), "fcd3cbc32b12eb507a00ec8d2d075f5a")
        check("three blocks (as Probe.swift)", hex(BLAKE2s.hash(bytes(200) { it })), "6d244e1a06ce4ef578dd0f63aff0936706735119ca9c8d22d86c801414ab9741")
        check("HMAC (as Probe.swift)", hex(BLAKE2s.hmac("key".toByteArray(), "msg".toByteArray())), "7732085652cb630ef3c124b68f2470f5f6209189c913dabc862b2b062f0242c8")
        check("empty input (RFC 7693 / reference implementation)", hex(BLAKE2s.hash(ByteArray(0))), "69217a3079908094e11121d042354a7c1f55b6482ca1a51e1b250dfd1ed0eef9")
    }

    // MARK: X25519 and ChaCha20-Poly1305

    @Test fun x25519() {
        // RFC 7748 section 5.2
        val k = unhex("a546e36bf0527c9d3b16154b82465edd62144c0ac1fc5a18506a2244ba449ac4")
        val u = unhex("e6db6867583030db3594c1a424b15f7c726624ec26b3353b10a903a6d0ab1c4c")
        check("RFC 7748 5.2 vector", hex(X25519.scalarMult(k, u)), "c3da55379de9c6908e94ea4df28d084f32eccf03491c71f754b4075577a28552")
        // RFC 7748 section 6.1
        val alice = unhex("77076d0a7318a57d3c16c17251b26645df4c2f87ebc0992ab177fba51db92c2a")
        val bob = unhex("5dab087e624a8a4b79e17f8b83800ee66f3bb1292618b6fd1c2f8b27ff88e0eb")
        check("RFC 7748 6.1 public keys", listOf(hex(X25519.publicKey(alice)), hex(X25519.publicKey(bob))),
            listOf("8520f0098930a754748b7ddcb43ef75a0dbf3a0d26381af4eba4a98eaa9b4e6a", "de9edb7d7b7dc1b4d35b61c2ece435373f8343c85b78674dadfc7e146f882b4f"))
        val shared = "4a5d9d5ba4ce2de1728e3bf480350f25e07e21c947d19e3376f09b3c1e161742"
        check("RFC 7748 6.1 shared secret, both ways", listOf(hex(X25519.agree(alice, X25519.publicKey(bob))!!), hex(X25519.agree(bob, X25519.publicKey(alice))!!)), listOf(shared, shared))
        check("a low-order public key gives nothing", X25519.agree(alice, ByteArray(32)), null)
    }

    @Test fun x25519MatchesTheJdk() {
        val kf = java.security.KeyPairGenerator.getInstance("X25519")
        repeat(5) {
            val a = kf.generateKeyPair(); val b = kf.generateKeyPair()
            fun raw(k: java.security.PublicKey) = (k as java.security.interfaces.XECPublicKey).u.toByteArray().reversedArray().copyOf(32)
            val rawPrivate = (a.private as java.security.interfaces.XECPrivateKey).scalar.get()
            val agreement = javax.crypto.KeyAgreement.getInstance("X25519").apply { init(a.private); doPhase(b.public, true) }.generateSecret()
            check("the JDK agrees on the public key", hex(X25519.publicKey(rawPrivate)), hex(raw(a.public)))
            check("and on the shared secret", hex(X25519.agree(rawPrivate, raw(b.public))!!), hex(agreement))
        }
    }

    @Test fun chaChaPoly() {
        // RFC 8439 section 2.8.2
        val key = bytes(32) { 0x80 + it }
        val nonce = unhex("070000004041424344454647")
        val ad = unhex("50515253c0c1c2c3c4c5c6c7")
        val plain = ("Ladies and Gentlemen of the class of '99: If I could offer you only one tip for the future, sunscreen would be it.").toByteArray()
        val sealed = ChaChaPoly.seal(key, nonce, plain, ad)
        check("RFC 8439 2.8.2 tag", hex(sealed.copyOfRange(plain.size, sealed.size)), "1ae10b594f09e26a7e902ecbd0600691")
        check("and the start of the ciphertext", hex(sealed.copyOf(16)), "d31a8d34648e60db7b86afbc53ef7ec2")
    }

    @Test fun chaChaPolyMatchesTheJdk() {
        val rnd = java.security.SecureRandom()
        for (n in listOf(0, 1, 15, 16, 17, 32, 63, 64, 65, 129)) {
            val key = ByteArray(32).also { rnd.nextBytes(it) }; val plain = ByteArray(n).also { rnd.nextBytes(it) }; val ad = ByteArray(n % 7 + 3).also { rnd.nextBytes(it) }
            val nonce = ByteArray(12).also { rnd.nextBytes(it) }
            val jdk = javax.crypto.Cipher.getInstance("ChaCha20-Poly1305").apply {
                init(javax.crypto.Cipher.ENCRYPT_MODE, javax.crypto.spec.SecretKeySpec(key, "ChaCha20"), javax.crypto.spec.IvParameterSpec(nonce)); updateAAD(ad)
            }.doFinal(plain)
            check("the JDK seals $n bytes the same way", hex(ChaChaPoly.seal(key, nonce, plain, ad)), hex(jdk))
        }
    }

    // MARK: WireGuard

    @Test fun wireGuardInitiationBytes() {
        val msg = WireGuardProbe.initiation(serverPublic, probePrivate, ephemeral, 0x01020304, 1800000000.123456)
        check("the initiation Probe.swift builds from the same inputs", hex(msg),
            "0100000004030201493e82fc74464a59268817623d2053c5eb8e2cc4a988b4fee179ec6b010d531dd469f004da37604799e2e82edd59fb1d6f2696eaa7e7209f44b72587311496c" +
                "bad1a71df735b4bc572d17e042bcfa10f80cab9dc0dbf89f53747ce39cd7a48f6519dfe98fac9a3ae12fa6c25a94889b450a65f0a2e8155ef3a78807c00000000000000000000000000000000")
    }

    @Test fun wireGuardInitiationShape() {
        val wgInit = WireGuardProbe.initiation(X25519.publicKey(bytes(32) { it + 9 }), bytes(32) { it + 3 })
        check("WireGuardProbe initiation is 148 bytes type 1", listOf(wgInit.size, wgInit[0].toInt()), listOf(148, 1))
        val again = WireGuardProbe.initiation(X25519.publicKey(bytes(32) { it + 9 }), bytes(32) { it + 3 })
        check("a new one each time", wgInit.contentEquals(again), false)
        check("a key that isn't 32 bytes throws", runCatching { WireGuardProbe.initiation(ByteArray(31), probePrivate) }.isFailure, true)
    }

    /** What a WireGuard server does with the initiation: the responder's half of the Noise handshake, with the JDK's AEAD. */
    @Test fun aWireGuardServerAcceptsIt() {
        val sPub = X25519.publicKey(serverPrivate)
        val probePublic = X25519.publicKey(probePrivate)
        val now = 1_800_000_000.5
        val msg = WireGuardProbe.initiation(sPub, probePrivate, now = now)
        check("type and reserved bytes", msg.copyOf(4).toList(), listOf<Byte>(1, 0, 0, 0))
        // MAC1 over the first 116 bytes, keyed with BLAKE2s("mac1----" || server public key)
        val mac1 = BLAKE2s.hash(msg.copyOf(116), key = BLAKE2s.hash("mac1----".toByteArray() + sPub), outLen = 16)
        check("MAC1", hex(msg.copyOfRange(116, 132)), hex(mac1))
        check("MAC2 is empty", msg.copyOfRange(132, 148).all { it.toInt() == 0 }, true)
        fun kdf(key: ByteArray, input: ByteArray, n: Int): List<ByteArray> {
            val t0 = BLAKE2s.hmac(key, input); val t1 = BLAKE2s.hmac(t0, byteArrayOf(1))
            return if (n == 1) listOf(t1) else listOf(t1, BLAKE2s.hmac(t0, t1 + byteArrayOf(2)))
        }
        fun open(key: ByteArray, sealed: ByteArray, ad: ByteArray): ByteArray = javax.crypto.Cipher.getInstance("ChaCha20-Poly1305").apply {
            init(javax.crypto.Cipher.DECRYPT_MODE, javax.crypto.spec.SecretKeySpec(key, "ChaCha20"), javax.crypto.spec.IvParameterSpec(ByteArray(12))); updateAAD(ad)
        }.doFinal(sealed)
        val ePub = msg.copyOfRange(8, 40)
        var ck = BLAKE2s.hash("Noise_IKpsk2_25519_ChaChaPoly_BLAKE2s".toByteArray())
        var h = BLAKE2s.hash(ck + "WireGuard v1 zx2c4 Jason@zx2c4.com".toByteArray())
        h = BLAKE2s.hash(h + sPub)
        ck = kdf(ck, ePub, 1)[0]
        h = BLAKE2s.hash(h + ePub)
        var k = kdf(ck, X25519.agree(serverPrivate, ePub)!!, 2); ck = k[0]
        val encStatic = msg.copyOfRange(40, 88)
        val theirStatic = open(k[1], encStatic, h)
        check("the server reads the probe peer's public key", hex(theirStatic), hex(probePublic))
        h = BLAKE2s.hash(h + encStatic)
        k = kdf(ck, X25519.agree(serverPrivate, theirStatic)!!, 2)
        val timestamp = open(k[1], msg.copyOfRange(88, 116), h)
        check("and a TAI64N timestamp of now", listOf(hex(timestamp.copyOf(8)), hex(timestamp.copyOfRange(8, 12))), listOf("400000006b49d20a", "1dcd6500"))
    }

    // MARK: OpenVPN and TLS

    @Test fun openVPNHardReset() {
        val ovpn = OpenVPNProbe.hardReset(ByteArray(256) { 0xAB.toByte() })
        check("OpenVPNProbe hardReset length & opcode", listOf(ovpn.size, ovpn[0].toInt() and 0xFF), listOf(54, 7 shl 3))
        val key = bytes(256) { it * 7 + 3 }
        check("what Probe.swift builds from the same key, session id and time", hex(OpenVPNProbe.hardReset(key, bytes(8) { 0xa0 + it }, 1800000000)),
            "38a0a1a2a3a4a5a6a7000000016b49d200dbbd3e77eb9346a283b45096643893f4ae3c9dfdd73aad81394645a2c6bb436476db7895c8")
    }

    @Test fun tlsClientHello() {
        val hello = TLSProbe.clientHello("www.example.com")
        check("TLSProbe ClientHello record header & SNI", listOf(hello.copyOf(3).toList() == listOf<Byte>(0x16, 0x03, 0x01), String(hello, Charsets.ISO_8859_1).contains("www.example.com")), listOf(true, true))
        check("the record's length is the rest", ((hello[3].toInt() and 0xFF) shl 8) or (hello[4].toInt() and 0xFF), hello.size - 5)
        val fixed = TLSProbe.clientHello("www.example.com", bytes(32) { it }, bytes(32) { 0x20 + it }, bytes(32) { 0x60 + it })
        check("what Probe.swift builds from the same random parts", hex(fixed),
            "16030100c1010000bd0303000102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f20202122232425262728292a2b2c2d2e2f303132333435363738393a3b3c3d3e3f00061301130213030100006e00000014001200000f7777772e6578616d706c652e636f6d000a00040002001d000d000a00080403080404010807002b0003020304003300260024001d0020606162636465666768696a6b6c6d6e6f707172737475767778797a7b7c7d7e7f0010000b000908687474702f312e31")
    }

    // MARK: keys, report, rank

    @Test fun probeKeys() {
        val hexKey = "01".repeat(256)
        val keyFile = "-----BEGIN OpenVPN Static key V1-----\r\n$hexKey\r\n-----END OpenVPN Static key V1-----\r\n"
        fun b64(b: ByteArray) = Base64.getEncoder().encodeToString(b)
        val probeText = "REALITY_SNI example.com\nWG_SERVER ${b64(serverPublic)}\nTLSCRYPT ${b64(keyFile.toByteArray())}\n"
        val pk = ProbeKeys.parse(probeText)
        check("ProbeKeys parses CRLF staticKey", listOf(pk.realitySNI == "example.com", pk.wgServer.contentEquals(serverPublic), pk.tlsCrypt?.size == 256), listOf(true, true, true))
        check("and the rest stays empty", listOf(pk.wgProbe, ProbeKeys.parse("WG_PROBE !!!\nnonsense\nTLSCRYPT ${b64("abc".toByteArray())}\nREALITY_SNI").tlsCrypt), listOf(null, null))
        check("equal when they hold the same", ProbeKeys.parse(probeText), ProbeKeys.parse(probeText))
        check("a key file with 255 bytes is no key", ProbeKeys.staticKey(("# comment\n" + "ab".repeat(255)).toByteArray()), null)
    }

    @Test fun report() {
        val rep = ProbeReport(listOf(
            PortProbe("ssh", "tcp", 22, ProbeResult.Answered(10)),
            PortProbe("wireguard", "udp", 51820, ProbeResult.NoAnswer),
            PortProbe("openvpn", "tcp", 443, ProbeResult.Failed("no key"))
        ), "Wi-Fi")
        check("ProbeReport silent excludes ssh and failed", rep.silent.map { it.vpn }, listOf("wireguard"))
        check("nothing is silent when nothing answered", ProbeReport(listOf(PortProbe("wireguard", "udp", 1, ProbeResult.NoAnswer)), "x").silent, emptyList())
        check("ids", rep.probes.map { it.id }, listOf("ssh/tcp/22", "wireguard/udp/51820", "openvpn/tcp/443"))
        val rFast = ProbeReport(listOf(PortProbe("ssh", "tcp", 22, ProbeResult.Answered(15)), PortProbe("wireguard", "udp", 51820, ProbeResult.Answered(22))), "Wi-Fi")
        val rBlocked = ProbeReport(listOf(PortProbe("ssh", "tcp", 22, ProbeResult.Answered(10)), PortProbe("wireguard", "udp", 51820, ProbeResult.NoAnswer), PortProbe("reality", "tcp", 443, ProbeResult.Answered(12))), "Wi-Fi")
        check("VPN ports are preferred for the latency", listOf(rFast.bestLatencyMs, rBlocked.bestLatencyMs, rep.bestLatencyMs), listOf(22, 12, 10))
        check("only the VPNs count as open", listOf(rFast.openVPNCount, rBlocked.openVPNCount), listOf(1, 1))
        check("ServerRank prefers zero-blocked over lower-latency blocked", ServerRank.rank(listOf("SlowClean" to rFast, "FastBlocked" to rBlocked, "Down" to null)).map { it.server }, listOf("SlowClean", "FastBlocked", "Down"))
        val rA = ProbeReport(listOf(PortProbe("openvpn", "tcp", 443, ProbeResult.Answered(30))), "x")
        val rSsh = ProbeReport(listOf(PortProbe("ssh", "tcp", 22, ProbeResult.Answered(5))), "x")
        check("a VPN answering beats SSH alone, then latency, then the name (as Finder sorts)",
            ServerRank.rank(listOf("tv10" to rA, "sshonly" to rSsh, "tv2" to rA, "fast" to ProbeReport(listOf(PortProbe("openvpn", "tcp", 443, ProbeResult.Answered(3))), "x"))).map { it.server },
            listOf("fast", "tv2", "tv10", "sshonly"))
    }

    @Test fun portRangesAndAddOnsAreNotProbedAsTheyAre() {
        // (what Prober.run leaves out: ssh2 and ranges)
        val ports = listOf(ServerPort("ssh2", "tcp", 2222), ServerPort("openvpn", "udp", 1194, 1200))
        check("both are skipped", kotlinx.coroutines.runBlocking { Prober.run("127.0.0.1", ports, null) }.probes, emptyList())
    }
}
