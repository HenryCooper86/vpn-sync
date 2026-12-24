package local.vpnsync.cloud

import io.ktor.client.HttpClient
import io.ktor.client.engine.okhttp.OkHttp
import io.ktor.client.plugins.HttpTimeout
import io.ktor.client.plugins.timeout
import io.ktor.client.request.header
import io.ktor.client.request.request
import io.ktor.client.request.setBody
import io.ktor.client.statement.bodyAsBytes
import io.ktor.http.ContentType
import io.ktor.http.contentType
import io.ktor.http.HttpMethod
import io.ktor.http.content.ByteArrayContent
import java.net.URI
import java.time.Instant
import kotlinx.coroutines.delay
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonObject
import local.vpnsync.model.AddonNames
import local.vpnsync.model.DataAllowance
import local.vpnsync.model.ServerPort
import local.vpnsync.model.listSep
import local.vpnsync.tr

// Shared by the Android and desktop apps. The clouds a server can be on, and what the app asks of them itself: a
// server's state and address, stop and start, the month's data against its plan, and the firewall in front of it.
// Lightsail (LightsailAPI.kt), Hetzner Cloud (HetznerAPI.kt), DigitalOcean (DigitalOceanAPI.kt), Vultr (VultrAPI.kt),
// Tencent Cloud (TencentAPI.kt), Alibaba Cloud (AlibabaAPI.kt) and Huawei Cloud (HuaweiAPI.kt) each answer through
// CloudServer. A token only ever goes into a request's Authorization header: never into an address, a log line or an
// error. Tencent's, Alibaba's and Huawei's are a key pair (KeyedAPI.kt), of which only a signature is sent.

/** Where a server runs, when VPN Sync knows it. The constant's name is the provider's name in vpn-sync's settings. */
@Serializable
enum class CloudProvider {
    lightsail, hetzner, digitalocean, vultr, tencent, alibaba, huawei;

    /** Its name as people know it (a name: not translated). */
    val label: String get() = when (this) {
        lightsail -> "Lightsail"
        hetzner -> "Hetzner"
        digitalocean -> "DigitalOcean"
        vultr -> "Vultr"
        tencent -> "Tencent Cloud"
        alibaba -> "Alibaba Cloud"
        huawei -> "Huawei Cloud"
    }
    /** Tencent, Alibaba and Huawei take a key pair (an id and a secret, kept as one string "KEYID:SECRET") in place of a token. */
    val isKeyed: Boolean get() = this == tencent || this == alibaba || this == huawei
    /** Every provider but Lightsail keeps a server's address across a stop and start: there is no static IP to set up. */
    val keepsAddress: Boolean get() = this != lightsail
    /** DigitalOcean's API has no data allowance for one droplet (it pools them for the whole account), nor has Huawei's for a server. */
    val hasAllowance: Boolean get() = this != digitalocean && this != huawei
    /** On Hetzner, Vultr, Tencent and Alibaba only data out counts against the allowance; on Lightsail data in and out both do. */
    val countsOutOnly: Boolean get() = this == hetzner || this == vultr || this == tencent || this == alibaba

    /**
     * As vpn-sync's prov_id_ok: Hetzner's and DigitalOcean's ids are numbers, Vultr's a UUID (they go into the API's
     * addresses). Tencent's, Alibaba's and Huawei's are REGION:ID, the region the server's own address is in.
     */
    fun isValidID(id: String): Boolean = when (this) {
        hetzner, digitalocean -> id.length in 1..19 && id.all { it in '0'..'9' }
        vultr -> vultrID.matches(id)
        tencent, alibaba, huawei -> regionAndID(id) != null
        lightsail -> id.isNotEmpty()
    }

    /** A keyed provider's REGION:ID as its two parts, when each is of the shape the provider gives it; else null. */
    fun regionAndID(id: String): Pair<String, String>? {
        if (!isKeyed) return null
        val at = id.indexOf(':')
        if (at < 0) return null
        val region = id.substring(0, at)
        val rest = id.substring(at + 1)
        val ok = when (this) {
            tencent -> tencentID.matches(rest)
            alibaba -> alibabaID.matches(rest)
            else -> vultrID.matches(rest)
        }
        return if (isKeyedRegion(region) && ok) Pair(region, rest) else null
    }

    /** The server's page in the provider's console, as vpn-sync cloud console and aws console give it. */
    fun consoleURL(id: String?, region: String?): String? = when (this) {
        lightsail -> if (region != null && isValidRegion(region)) "https://$region.console.aws.amazon.com/lightsail/webapp/home/instances" else null
        hetzner -> "https://console.hetzner.com/projects"
        digitalocean -> id?.takeIf { isValidID(it) }?.let { "https://cloud.digitalocean.com/droplets/$it" }
        vultr -> id?.takeIf { isValidID(it) }?.let { "https://my.vultr.com/subs/?id=$it" }
        tencent -> "https://console.tencentcloud.com/lighthouse/instance/index"
        alibaba -> id?.let { regionAndID(it) }?.let { (r, i) -> "https://swasnext.console.alibabacloud.com/servers/$r/$i" }
        // (the site for mainland China has its own console; which site the key's account is on shows in its regions)
        huawei -> if (id?.let { regionAndID(it) }?.first?.startsWith("cn-") == true) "https://console.huaweicloud.com/" else "https://console-intl.huaweicloud.com/"
    }

    companion object {
        private val vultrID = Regex("^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$")
        private val tencentID = Regex("^lhins-[0-9a-z]{6,16}$")
        private val alibabaID = Regex("^[0-9a-f]{32}$")
        private val keyedRegion = Regex("^[a-z]{2,4}-[a-z0-9]{2,20}(-[a-z0-9]{1,12}){0,2}$")

        /** The ones with an API token or key pair (Lightsail has an AWS key). */
        val withTokens: List<CloudProvider> = listOf(hetzner, digitalocean, vultr, tencent, alibaba, huawei)

        /** A region of Tencent, Alibaba or Huawei, as vpn-sync's prov_region_ok: it goes into a host name and a header. */
        fun isKeyedRegion(region: String): Boolean = keyedRegion.matches(region)

        /**
         * The provider of a server, from its settings as vpn-sync reads them: PROVIDER with a good PROVIDER_ID, else
         * Lightsail when it has a region (as before there were others), else none.
         */
        fun of(provider: String?, id: String?, region: String?): CloudProvider? {
            val p = provider?.let { name -> entries.firstOrNull { it.name == name } }
            if (p != null && p != lightsail && id != null && p.isValidID(id)) return p
            if (!region.isNullOrEmpty()) return lightsail
            return null
        }

        /** AWS region names are ASCII letters, digits and hyphens (e.g. "ap-northeast-1"). */
        fun isValidRegion(region: String): Boolean =
            region.isNotEmpty() && region.all { (it in 'a'..'z') || (it in 'A'..'Z') || (it in '0'..'9') || it == '-' }
    }
}

/** A server's state at its provider: running, stopped, stopping, pending (or the provider's own word), and its address. */
data class CloudInstance(
    val state: String,
    val ip: String?,
    /** Its address stays across a stop and start: a static IP on Lightsail, always on the others. */
    val staticIP: Boolean,
) {
    val isRunning: Boolean get() = state == "running"
    val isDown: Boolean get() = state == "stopped" || state == "stopping"
    val label: String get() = when (state) {
        "stopping" -> tr("stopping…")
        "pending" -> tr("starting…")
        "running" -> tr("running")
        "stopped" -> tr("stopped")
        "unknown" -> tr("unknown")
        else -> state
    }
}

/** One firewall of the provider in front of a server. */
data class CloudFirewall(
    val id: String,
    val name: String,
    /** The other servers it guards (their names at the provider, else their ids). Empty: only this one. */
    val others: List<String>,
    /** Its rules that let TCP or UDP in (each rule's `firewall` is this id). */
    val rules: List<PortRule>,
)

/** What the app asks of a server's provider. */
interface CloudServer {
    val provider: CloudProvider
    suspend fun state(): CloudInstance
    /** Shuts it down: gently where the provider can (Vultr's API has only a hard stop). */
    suspend fun stop()
    suspend fun start()
    /** This month's data against the plan's allowance; null when the provider has none for it. */
    suspend fun allowance(now: Instant = Instant.now()): DataAllowance?
    /** The provider's firewalls in front of it, with their rules that let TCP or UDP in. Empty: none guards it. */
    suspend fun firewalls(): List<CloudFirewall>
    /**
     * Lets the rule's sources reach its port (or range) in that firewall: a rule put back after a stop as it was, a new
     * one as FirewallPlan.newRule makes it; a rule with no sources at all, everyone. Hetzner, Vultr, Tencent and Alibaba
     * keep `note` with the rule ("VPN Sync: WireGuard"), which is how a rule VPN Sync added is known again; Lightsail
     * and DigitalOcean have no room for it.
     */
    suspend fun open(rule: PortRule, firewall: CloudFirewall, note: String)
    /** Takes that rule (as firewalls() gave it) away. */
    suspend fun close(rule: PortRule, firewall: CloudFirewall)
}

object CloudServers {
    /**
     * The server at its provider, when there is what it takes: the provider's id for it and the provider's token (for
     * Lightsail the region, the instance's name and the AWS key; for Tencent and Alibaba the key pair as "KEYID:SECRET").
     * Null otherwise.
     */
    fun make(provider: CloudProvider, id: String?, region: String?, aws: AWSKey?, token: String?,
             transport: CloudTransport = KtorTransport()): CloudServer? {
        if (provider == CloudProvider.lightsail) {
            if (id.isNullOrEmpty() || region == null || !CloudProvider.isValidRegion(region) || aws == null) return null
            return LightsailServer(id, region, aws, transport)
        }
        if (id == null || !provider.isValidID(id) || token.isNullOrEmpty()) return null
        return when (provider) {
            CloudProvider.hetzner -> HetznerServer(id, token, transport)
            CloudProvider.digitalocean -> DigitalOceanServer(id, token, transport)
            CloudProvider.vultr -> VultrServer(id, token, transport)
            CloudProvider.tencent -> APIKeyPair.parse(token)?.let { TencentServer(id, it, transport) }
            CloudProvider.alibaba -> APIKeyPair.parse(token)?.let { AlibabaServer(id, it, transport) }
            else -> APIKeyPair.parse(token)?.let { HuaweiServer(id, it, transport) }
        }
    }
}

// what may be changed in a firewall

/** A rule that may be taken away, and the firewall it is in. */
data class ClosableRule(val firewall: CloudFirewall, val rule: PortRule)

/**
 * The same care vpn-sync takes in a provider's firewall, for the app: only a rule VPN Sync added is ever taken
 * away, never one in a firewall that guards other servers too (the Mac asks about those first; the phone leaves them
 * alone), and a server with no firewall at its provider gets none.
 */
object FirewallPlan {
    /**
     * The rules for exactly this port that may be taken away while the server is stopped, and the firewalls they are in
     * (a stop saves each, and a start puts each back as it was). On Lightsail the rule for exactly that port (one
     * firewall per instance, as the iPhone always did); on Hetzner, Vultr, Tencent and Alibaba every one VPN Sync added
     * (Tencent's and Alibaba's firewall is the server's own, and guards no other), in a firewall
     * that guards no other server, and whose sources are addresses (a Vultr rule for "cloudflare" or a load balancer
     * couldn't be put back as it was); on DigitalOcean none, as its rules don't say who added them (the Mac keeps a note
     * of those it added; the phone can't see it).
     */
    fun closable(p: ServerPort, provider: CloudProvider, fws: List<CloudFirewall>): List<ClosableRule> = when (provider) {
        CloudProvider.lightsail -> {
            var out = emptyList<ClosableRule>()
            for (f in fws) {
                val r = f.rules.firstOrNull { it.isExactly(p) }
                if (r != null) { out = listOf(ClosableRule(f, r)); break }
            }
            out
        }
        CloudProvider.digitalocean -> emptyList()
        CloudProvider.hetzner, CloudProvider.vultr, CloudProvider.tencent, CloudProvider.alibaba, CloudProvider.huawei -> {
            val out = mutableListOf<ClosableRule>()
            for (f in fws) {
                if (f.others.isNotEmpty()) continue
                for (r in f.rules) {
                    if (r.isExactly(p) && r.ours == true && !((r.cidrs ?: emptyList()) + (r.ipv6Cidrs ?: emptyList())).any { it.startsWith("source:") }) {
                        out.add(ClosableRule(f, r))
                    }
                }
            }
            out
        }
    }

    sealed class Opening {
        /** a rule lets everyone in over IPv4 already */
        object Allowed : Opening()
        /** no firewall of the provider guards the server: nothing to open */
        object NoFirewall : Opening()
        /** a rule for it goes into this firewall, which guards only this server */
        data class Into(val firewall: CloudFirewall) : Opening()
        /** only firewalls that guard other servers too are there: left alone (named, for the message) */
        data class Shared(val firewall: CloudFirewall) : Opening()
        /**
         * a rule in this firewall for exactly this port lets only some sources in: the owner narrowed it, so it is left
         * as it is (not widened, nor another rule added next to it)
         */
        data class Restricted(val firewall: CloudFirewall) : Opening()
    }

    /**
     * Where a rule that lets the port in goes. A rule open to a few sources that covers the port as part of a wider
     * range says nothing about this port, and one open to all of IPv6 only doesn't let IPv4 in: neither counts.
     */
    fun opening(p: ServerPort, fws: List<CloudFirewall>): Opening {
        if (fws.isEmpty()) return Opening.NoFirewall
        if (fws.any { f -> f.rules.any { it.admits(p) } }) return Opening.Allowed
        fws.firstOrNull { f -> f.rules.any { narrowed(it, p) } }?.let { return Opening.Restricted(it) }
        fws.firstOrNull { it.others.isEmpty() }?.let { return Opening.Into(it) }
        return Opening.Shared(fws[0])
    }

    /**
     * A rule for exactly that port that doesn't let all of IPv4 in, other than one for all of IPv6 and nothing of IPv4
     * (that one only lacks its IPv4 half).
     */
    fun narrowed(r: PortRule, p: ServerPort): Boolean {
        if (!r.isExactly(p) || r.firewall == "lightsail" || r.letsAllIPv4In) return false
        return !((r.cidrs ?: emptyList()).isEmpty() && r.letsAllIPv6In)
    }

    /**
     * The rule opening(…) puts into `f` for the port: on Lightsail open to the same kinds of sources as its other rules
     * (as before); elsewhere to all of IPv4 and IPv6, but IPv4 only where a rule already lets all of IPv6 in to it.
     */
    fun newRule(p: ServerPort, provider: CloudProvider, fws: List<CloudFirewall>, into: CloudFirewall): PortRule {
        if (provider == CloudProvider.lightsail) return PortRule.opening(p, into.rules)
        // (Tencent and Alibaba take 0.0.0.0/0 for everyone, IPv4 and IPv6 alike: one rule says both)
        if (provider == CloudProvider.tencent || provider == CloudProvider.alibaba) {
            return PortRule(fromPort = p.port, toPort = p.endPort, protocol = p.proto, cidrs = listOf("0.0.0.0/0"), ipv6Cidrs = listOf("::/0"))
        }
        val v6 = fws.any { f -> f.rules.any { it.covers(p) && it.letsAllIPv6In } }
        return PortRule(fromPort = p.port, toPort = p.endPort, protocol = p.proto, cidrs = listOf("0.0.0.0/0"),
            ipv6Cidrs = if (v6) emptyList() else listOf("::/0"))
    }

    /**
     * What of a rule a stop took away (as it was saved) the firewalls don't let in yet: null when all of it is back, or
     * when no firewall guards the server any more; else the rule with only its sources that are still missing (a stop
     * that took away a Vultr rule's IPv4 half and not its IPv6 half: the IPv4 half).
     */
    fun missing(saved: PortRule, fws: List<CloudFirewall>): PortRule? {
        if (fws.isEmpty()) return null
        val covering = fws.flatMap { it.rules }.filter { r ->
            (r.protocol == saved.protocol || r.protocol == "all") && r.fromPort <= saved.fromPort && saved.toPort <= r.toPort
        }
        val v4 = saved.cidrs ?: emptyList()
        val v6 = saved.ipv6Cidrs ?: emptyList()
        if (v4.isEmpty() && v6.isEmpty()) return if (covering.isEmpty()) saved else null
        val lack4 = v4.filter { s -> covering.none { r -> r.letsAllIPv4In || (r.cidrs ?: emptyList()).contains(s) } }
        val lack6 = v6.filter { s -> covering.none { r -> r.letsAllIPv6In || (r.ipv6Cidrs ?: emptyList()).contains(s) } }
        if (lack4.isEmpty() && lack6.isEmpty()) return null
        return saved.copy(cidrs = lack4, ipv6Cidrs = lack6)
    }

    /** The port can't get in from everyone: a firewall guards the server and none of its rules lets all of IPv4 in to it. */
    fun isClosed(p: ServerPort, fws: List<CloudFirewall>): Boolean =
        fws.isNotEmpty() && fws.none { f -> f.rules.any { it.admits(p) } }

    /**
     * The sources a rule lets in, as the app names them ("203.0.113.4/32, cloudflare"); null when there are more
     * than three, or none it can name (a DigitalOcean rule for tags or droplets).
     */
    fun sources(r: PortRule): String? {
        val all = ((r.cidrs ?: emptyList()) + (r.ipv6Cidrs ?: emptyList())).map { if (it.startsWith("source:")) it.drop(7) else it }
        return if (all.isEmpty() || all.size > 3) null else all.joinToString(listSep)
    }

    /** "VPN Sync: WireGuard": what a rule VPN Sync adds says about itself (as vpn-sync's fw_vpn_label). */
    fun note(vpn: String): String {
        val name = when (vpn) {
            "openvpn" -> "OpenVPN"
            "wireguard" -> "WireGuard"
            "reality" -> "Reality"
            "ssh2" -> "second SSH port"
            "home" -> "Reach Home"
            "relay" -> "Two Servers in a Row"
            else -> AddonNames.get(vpn) ?: vpn
        }
        return "VPN Sync: $name"
    }

    /** A rule written by VPN Sync says so at its start. */
    fun isOurs(note: String?): Boolean = (note ?: "").startsWith("VPN Sync")
}

// errors

sealed class CloudError : Exception() {
    /** 401: a wrong token or a deleted one (Vultr: or this device's address isn't in the key's access control) */
    data class Refused(val provider: CloudProvider) : CloudError()
    /** 403: the token may not do this */
    data class NotAllowed(val provider: CloudProvider, val why: String) : CloudError()
    data class NotFound(val provider: CloudProvider, val what: String) : CloudError()
    /** 429, still after waiting */
    data class RateLimited(val provider: CloudProvider) : CloudError()
    /** anything else: the provider's message, or the HTTP status */
    data class Api(val provider: CloudProvider, val msg: String) : CloudError()
    /** an answer that isn't what the provider's documentation says */
    data class Unreadable(val provider: CloudProvider) : CloudError()

    val errorDescription: String get() = when (this) {
        is Refused ->
            if (provider == CloudProvider.vultr) tr("Vultr refused the API key: a wrong key, or this device's address isn't in the key's access control.")
            else if (provider.isKeyed) tr("%@ refused the key: a wrong one, or deleted.", provider.label)
            else tr("%@ refused the token: a wrong one, or deleted.", provider.label)
        is NotAllowed ->
            if (provider.isKeyed) tr("%@: the key isn't allowed to do this (%@). VPN Sync on the Mac says what it needs: Settings → Cloud.", provider.label, why)
            else tr("%@: the token isn't allowed to do this (%@). VPN Sync on the Mac says what it needs: Settings → Cloud.", provider.label, why)
        is NotFound -> tr("%@: not found (%@).", provider.label, what)
        is RateLimited -> tr("%@ is busy (its rate limit was reached). Try again in a few minutes.", provider.label)
        is Api -> "${provider.label}: $msg"
        is Unreadable -> tr("%@ answered in a way VPN Sync doesn't understand.", provider.label)
    }

    override val message: String get() = errorDescription
}

// requests

/** A request as the providers' APIs take it: a method, an address, headers, perhaps a JSON body. */
class CloudRequest(val method: String, val url: String, val headers: Map<String, String>, val body: ByteArray?, val timeoutSeconds: Double)

/** An answer: its status, body and headers (names in lower case). */
class CloudResponse(val status: Int, val body: ByteArray, headers: Map<String, String> = emptyMap()) {
    val headers: Map<String, String> = headers.mapKeys { it.key.lowercase() }
    fun header(name: String): String? = headers[name.lowercase()]
}

/** How a request is sent: Ktor in the apps, a stand-in in the tests. */
interface CloudTransport {
    suspend fun send(request: CloudRequest): CloudResponse
}

class KtorTransport : CloudTransport {
    override suspend fun send(request: CloudRequest): CloudResponse {
        val r = client.request(request.url) {
            method = HttpMethod.parse(request.method)
            timeout { requestTimeoutMillis = (request.timeoutSeconds * 1000).toLong() }
            var type: String? = null
            for ((k, v) in request.headers) { if (k.equals("content-type", true)) type = v else header(k, v) }
            request.body?.let { setBody(ByteArrayContent(it, ContentType.parse(type ?: "application/octet-stream"))) }
            // (a request with no body that is signed with its Content-Type, Huawei's GET and DELETE, sends it all the same)
            if (request.body == null && type != null) contentType(ContentType.parse(type))
        }
        val headers = HashMap<String, String>()
        for (name in r.headers.names()) r.headers[name]?.let { headers[name] = it }
        return CloudResponse(r.status.value, r.bodyAsBytes(), headers)
    }

    companion object {
        private val client: HttpClient by lazy { HttpClient(OkHttp) { install(HttpTimeout) } }
    }
}

/** One JSON API of a provider, with a bearer token (Hetzner, DigitalOcean and Vultr all take one). */
class CloudHTTP(
    val provider: CloudProvider,
    val base: String,
    val token: String,
    val transport: CloudTransport,
    /** Seconds to wait before asking again after a 429 (twice: this, then twice this). The tests make it 0. */
    val retryWait: Double = 2.0,
) {
    /** The answer's JSON (an empty object for an empty answer). `path` begins with / and may have a query. */
    suspend fun call(method: String, path: String, body: JsonObject? = null): JsonObject {
        val url = base + path
        try { URI(url) } catch (e: Exception) { throw CloudError.Unreadable(provider) }
        val headers = linkedMapOf("Accept" to "application/json", "Authorization" to "Bearer $token")
        var bytes: ByteArray? = null
        if (body != null) {
            bytes = body.toString().toByteArray()
            headers["Content-Type"] = "application/json"
        }
        val req = CloudRequest(method, url, headers, bytes, 30.0)
        var tries = 0
        while (true) {
            val resp = transport.send(req)
            val code = resp.status
            if (code in 200..299) {
                if (resp.body.isEmpty()) return JsonObject(emptyMap())
                return parseObject(resp.body) ?: throw CloudError.Unreadable(provider)
            }
            if (code == 429 && tries < 2) {
                tries++
                if (retryWait > 0) {
                    val wait = retryAfter(resp) ?: (retryWait * tries)
                    delay((wait * 1000).toLong())
                }
                continue
            }
            val msg = message(resp.body) ?: "HTTP $code"
            throw when (code) {
                401 -> CloudError.Refused(provider)
                403 -> CloudError.NotAllowed(provider, msg)
                404 -> CloudError.NotFound(provider, msg)
                429 -> CloudError.RateLimited(provider)
                else -> CloudError.Api(provider, msg)
            }
        }
    }

    companion object {
        /** Parses an integer Retry-After header (seconds), clamped to 0...60 s. */
        fun retryAfter(resp: CloudResponse): Double? {
            val raw = resp.header("Retry-After")?.trim { it == ' ' || it == '\t' } ?: return null
            val secs = raw.toDoubleOrNull() ?: return null
            if (secs < 0) return null
            return minOf(maxOf(secs, 0.0), 60.0)
        }

        /**
         * The error's message in each provider's way: Hetzner {"error": {"message"}}, Vultr {"error": "…"},
         * DigitalOcean {"message"}. One line, 200 characters at most.
         */
        fun message(data: ByteArray): String? {
            val j = parseObject(data) ?: return null
            val e = j["error"]
            val m = (if (e is JsonObject) e["message"].str else e.str ?: j["message"].str) ?: return null
            val line = m.split(Regex("\\s+")).filter { it.isNotEmpty() }.joinToString(" ")
            return if (line.isEmpty()) null else line.take(200)
        }

        internal fun parseObject(data: ByteArray): JsonObject? =
            try { Json.parseToJsonElement(data.decodeToString()) as? JsonObject } catch (e: Exception) { null }
    }
}
