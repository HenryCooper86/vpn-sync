package local.vpnsync.store

import local.vpnsync.cloud.CloudRequest
import local.vpnsync.cloud.CloudResponse
import local.vpnsync.cloud.CloudTransport

/** An instance's firewall: keeps its rules as "udp 51831", and what was asked of it. */
internal class Lightsail : CloudTransport {
    val rules = mutableSetOf<String>()
    var asked = mutableListOf<String>()
    override suspend fun send(request: CloudRequest): CloudResponse {
        val action = request.headers.entries.first { it.key.equals("x-amz-target", true) }.value.substringAfter('.')
        val body = request.body?.decodeToString().orEmpty()
        fun field(name: String) = Regex("\"$name\":\"?([a-z0-9]+)").find(body)?.groupValues?.get(1)
        val rule = "${field("protocol")} ${field("fromPort")}"
        when (action) {
            "OpenInstancePublicPorts" -> { rules += rule; asked += "open $rule" }
            "CloseInstancePublicPorts" -> { rules -= rule; asked += "close $rule" }
        }
        val states = rules.joinToString(",") {
            val (proto, port) = it.split(" ")
            """{"fromPort":$port,"toPort":$port,"protocol":"$proto","state":"open","cidrs":["0.0.0.0/0"],"ipv6Cidrs":[],"cidrListAliases":[]}"""
        }
        return CloudResponse(200, """{"portStates":[$states]}""".toByteArray())
    }
}
