package local.vpnsync.ssh

import java.net.ConnectException
import java.net.UnknownHostException
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertIs
import local.vpnsync.Strings
import local.vpnsync.model.ModelTest
import local.vpnsync.model.SSHError

/** What a person reads when the connection can't be made, in their language, whenever they asked for it. */
class SSHErrorsTest : ModelTest() {
    @Test fun anAddressThatWasNotFound() {
        val e = SSHConnection.Checks().explain(UnknownHostException("vpn.exmaple.com"))
        assertEquals(SSHError.AddressNotFound, e)
        assertEquals("The address wasn't found. Check it, and your internet.", e.message)
        assertEquals(SSHError.Closed, SSHConnection.Checks().explain(java.io.EOFException()), "other failures still say closed")
    }

    @Test fun aPortNobodyListensOn() {
        val java = ConnectException("failed to connect to /203.0.113.9 (port 22) from /10.0.0.5 (port 40000) after 15000ms: isConnected failed: ECONNREFUSED (Connection refused)")
        val e = SSHConnection.Checks().explain(java)
        assertIs<ConnectException>(e, "the dialer and its callers know it as one")
        assertEquals("The server refused the connection. Check the SSH port, and that the server is running.", e.message)
        assertEquals(java, e.cause)
    }

    /** Android says "no network" with a ConnectException too: that isn't the server refusing. */
    @Test fun noNetworkIsNotARefusal() {
        val java = ConnectException("failed to connect to /203.0.113.9 (port 22) after 15000ms: connect failed: ENETUNREACH (Network is unreachable)")
        assertEquals<Throwable>(java, SSHConnection.Checks().explain(java))
    }

    /** The errors are one object each for the life of the app: their words follow the language at the time. */
    @Test fun wordsFollowTheLanguage() {
        Strings.use(mapOf(
            "The connection closed." to "连接已关闭。", "The address wasn't found. Check it, and your internet." to "找不到这个地址。请检查地址和网络。",
            "The server refused the connection. Check the SSH port, and that the server is running." to "服务器拒绝了连接。请检查 SSH 端口，并确认服务器在运行。"))
        try {
            assertEquals("The connection closed.", SSHError.Closed.message)
            Strings.language = Strings.Language.Chinese
            assertEquals("连接已关闭。", SSHError.Closed.message)
            assertEquals("找不到这个地址。请检查地址和网络。", SSHError.AddressNotFound.message)
            assertEquals("服务器拒绝了连接。请检查 SSH 端口，并确认服务器在运行。", ConnectionRefused(ConnectException()).message)
        } finally { Strings.use(emptyMap()) }
    }
}
