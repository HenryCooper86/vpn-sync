package local.vpnsync.cloud

import com.sun.net.httpserver.HttpsConfigurator
import com.sun.net.httpserver.HttpsServer
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.IOException
import java.net.InetSocketAddress
import java.nio.file.Files
import java.security.KeyStore
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import javax.net.ssl.HttpsURLConnection
import javax.net.ssl.KeyManagerFactory
import javax.net.ssl.SSLContext
import javax.net.ssl.TrustManagerFactory
import kotlin.test.AfterTest
import kotlin.test.BeforeTest
import kotlin.test.Test
import kotlin.test.assertContentEquals
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertTrue
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout

/**
 * The real download, against a local HTTPS server with a certificate made for the test (trusted only while it runs):
 * the body as it comes, the size cap, redirects (to HTTPS only) and a Cancel that stops a read that hangs.
 */
class HttpsDownloadsTest {
    private val tmp: File = Files.createTempDirectory("downloads-test").toFile()
    private lateinit var server: HttpsServer
    private val savedFactory = HttpsURLConnection.getDefaultSSLSocketFactory()
    private val body = ByteArray(1_000_000) { (it % 253).toByte() }
    private val hang = CountDownLatch(1)
    private var base = ""

    @BeforeTest fun start() {
        // a certificate for localhost, from the JDK's keytool
        val ks = File(tmp, "ks.p12")
        val keytool = File(System.getProperty("java.home"), "bin/keytool").path
        val p = ProcessBuilder(keytool, "-genkeypair", "-alias", "t", "-keyalg", "EC", "-groupname", "secp256r1", "-dname", "CN=localhost",
            "-ext", "SAN=dns:localhost,ip:127.0.0.1", "-validity", "2", "-storetype", "PKCS12", "-keystore", ks.path,
            "-storepass", "testpass", "-keypass", "testpass").redirectErrorStream(true).start()
        p.inputStream.readBytes()
        check(p.waitFor() == 0) { "keytool failed" }
        val store = KeyStore.getInstance("PKCS12").apply { ks.inputStream().use { load(it, "testpass".toCharArray()) } }
        val kmf = KeyManagerFactory.getInstance(KeyManagerFactory.getDefaultAlgorithm()).apply { init(store, "testpass".toCharArray()) }
        val tmf = TrustManagerFactory.getInstance(TrustManagerFactory.getDefaultAlgorithm()).apply { init(store) }
        val ssl = SSLContext.getInstance("TLS").apply { init(kmf.keyManagers, tmf.trustManagers, null) }
        HttpsURLConnection.setDefaultSSLSocketFactory(ssl.socketFactory)

        server = HttpsServer.create(InetSocketAddress("127.0.0.1", 0), 0)
        server.httpsConfigurator = HttpsConfigurator(ssl)
        base = "https://localhost:${server.address.port}"
        server.createContext("/") { x ->
            val path = x.requestURI.path
            when {
                path == "/file" -> { x.sendResponseHeaders(200, body.size.toLong()); x.responseBody.use { it.write(body) } }
                path == "/chunked" -> { x.sendResponseHeaders(200, 0); x.responseBody.use { it.write(body) } }
                path == "/missing" -> { x.sendResponseHeaders(404, -1); x.close() }
                path == "/to-file" -> { x.responseHeaders.add("Location", "/file"); x.sendResponseHeaders(302, -1); x.close() }
                path == "/to-plain" -> { x.responseHeaders.add("Location", "http://localhost:${server.address.port}/file"); x.sendResponseHeaders(302, -1); x.close() }
                path == "/loop" -> { x.responseHeaders.add("Location", "/loop"); x.sendResponseHeaders(307, -1); x.close() }
                path == "/agent" -> { val ua = x.requestHeaders.getFirst("User-Agent").orEmpty().toByteArray(); x.sendResponseHeaders(200, ua.size.toLong()); x.responseBody.use { it.write(ua) } }
                path == "/hangs" -> {
                    x.sendResponseHeaders(200, body.size.toLong())
                    x.responseBody.write(body, 0, 100_000); x.responseBody.flush()
                    hang.await(20, TimeUnit.SECONDS)
                    runCatching { x.close() }
                }
                else -> { x.sendResponseHeaders(500, -1); x.close() }
            }
        }
        server.executor = java.util.concurrent.Executors.newCachedThreadPool()
        server.start()
    }

    @AfterTest fun stop() {
        hang.countDown()
        server.stop(0)
        HttpsURLConnection.setDefaultSSLSocketFactory(savedFactory)
        tmp.deleteRecursively()
    }

    private val d = HttpsDownloads()

    @Test fun theBodyAsItComes() = runBlocking {
        val out = ByteArrayOutputStream()
        var last = 0L to (null as Long?)
        assertEquals(200, d.get("$base/file", out, 2_000_000) { done, total -> last = done to total })
        assertContentEquals(body, out.toByteArray())
        assertEquals(body.size.toLong() to body.size.toLong(), last)
        // without a size given
        val chunked = ByteArrayOutputStream()
        assertEquals(200, d.get("$base/chunked", chunked, 2_000_000))
        assertContentEquals(body, chunked.toByteArray())
    }

    @Test fun onlyAPlainUserAgent() = runBlocking {
        val out = ByteArrayOutputStream()
        d.get("$base/agent", out, 1000)
        assertEquals("VPN Sync", out.toString())
    }

    @Test fun aStatusIsGivenBack() = runBlocking {
        val out = ByteArrayOutputStream()
        assertEquals(404, d.get("$base/missing", out, 1000))
        assertEquals(0, out.size())
    }

    @Test fun moreThanAskedForIsRefused() = runBlocking<Unit> {
        assertFailsWith<TooLarge> { d.get("$base/file", ByteArrayOutputStream(), 999_999) }
        assertFailsWith<TooLarge> { d.get("$base/chunked", ByteArrayOutputStream(), 999_999) }
    }

    @Test fun redirectsToHttpsOnly() = runBlocking<Unit> {
        val out = ByteArrayOutputStream()
        assertEquals(200, d.get("$base/to-file", out, 2_000_000))
        assertContentEquals(body, out.toByteArray())
        assertFailsWith<IOException> { d.get("$base/to-plain", ByteArrayOutputStream(), 2_000_000) }
        assertFailsWith<IOException> { d.get("$base/loop", ByteArrayOutputStream(), 2_000_000) }
        assertFailsWith<IOException> { d.get("http://localhost:${server.address.port}/file", ByteArrayOutputStream(), 2_000_000) }
    }

    @Test fun cancelStopsAReadThatHangs() = runBlocking {
        var got = 0L
        val started = System.nanoTime()
        val job = launch(Dispatchers.Default) {
            runCatching { d.get("$base/hangs", ByteArrayOutputStream(), 2_000_000) { done, _ -> got = done } }
        }
        withTimeout(10_000) { while (got < 100_000) kotlinx.coroutines.delay(20) }
        job.cancel()
        withTimeout(5_000) { job.join() }
        // (well before the 30 seconds a read waits)
        assertTrue((System.nanoTime() - started) / 1_000_000 < 15_000)
    }
}
