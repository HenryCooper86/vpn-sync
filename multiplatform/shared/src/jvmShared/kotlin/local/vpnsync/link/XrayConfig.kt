package local.vpnsync.link

import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonObjectBuilder
import kotlinx.serialization.json.add
import kotlinx.serialization.json.addJsonObject
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.put
import kotlinx.serialization.json.putJsonArray
import kotlinx.serialization.json.putJsonObject

/**
 * Xray's configuration for a link, on Android's tunnel: the whole of it, built from what [ShareLink] read and nothing
 * else. One way in (the tunnel) and one way out, the server; no ports listened on, no files, no name lookups, no logs,
 * only the tunnel's counters for the figures on screen.
 *
 * The files in androidtunnel/testdata/xray are what this gives, and the Go tests load the same ones in Xray.
 */
object XrayConfig {
    /**
     * [p] with its server at [address], which is already looked up: Xray is given no name to look up (the name the
     * server is known by stays where the protocol needs it). Throws IllegalArgumentException, with nothing of the profile
     * in it, for a profile that isn't a usable link, or an [address] that isn't one.
     */
    fun config(p: TypedProfile, address: String): String {
        val link = ShareLink.parse(p.text)?.takeIf { it.type == p.type } ?: throw IllegalArgumentException("not a usable link")
        require(ShareLink.isAddress(address)) { "not an address" }
        val config = buildJsonObject {
            putJsonObject("log") { put("loglevel", "none"); put("access", "none") }
            putJsonObject("stats") {}
            putJsonObject("policy") { putJsonObject("system") { put("statsInboundUplink", true); put("statsInboundDownlink", true) } }
            putJsonArray("inbounds") {
                addJsonObject {
                    put("tag", "tun")
                    put("protocol", "tun")
                    // (without a name Xray lists the network interfaces for one, which Android restricts)
                    putJsonObject("settings") { put("name", "tun0"); put("mtu", 1500) }
                }
            }
            putJsonArray("outbounds") {
                addJsonObject {
                    put("tag", "proxy")
                    when (link) {
                        is ShareLink.Reality -> reality(link, address)
                        is ShareLink.Hysteria2 -> hysteria2(link, address)
                        is ShareLink.Shadowsocks -> shadowsocks(link, address)
                    }
                }
            }
        }
        return PRETTY.encodeToString(JsonObject.serializer(), config)
    }

    private fun JsonObjectBuilder.server(link: ShareLink, address: String) { put("address", address); put("port", link.port) }

    private fun JsonObjectBuilder.reality(link: ShareLink.Reality, address: String) {
        put("protocol", "vless")
        putJsonObject("settings") {
            server(link, address)
            put("id", link.id)
            put("encryption", "none")
            put("flow", "xtls-rprx-vision")
        }
        putJsonObject("streamSettings") {
            put("network", "tcp")
            put("security", "reality")
            putJsonObject("realitySettings") {
                put("serverName", link.serverName)
                put("fingerprint", link.fingerprint)
                put("publicKey", link.publicKey)
                put("shortId", link.shortId)
            }
        }
    }

    /** As tests/server/test_certs.sh has Xray connect to the server's own link. */
    private fun JsonObjectBuilder.hysteria2(link: ShareLink.Hysteria2, address: String) {
        // (Xray no longer takes "don't check the certificate", and nothing else would tell the server from another)
        val pin = requireNotNull(link.pin) { "no certificate pin" }
        put("protocol", "hysteria")
        putJsonObject("settings") { server(link, address); put("version", 2) }
        putJsonObject("streamSettings") {
            put("network", "hysteria")
            put("security", "tls")
            putJsonObject("tlsSettings") {
                put("serverName", link.serverName)
                putJsonArray("alpn") { add("h3") }
                put("pinnedPeerCertSha256", pin)
            }
            putJsonObject("hysteriaSettings") { put("version", 2); put("auth", link.password) }
            if (link.obfsPassword != null || link.hop != null) putJsonObject("finalmask") {
                putJsonArray("udp") {
                    link.obfsPassword?.let { password ->
                        addJsonObject { put("type", "salamander"); putJsonObject("settings") { put("password", password) } }
                    }
                    // (port hopping dials by itself, so Xray takes it only as the last of these)
                    link.hop?.let { ports ->
                        addJsonObject {
                            put("type", "udphop")
                            putJsonObject("settings") { put("mode", "intervalLocal,intervalRemote"); put("remotePorts", ports); put("interval", "30") }
                        }
                    }
                }
            }
        }
    }

    private fun JsonObjectBuilder.shadowsocks(link: ShareLink.Shadowsocks, address: String) {
        put("protocol", "shadowsocks")
        putJsonObject("settings") { server(link, address); put("method", link.method); put("password", link.password) }
    }

    private val PRETTY = Json { prettyPrint = true }
}
