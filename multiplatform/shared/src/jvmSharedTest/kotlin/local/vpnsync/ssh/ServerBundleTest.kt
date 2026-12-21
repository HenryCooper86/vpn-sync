package local.vpnsync.ssh

import java.io.File
import java.time.Instant
import java.util.Base64
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertFalse
import kotlin.test.assertNull
import kotlin.test.assertTrue
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import local.vpnsync.cloud.AWSKey

class ServerBundleTest {
    /** The fixture's servers, as tests/bundle_interop.swift has them. */
    private val servers = listOf(
        ExportedServer(name = "tokyo", host = "tokyo.example.com", user = "ubuntu", port = 22, lastIP = "203.0.113.7",
            hostKey = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIFakeHostKeyForTheInteropTestOnly0000000",
            key = "-----BEGIN OPENSSH PRIVATE KEY-----\nAAAAfakeAAAA/+==\n-----END OPENSSH PRIVATE KEY-----\n",
            altPort = 8447, region = "ap-northeast-1", instance = "Tokyo-1"),
        ExportedServer(name = "東京-内网 \"b\"", host = "10.0.0.5", user = "root", port = 2222, jump = "tokyo", privateIP = "10.0.0.5",
            hostKey = "ecdsa-sha2-nistp256 AAAAE2VjZHNhLXNoYTItbmlzdHAyNTYFake",
            key = "-----BEGIN OPENSSH PRIVATE KEY-----\nBBBB\\path\n-----END OPENSSH PRIVATE KEY-----",
            provider = "hetzner", providerID = "12345678"),
    )
    private val aws = AWSKey("AKIAEXAMPLE", "wJalr/EXAMPLE+KEY")
    private val tokens = mapOf("hetzner" to "hz-token", "vultr" to "vu-token")

    private fun res(name: String): ByteArray = javaClass.getResource("/bundle/$name")!!.readBytes()

    /** A file the Swift code sealed (tests/bundle_interop.swift seal) opens here, every field as it was. */
    @Test fun opensWhatSwiftSealed() {
        val p = ServerBundle.open(res("swift-sealed.vpnsync.json"), "abcd efgh jklm npqr")
        assertEquals(servers, p.servers)
        assertEquals(aws, p.aws)
        assertEquals(tokens, p.tokens)
        assertEquals(Instant.parse("2026-12-07T12:56:45Z"), p.exported)
        assertEquals(null, p.servers[0].jump)
        assertEquals(8447, p.servers[0].altPort)
        assertNull(p.servers[1].altPort)
        assertFailsWith<ServerBundleError.WrongPassphrase> { ServerBundle.open(res("swift-sealed.vpnsync.json"), "ABCD-EFGH-JKLM-NPQX") }
    }

    /**
     * The other way: a file sealed here for tests/test_bundle_interop.sh to open in Swift, written where
     * VPNSYNC_BUNDLE_OUT says (nothing is written without it).
     */
    @Test fun sealsForSwift() {
        val out = System.getenv("VPNSYNC_BUNDLE_OUT") ?: return
        File(out).writeBytes(ServerBundle.seal(servers, aws, tokens, "ABCD-EFGH-JKLM-NPQR".toCharArray(),
            exported = Instant.parse("2026-12-07T10:25:25.678Z")))
    }

    /** A key pair of Tencent or Alibaba is carried as one string among the tokens, and a word this app doesn't know is let be. */
    @Test fun aTencentKeyPairAndAnUnknownProviderRoundTrip() {
        val pair = "VPNSYNCTESTKEYID0000000001:TestSecretKey0000000000000000000001"
        val tencent = ExportedServer(name = "singapore", host = "203.0.113.9", user = "ubuntu", port = 22,
            hostKey = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIFakeHostKeyForTheInteropTestOnly0000000",
            key = "-----BEGIN OPENSSH PRIVATE KEY-----\nCCCC\n-----END OPENSSH PRIVATE KEY-----\n", provider = "tencent", providerID = "ap-singapore:lhins-abc12345")
        val pass = ServerBundle.makePassphrase()
        val p = ServerBundle.open(ServerBundle.seal(listOf(tencent), tokens = mapOf("tencent" to pair, "alibaba" to "x:y"), passphrase = pass), pass)
        assertEquals(listOf(tencent), p.servers)
        assertEquals(mapOf("tencent" to pair, "alibaba" to "x:y"), p.tokens)
        assertEquals("tencent", p.servers.single().provider)
        // (a file from a newer app: a provider this one doesn't know, in a server and among the tokens, is no failure)
        val newer = ServerBundle.seal(listOf(tencent.copy(provider = "linode", providerID = "42")), tokens = mapOf("linode" to "t", "tencent" to pair), passphrase = pass)
        val q = ServerBundle.open(newer, pass)
        assertEquals("linode", q.servers.single().provider)
        assertEquals(mapOf("linode" to "t", "tencent" to pair), q.tokens)
        assertNull(local.vpnsync.cloud.CloudProvider.of(q.servers.single().provider, q.servers.single().providerID, null))
    }

    @Test fun roundTrip() {
        val pass = ServerBundle.makePassphrase()
        val sealed = ServerBundle.seal(servers, passphrase = pass)
        val p = ServerBundle.open(sealed, pass.lowercase().replace("-", " "))
        assertEquals(servers, p.servers)
        assertNull(p.aws)
        assertNull(p.tokens)
        assertTrue(Instant.now().epochSecond - p.exported.epochSecond in 0..60)
        // empty tokens are left out, as the Swift does
        assertNull(ServerBundle.open(ServerBundle.seal(servers, tokens = emptyMap(), passphrase = pass), pass).tokens)
    }

    @Test fun envelopeAsSwiftWritesIt() {
        val sealed = ServerBundle.seal(servers.take(1), passphrase = "ABCD-EFGH-JKLM-NPQR".toCharArray(), exported = Instant.parse("2026-12-07T10:25:25.678Z"))
        val text = sealed.decodeToString()
        assertEquals(listOf("box", "format", "kdf", "rounds", "salt", "version"),
            Regex("\"(\\w+)\" :").findAll(text).map { it.groupValues[1] }.toList())
        val env = Json.parseToJsonElement(text).jsonObject
        assertEquals("vpnsync-servers", env["format"]!!.jsonPrimitive.content)
        assertEquals(600000, env["rounds"]!!.jsonPrimitive.content.toInt())
        assertEquals(16, Base64.getDecoder().decode(env["salt"]!!.jsonPrimitive.content).size)
        // nonce (12) + ciphertext + tag (16)
        assertTrue(Base64.getDecoder().decode(env["box"]!!.jsonPrimitive.content).size > 28)
        assertEquals(Instant.parse("2026-12-07T10:25:25Z"), ServerBundle.open(sealed, "ABCDEFGHJKLMNPQR").exported)
    }

    @Test fun payloadJson() {
        val json = Json { explicitNulls = false; ignoreUnknownKeys = true }
        val p = ServerBundle.Payload(Instant.parse("2026-12-07T10:25:25.9Z"), servers.take(1))
        val text = json.encodeToString(ServerBundle.Payload.serializer(), p)
        val obj = Json.parseToJsonElement(text).jsonObject
        assertEquals("2026-12-07T10:25:25Z", obj["exported"]!!.jsonPrimitive.content)
        assertFalse("aws" in obj || "tokens" in obj)
        val server = (obj["servers"] as kotlinx.serialization.json.JsonArray)[0] as JsonObject
        assertFalse("jump" in server || "privateIP" in server || "provider" in server, "nil fields are left out")
        // what a newer app adds is left aside; offsets and fractions are read
        val newer = """{"exported":"2026-12-07T18:25:25+08:00","servers":[{"name":"a","host":"h","user":"u","port":22,"hostKey":"k","key":"p","color":"red"}],"later":1}"""
        val q = json.decodeFromString(ServerBundle.Payload.serializer(), newer)
        assertEquals(Instant.parse("2026-12-07T10:25:25Z"), q.exported)
        assertEquals("a", q.servers[0].name)
    }

    @Test fun notABundle() {
        val good = Json.parseToJsonElement(ServerBundle.seal(servers.take(1), passphrase = "AAAA").decodeToString()).jsonObject
        fun with(key: String, value: Any?): ByteArray {
            val m = good.toMutableMap()
            if (value == null) m.remove(key) else m[key] = if (value is String) JsonPrimitive(value) else JsonPrimitive(value as Number)
            return JsonObject(m).toString().toByteArray()
        }
        assertFailsWith<ServerBundleError.NotABundle> { ServerBundle.open("not json".toByteArray(), "AAAA") }
        assertFailsWith<ServerBundleError.NotABundle> { ServerBundle.open("[1]".toByteArray(), "AAAA") }
        assertFailsWith<ServerBundleError.NotABundle> { ServerBundle.open(with("format", "something-else"), "AAAA") }
        assertFailsWith<ServerBundleError.NotABundle> { ServerBundle.open(with("version", null), "AAAA") }
        assertFailsWith<ServerBundleError.NotABundle> { ServerBundle.open(with("version", "1"), "AAAA") }
        assertFailsWith<ServerBundleError.NotABundle> { ServerBundle.open(with("version", 0), "AAAA") }
        assertFailsWith<ServerBundleError.NewerVersion> { ServerBundle.open(with("version", 2), "AAAA") }
        // a newer file is "newer" even when the rest is gone
        assertFailsWith<ServerBundleError.NewerVersion> { ServerBundle.open("""{"format":"vpnsync-servers","version":3}""".toByteArray(), "AAAA") }
        assertFailsWith<ServerBundleError.NotABundle> { ServerBundle.open(with("kdf", "scrypt"), "AAAA") }
        assertFailsWith<ServerBundleError.NotABundle> { ServerBundle.open(with("rounds", 99_999), "AAAA") }
        assertFailsWith<ServerBundleError.NotABundle> { ServerBundle.open(with("rounds", 5_000_001), "AAAA") }
        assertFailsWith<ServerBundleError.NotABundle> { ServerBundle.open(with("salt", "%%%"), "AAAA") }
        assertFailsWith<ServerBundleError.NotABundle> { ServerBundle.open(with("box", "AAAA"), "AAAA") }
        assertFailsWith<ServerBundleError.NotABundle> { ServerBundle.open(with("box", null), "AAAA") }
        assertFailsWith<ServerBundleError.WrongPassphrase> { ServerBundle.open(with("rounds", 100_000), "AAAA") }
        assertEquals(servers.take(1), ServerBundle.open(with("extra", "ignored"), "aaaa").servers)
    }

    @Test fun passphrases() {
        val p = ServerBundle.makePassphrase()
        assertTrue(Regex("[A-HJ-NP-Z2-9]{4}(-[A-HJ-NP-Z2-9]{4}){3}").matches(p), p)
        assertTrue((1..20).map { ServerBundle.makePassphrase() }.toSet().size == 20)
        assertEquals("ABCD12EF", ServerBundle.normalized(" ab-cd 12_ef!\n"))
        assertEquals("ÄSTRASSE", ServerBundle.normalized("ästraße"))
        assertEquals("東京", ServerBundle.normalized("東 京"))
        assertEquals("½", ServerBundle.normalized("½"))
    }

    @Test fun errorsSayWhatTheSwiftSays() {
        assertEquals("This isn't a VPN Sync servers file.", ServerBundleError.NotABundle.message)
        assertEquals("That passphrase doesn't open this file.", ServerBundleError.WrongPassphrase.message)
        assertEquals("This file is from a newer VPN Sync; update the app.", ServerBundleError.NewerVersion.message)
        assertFalse(servers[0].toString().contains("PRIVATE"))
    }
}
