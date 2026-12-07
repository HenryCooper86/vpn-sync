package local.vpnsync.cloud

import com.sun.net.httpserver.HttpServer
import java.net.InetSocketAddress
import java.time.Instant
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertTrue
import kotlinx.coroutines.runBlocking
import local.vpnsync.model.ModelTest

/** Port of lightsailAndRetryTests() in tests/test_shared.swift, with AWS's own SigV4 test vectors. */
class LightsailTest : ModelTest() {
    private class LightsailStub(val responses: Map<String, Pair<Int, String>>) : CloudTransport {
        val targets = mutableListOf<String>()
        val auths = mutableListOf<String>()
        val requests = mutableListOf<CloudRequest>()
        override suspend fun send(request: CloudRequest): CloudResponse {
            val target = request.headers["x-amz-target"] ?: ""
            targets.add(target); auths.add(request.headers["Authorization"] ?: ""); requests.add(request)
            val (code, body) = responses[target] ?: Pair(404, "{}")
            return CloudResponse(code, body.toByteArray())
        }
    }

    private val key = AWSKey("AKIAIOSFODNN7EXAMPLE", "wJalrXUtnFEMI/K7MDENG/bPxRfiCYEXAMPLEKEY")
    private val d = Instant.ofEpochSecond(1_700_000_000)

    @Test fun sigV4() {
        check("SigV4 amzDate UTC format", SigV4.amzDate(d), "20231114T221320Z")
        val auth = SigV4.authorization("POST", "/", "", mapOf("host" to "lightsail.ap-northeast-1.amazonaws.com", "x-amz-date" to "20231114T221320Z"),
            "{}".toByteArray(), "ap-northeast-1", "lightsail", "20231114T221320Z", key)
        check("SigV4 auth header format", auth.startsWith("AWS4-HMAC-SHA256 Credential=AKIAIOSFODNN7EXAMPLE/20231114/ap-northeast-1/lightsail/aws4_request, SignedHeaders=host;x-amz-date, Signature="), true)
    }

    /** AWS's published test suite (get-vanilla and get-vanilla-query: docs.aws.amazon.com, Signature Version 4 test suite). */
    @Test fun awsPublishedVectors() {
        val k = AWSKey("AKIDEXAMPLE", "wJalrXUtnFEMI/K7MDENG+bPxRfiCYEXAMPLEKEY")
        check("get-vanilla", SigV4.authorization("GET", "/", "", mapOf("Host" to "example.amazonaws.com", "X-Amz-Date" to "20150830T123600Z"),
            ByteArray(0), "us-east-1", "service", "20150830T123600Z", k),
            "AWS4-HMAC-SHA256 Credential=AKIDEXAMPLE/20150830/us-east-1/service/aws4_request, SignedHeaders=host;x-amz-date, " +
                "Signature=5fa00fa31553b73ebf1942676e86291e8372ff2a2260956d9b8aae1d763fbf31")
        check("get-vanilla-query", SigV4.authorization("GET", "/", "Param1=value1&Param2=value2", mapOf("Host" to "example.amazonaws.com", "X-Amz-Date" to "20150830T123600Z"),
            ByteArray(0), "us-east-1", "service", "20150830T123600Z", k),
            "AWS4-HMAC-SHA256 Credential=AKIDEXAMPLE/20150830/us-east-1/service/aws4_request, SignedHeaders=host;x-amz-date, " +
                "Signature=b97d918cfa904a5beff61c982a1b6f458b799221646efd99d3219ec94cdf2500")
        check("sha256 of nothing", SigV4.sha256(ByteArray(0)), "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")
    }

    /** The shape Lightsail's calls have (a body, four headers), against a signature worked out apart from this code (Python's hmac and hashlib). */
    @Test fun lightsailShapeAgainstPython() {
        val sig = SigV4.authorization("POST", "/", "", mapOf("content-type" to "application/x-amz-json-1.1", "host" to "lightsail.ap-northeast-1.amazonaws.com",
            "x-amz-date" to "20231114T221320Z", "x-amz-target" to "Lightsail_20161128.GetInstance"),
            """{"instanceName":"tokyo"}""".toByteArray(), "ap-northeast-1", "lightsail", "20231114T221320Z", key)
        check("a Lightsail request", sig, "AWS4-HMAC-SHA256 Credential=AKIAIOSFODNN7EXAMPLE/20231114/ap-northeast-1/lightsail/aws4_request, " +
            "SignedHeaders=content-type;host;x-amz-date;x-amz-target, Signature=8d82ba612217f783b6e61337e44a265beef5a156a2085b7e2d60bba8fbc01f2d")
    }

    @Test fun lightsailServer() {
        val stub = LightsailStub(mapOf(
            "Lightsail_20161128.GetInstance" to (200 to """{"instance":{"state":{"name":"running"},"publicIpAddress":"203.0.113.5","isStaticIp":true,"networking":{"monthlyTransfer":{"gbPerMonthAllocated":1000}}}}"""),
            "Lightsail_20161128.GetInstancePortStates" to (200 to """{"portStates":[{"fromPort":443,"toPort":443,"protocol":"tcp","state":"open","cidrs":["0.0.0.0/0"]},{"fromPort":20000,"toPort":50000,"protocol":"udp","state":"open","cidrs":["0.0.0.0/0"]},{"fromPort":8,"toPort":8,"protocol":"tcp","state":"closed"}]}"""),
            "Lightsail_20161128.StopInstance" to (200 to "{}"),
            "Lightsail_20161128.StartInstance" to (200 to "{}"),
            "Lightsail_20161128.OpenInstancePublicPorts" to (200 to "{}"),
            "Lightsail_20161128.CloseInstancePublicPorts" to (200 to "{}"),
            "Lightsail_20161128.GetInstanceMetricData" to (200 to """{"metricData":[{"timestamp":1700000000,"sum":1073741824}]}""")))
        val srv = CloudServers.make(CloudProvider.lightsail, "tokyo", "ap-northeast-1", key, null, stub)!!
        check("LightsailServer state via transport", ok(go { srv.state() }), CloudInstance("running", "203.0.113.5", true))
        val fws = ok(go { srv.firewalls() }) ?: emptyList()
        check("LightsailServer firewalls count", fws.first().rules.size, 2)
        check("LightsailServer firewall", listOf(fws.first().id, fws.first().name, fws.first().others, fws.first().rules.map { it.firewall }),
            listOf<Any>("lightsail", "Lightsail", emptyList<String>(), listOf("lightsail", "lightsail")))
        val allow = ok(go { srv.allowance(d) })
        check("LightsailServer allowance GB & used", listOf(allow?.allowanceGB, allow?.used), listOf(1000.0, 2 * 1_073_741_824L))
        ok(go { srv.stop(); srv.start() })
        check("LightsailServer signed all requests", stub.auths.all { it.startsWith("AWS4-HMAC-SHA256 ") }, true)
        // what is sent: a POST of JSON to the region's host, with the headers that were signed, but not Host
        val first = stub.requests.first()
        check("request address", first.url, "https://lightsail.ap-northeast-1.amazonaws.com/")
        check("request shape", listOf(first.method, first.headers["content-type"], first.headers["x-amz-target"], first.headers.containsKey("host"), first.body?.decodeToString()),
            listOf("POST", "application/x-amz-json-1.1", "Lightsail_20161128.GetInstance", false, """{"instanceName":"tokyo"}"""))
        check("calls", stub.targets, listOf("Lightsail_20161128.GetInstance", "Lightsail_20161128.GetInstancePortStates", "Lightsail_20161128.GetInstance",
            "Lightsail_20161128.GetInstanceMetricData", "Lightsail_20161128.GetInstanceMetricData", "Lightsail_20161128.StopInstance", "Lightsail_20161128.StartInstance"))
        val metric = stub.requests[3].body!!.decodeToString()
        check("metric request", canon(metric), canon("""{"instanceName":"tokyo","metricName":"NetworkIn","period":3600,"unit":"Bytes","statistics":["Sum"],"startTime":1698796800,"endTime":1700000000}"""))

        val fw = fws.first()
        ok(go { srv.open(PortRule(8000, 8100, "udp", listOf("0.0.0.0/0"), listOf("::/0")), fw, "VPN Sync: Reality") })
        ok(go { srv.close(fw.rules[1], fw) })
        check("open sends the rule", canon(stub.requests[stub.requests.size - 2].body!!.decodeToString()),
            canon("""{"instanceName":"tokyo","portInfo":{"fromPort":8000,"toPort":8100,"protocol":"udp","cidrs":["0.0.0.0/0"],"ipv6Cidrs":["::/0"]}}"""))
        check("close sends the port and protocol only", canon(stub.requests.last().body!!.decodeToString()),
            canon("""{"instanceName":"tokyo","portInfo":{"fromPort":20000,"toPort":50000,"protocol":"udp"}}"""))
    }

    @Test fun lightsailErrors() {
        val denied = LightsailStub(mapOf("Lightsail_20161128.StopInstance" to (400 to """{"__type":"AccessDeniedException","message":"User is not authorized"}""")))
        val deniedSrv = CloudServers.make(CloudProvider.lightsail, "tokyo", "ap-northeast-1", key, null, denied)!!
        val e = go { deniedSrv.stop() }.exceptionOrNull()
        check("LightsailServer AccessDenied maps to notAllowed", e, LightsailError.NotAllowed("StopInstance"))
        check("and says so", (e as LightsailError).errorDescription, "This AWS key isn't allowed to call lightsail:StopInstance. Add it to the key's policy (VPN Sync on the Mac: Settings → Cloud).")
        val other = LightsailStub(mapOf("Lightsail_20161128.StopInstance" to (500 to """{"message":"boom"}""")))
        check("another error is Lightsail's own", go { CloudServers.make(CloudProvider.lightsail, "tokyo", "ap-northeast-1", key, null, other)!!.stop() }.exceptionOrNull(), LightsailError.Api("boom"))
        check("with the status when it says nothing", go { CloudServers.make(CloudProvider.lightsail, "tokyo", "ap-northeast-1", key, null,
            LightsailStub(mapOf("Lightsail_20161128.StopInstance" to (503 to "<html>"))))!!.stop() }.exceptionOrNull(), LightsailError.Api("HTTP 503"))
        check("no firewall list is unreadable", err(go { CloudServers.make(CloudProvider.lightsail, "tokyo", "ap-northeast-1", key, null,
            LightsailStub(mapOf("Lightsail_20161128.GetInstancePortStates" to (200 to "{}"))))!!.firewalls() }), CloudError.Unreadable(CloudProvider.lightsail))
        check("no allowance without a plan", ok(go { CloudServers.make(CloudProvider.lightsail, "tokyo", "ap-northeast-1", key, null,
            LightsailStub(mapOf("Lightsail_20161128.GetInstance" to (200 to """{"instance":{}}"""))))!!.allowance(d) }), null)
    }

    @Test fun retryAfter() {
        fun resp(v: String) = CloudResponse(429, ByteArray(0), mapOf("Retry-After" to v))
        check("CloudHTTP.retryAfter parses and clamps", listOf(CloudHTTP.retryAfter(resp("12")), CloudHTTP.retryAfter(resp("999")), CloudHTTP.retryAfter(resp("soon")),
            CloudHTTP.retryAfter(resp(" 5 ")), CloudHTTP.retryAfter(CloudResponse(429, ByteArray(0)))), listOf(12.0, 60.0, null, 5.0, null))
    }

    /** The real transport (Ktor with OkHttp) against a server of this machine's own. */
    @Test fun ktorTransport() {
        val seen = mutableListOf<String>()
        var asked = 0
        val server = HttpServer.create(InetSocketAddress("127.0.0.1", 0), 0)
        server.createContext("/") { x ->
            val body = x.requestBody.readBytes().decodeToString()
            seen.add("${x.requestMethod} ${x.requestURI} auth=${x.requestHeaders.getFirst("Authorization")} type=${x.requestHeaders.getFirst("Content-Type")} body=$body")
            if (x.requestURI.path.endsWith("/busy") && ++asked == 1) {
                x.responseHeaders.add("Retry-After", "0"); x.sendResponseHeaders(429, -1)
            } else {
                val out = if (x.requestMethod == "POST") """{"ok":true}""" else ""
                x.sendResponseHeaders(if (out.isEmpty()) 204 else 201, if (out.isEmpty()) -1 else out.length.toLong())
                if (out.isNotEmpty()) x.responseBody.write(out.toByteArray())
            }
            x.close()
        }
        server.start()
        try {
            val http = CloudHTTP(CloudProvider.hetzner, "http://127.0.0.1:${server.address.port}/v1", "tok_123", KtorTransport(), 0.01)
            runBlocking {
                check("a POST with no body", http.call("POST", "/servers/1/actions/poweron").toString(), """{"ok":true}""")
                check("a DELETE with a body, an empty answer", http.call("DELETE", "/x/rules", jsonObjectOf("a" to 1)).toString(), "{}")
                check("a 429 with Retry-After is asked again", http.call("POST", "/busy").toString(), """{"ok":true}""")
            }
            check("what the server saw", seen, listOf(
                "POST /v1/servers/1/actions/poweron auth=Bearer tok_123 type=null body=",
                "DELETE /v1/x/rules auth=Bearer tok_123 type=application/json body={\"a\":1}",
                "POST /v1/busy auth=Bearer tok_123 type=null body=",
                "POST /v1/busy auth=Bearer tok_123 type=null body="))
        } finally {
            server.stop(0)
        }
        assertTrue(asked == 2)
        assertEquals(4, seen.size)
    }
}
