package app.yuyue.sync

import app.yuyue.library.RemoteClient
import app.yuyue.library.RemoteError
import app.yuyue.library.RemoteSource
import app.yuyue.library.RemoteTlsError
import com.sun.net.httpserver.HttpServer
import com.sun.net.httpserver.HttpsConfigurator
import com.sun.net.httpserver.HttpsServer
import kotlinx.coroutines.runBlocking
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File
import java.net.InetSocketAddress
import java.security.KeyStore
import java.security.cert.X509Certificate
import java.util.concurrent.CopyOnWriteArrayList
import javax.net.ssl.KeyManagerFactory
import javax.net.ssl.SSLContext
import javax.net.ssl.SSLHandshakeException

class WebDAVCheckAndTlsTest {

    private data class Recorded(val method: String, val path: String)

    private data class GeneratedCert(
        val keyStore: KeyStore,
        val password: CharArray,
        val cert: X509Certificate,
        val sha256: String,
    )

    private fun generateSelfSignedCert(cn: String = "127.0.0.1", san: String = "ip:127.0.0.1,dns:localhost"): GeneratedCert {
        val file = File.createTempFile("yuyue-test-cert-", ".p12")
        file.delete()
        val password = "changeit".toCharArray()
        val keytool = File(System.getProperty("java.home"), "bin/keytool").takeIf { it.isFile }?.absolutePath ?: "keytool"
        val proc = ProcessBuilder(
            keytool, "-genkeypair",
            "-alias", "server",
            "-keyalg", "RSA",
            "-keysize", "2048",
            "-validity", "30",
            "-dname", "CN=$cn, O=YuyueTest",
            "-ext", "SAN=$san",
            "-storetype", "PKCS12",
            "-keystore", file.absolutePath,
            "-storepass", String(password),
            "-keypass", String(password),
        ).redirectErrorStream(true).start()
        val out = proc.inputStream.bufferedReader().readText()
        val exit = proc.waitFor()
        assertEquals("keytool failed: $out", 0, exit)
        return try {
            val ks = KeyStore.getInstance("PKCS12").apply {
                file.inputStream().use { load(it, password) }
            }
            val cert = ks.getCertificate("server") as X509Certificate
            GeneratedCert(ks, password, cert, PinnedTls.sha256Hex(cert))
        } finally {
            file.delete()
        }
    }

    private suspend fun withHttpServer(
        handler: (method: String, path: String) -> Triple<Int, String, String>,
        block: suspend (baseUrl: String, requests: List<Recorded>) -> Unit,
    ) {
        val requests = CopyOnWriteArrayList<Recorded>()
        val server = HttpServer.create(InetSocketAddress("127.0.0.1", 0), 0)
        server.createContext("/") { ex ->
            val path = ex.requestURI.rawPath
            requests.add(Recorded(ex.requestMethod, path))
            ex.requestBody.use { it.readBytes() }
            val (code, contentType, body) = handler(ex.requestMethod, path)
            val bytes = body.toByteArray(Charsets.UTF_8)
            if (contentType.isNotEmpty()) ex.responseHeaders.add("Content-Type", contentType)
            ex.sendResponseHeaders(code, if (bytes.isEmpty()) -1L else bytes.size.toLong())
            if (bytes.isNotEmpty()) ex.responseBody.use { it.write(bytes) }
            ex.close()
        }
        server.start()
        try {
            block("http://127.0.0.1:${server.address.port}", requests)
        } finally {
            server.stop(0)
        }
    }

    private suspend fun withHttpsServer(
        cert: GeneratedCert,
        handler: (method: String, path: String) -> Triple<Int, String, String>,
        block: suspend (baseUrl: String) -> Unit,
    ) {
        val kmf = KeyManagerFactory.getInstance(KeyManagerFactory.getDefaultAlgorithm()).apply {
            init(cert.keyStore, cert.password)
        }
        val ssl = SSLContext.getInstance("TLS").apply { init(kmf.keyManagers, null, null) }
        val server = HttpsServer.create(InetSocketAddress("127.0.0.1", 0), 0)
        server.httpsConfigurator = HttpsConfigurator(ssl)
        server.createContext("/") { ex ->
            ex.requestBody.use { it.readBytes() }
            val (code, contentType, body) = handler(ex.requestMethod, ex.requestURI.rawPath)
            val bytes = body.toByteArray(Charsets.UTF_8)
            if (contentType.isNotEmpty()) ex.responseHeaders.add("Content-Type", contentType)
            ex.sendResponseHeaders(code, if (bytes.isEmpty()) -1L else bytes.size.toLong())
            if (bytes.isNotEmpty()) ex.responseBody.use { it.write(bytes) }
            ex.close()
        }
        server.start()
        try {
            block("https://127.0.0.1:${server.address.port}")
        } finally {
            server.stop(0)
        }
    }

    @Test
    fun httpWebDavPassesAllStepsWithUnencryptedWarning() = runBlocking {
        withHttpServer({ method, _ ->
            when (method) {
                "OPTIONS" -> Triple(200, "", "")
                "PROPFIND" -> Triple(207, "application/xml", "<d:multistatus xmlns:d=\"DAV:\"/>")
                "MKCOL" -> Triple(201, "", "")
                "PUT" -> Triple(201, "", "")
                "DELETE" -> Triple(204, "", "")
                else -> Triple(405, "", "")
            }
        }) { root, _ ->
            val result = WebDAVCheck.run(Sync.WebDAVAccount("$root/dav/baidu/", "alice", "secret", "yuyue"))
            assertTrue("Plain http:// WebDAV should pass all checks", result.passed)
            assertEquals(WebDAVCheck.Mark.OK, result.steps[0].mark)
            assertEquals(WebDAVCheck.Mark.WARN, result.steps[1].mark)
            assertEquals(WebDAVCheck.Mark.OK, result.steps[2].mark)
            assertEquals(WebDAVCheck.Mark.OK, result.steps[3].mark)
        }
    }

    @Test
    fun missingDavPathReturning405StopsAtStep2InsteadOfFalseSuccess() = runBlocking {
        // Simulates OpenList web homepage (http://host:5244/) where PROPFIND and MKCOL return 405.
        withHttpServer({ method, _ ->
            when (method) {
                "OPTIONS" -> Triple(200, "", "")
                else -> Triple(405, "text/plain", "Method Not Allowed")
            }
        }) { root, _ ->
            val result = WebDAVCheck.run(Sync.WebDAVAccount("$root/", "admin", "pass", "yuyue"))
            assertFalse(result.passed)
            assertEquals(2, result.fixAfter)
            assertEquals("PROPFIND 405", result.steps[2].note)
            assertEquals("Method Not Allowed", result.fix?.serverDetail)
        }
    }

    @Test
    fun openListVirtualRootMkcol405IsDisambiguatedViaPropfind() = runBlocking {
        // Simulates OpenList /dav/ virtual root: PROPFIND /dav/ succeeds (207), MKCOL /dav/yuyue/ returns 405,
        // and PROPFIND /dav/yuyue/ returns 404 (folder does not exist!).
        withHttpServer({ method, path ->
            when {
                method == "OPTIONS" -> Triple(200, "", "")
                method == "PROPFIND" && path == "/dav/" -> Triple(207, "application/xml", "<d:multistatus xmlns:d=\"DAV:\"/>")
                method == "MKCOL" && path == "/dav/yuyue/" -> Triple(405, "text/plain", "storage not found")
                method == "PROPFIND" && path == "/dav/yuyue/" -> Triple(404, "text/plain", "object not found")
                else -> Triple(500, "", "")
            }
        }) { root, _ ->
            val result = WebDAVCheck.run(Sync.WebDAVAccount("$root/dav/", "admin", "pass", "yuyue"))
            assertFalse(result.passed)
            assertEquals(3, result.fixAfter)
            assertEquals("MKCOL 405", result.steps[3].note)
            assertEquals("storage not found", result.fix?.serverDetail)
        }
    }

    @Test
    fun existingFolderMkcol405ProceedsToPutAndReportsPut405Clearly() = runBlocking {
        // Simulates existing folder under OpenList/Baidu where MKCOL returns 405 (exists),
        // PROPFIND Depth:0 confirms 207, and PUT returns 405 (e.g. missing WebDAV Management or upstream error).
        withHttpServer({ method, path ->
            when {
                method == "OPTIONS" -> Triple(200, "", "")
                method == "PROPFIND" && (path == "/dav/baidu/" || path == "/dav/baidu/yuyue/") ->
                    Triple(207, "application/xml", "<d:multistatus xmlns:d=\"DAV:\"/>")
                method == "MKCOL" && path == "/dav/baidu/yuyue/" -> Triple(405, "", "")
                method == "PUT" -> Triple(405, "text/plain", "write denied by backend")
                else -> Triple(500, "", "")
            }
        }) { root, _ ->
            val result = WebDAVCheck.run(Sync.WebDAVAccount("$root/dav/baidu/", "admin", "pass", "yuyue"))
            assertFalse(result.passed)
            assertEquals(3, result.fixAfter)
            assertEquals("PUT 405", result.steps[3].note)
            assertEquals("write denied by backend", result.fix?.serverDetail)
        }
    }

    @Test
    fun selfSignedHttpsRequiresExplicitPinAndRejectsWrongOrDifferentHostPin() = runBlocking {
        val certA = generateSelfSignedCert(cn = "nas.home.lan", san = "ip:127.0.0.1,dns:nas.home.lan")
        val certB = generateSelfSignedCert(cn = "other.home.lan", san = "ip:127.0.0.1")

        withHttpsServer(certA, { method, _ ->
            when (method) {
                "OPTIONS" -> Triple(200, "", "")
                "PROPFIND" -> Triple(207, "application/xml", "<d:multistatus xmlns:d=\"DAV:\"/>")
                "MKCOL" -> Triple(201, "", "")
                "PUT" -> Triple(201, "", "")
                "DELETE" -> Triple(204, "", "")
                else -> Triple(200, "", "")
            }
        }) { root ->
            val url = "$root/dav/"
            val hostPort = PinnedTls.canonicalHostPort(url)!!

            // 1. Without pin: must fail Step 1 and expose exact server leaf SHA-256 fingerprint for TOFU.
            val untrusted = WebDAVCheck.run(Sync.WebDAVAccount(url, "alice", "secret", "yuyue"))
            assertFalse(untrusted.passed)
            assertEquals(1, untrusted.fixAfter)
            assertEquals(WebDAVCheck.Mark.OK, untrusted.steps[0].mark)
            assertEquals(WebDAVCheck.Mark.BAD, untrusted.steps[1].mark)
            val info = untrusted.fix?.untrustedCert
            assertNotNull("Must capture untrusted leaf cert info", info)
            assertEquals(certA.sha256, info!!.sha256)
            assertEquals(hostPort, info.hostPort)
            assertEquals("nas.home.lan", info.subject)

            // 2. With exact hostPort + SHA-256 pin: passes all 4 steps.
            val pinned = WebDAVCheck.run(
                Sync.WebDAVAccount(
                    url = url,
                    user = "alice",
                    password = "secret",
                    folder = "yuyue",
                    trustedCertSha256 = info.sha256,
                    trustedCertHost = info.hostPort,
                ),
            )
            assertTrue("Pinned self-signed cert must pass", pinned.passed)
            assertEquals(WebDAVCheck.Mark.OK, pinned.steps[1].mark)

            // 3. With mismatched SHA-256 (e.g. cert rotated / MitM): MUST reject!
            val rotated = WebDAVCheck.run(
                Sync.WebDAVAccount(
                    url = url,
                    user = "alice",
                    password = "secret",
                    folder = "yuyue",
                    trustedCertSha256 = certB.sha256,
                    trustedCertHost = hostPort,
                ),
            )
            assertFalse("Wrong cert fingerprint must be rejected", rotated.passed)
            assertEquals(1, rotated.fixAfter)
            assertEquals(certA.sha256, rotated.fix?.untrustedCert?.sha256)

            // 4. With valid SHA-256 pinned to a DIFFERENT hostPort: MUST reject!
            val wrongHost = WebDAVCheck.run(
                Sync.WebDAVAccount(
                    url = url,
                    user = "alice",
                    password = "secret",
                    folder = "yuyue",
                    trustedCertSha256 = certA.sha256,
                    trustedCertHost = "other.lan:5006",
                ),
            )
            assertFalse("Pin for another host must not apply", wrongHost.passed)
            assertEquals(1, wrongHost.fixAfter)
        }
    }

    @Test
    fun selfSignedCertWithoutMatchingSanWorksOnceUserPinsExactHostAndFingerprint() = runBlocking {
        // LAN cert whose SAN only lists nas.local, accessed via 127.0.0.1 (hostname mismatch + self-signed).
        val cert = generateSelfSignedCert(cn = "nas.local", san = "dns:nas.local")
        withHttpsServer(cert, { method, _ ->
            when (method) {
                "OPTIONS" -> Triple(200, "", "")
                "PROPFIND" -> Triple(207, "application/xml", "<d:multistatus xmlns:d=\"DAV:\"/>")
                "MKCOL" -> Triple(201, "", "")
                "PUT" -> Triple(201, "", "")
                "DELETE" -> Triple(204, "", "")
                else -> Triple(200, "", "")
            }
        }) { root ->
            val url = "$root/dav/"
            val hostPort = PinnedTls.canonicalHostPort(url)!!
            val first = WebDAVCheck.run(Sync.WebDAVAccount(url, "alice", "secret", "yuyue"))
            assertFalse(first.passed)
            val info = first.fix?.untrustedCert
            assertNotNull(info)

            val pinned = WebDAVCheck.run(
                Sync.WebDAVAccount(
                    url = url,
                    user = "alice",
                    password = "secret",
                    folder = "yuyue",
                    trustedCertSha256 = info!!.sha256,
                    trustedCertHost = hostPort,
                ),
            )
            assertTrue("Pinned cert should pass even when LAN SAN omits IP", pinned.passed)
        }
    }

    @Test
    fun remoteClientHandlesSelfSignedTlsErrorAndPinnedSuccessAnd405() = runBlocking {
        val cert = generateSelfSignedCert(cn = "books.lan", san = "ip:127.0.0.1")
        withHttpsServer(cert, { method, _ ->
            if (method == "GET" || method == "PROPFIND") {
                Triple(200, "application/xml", "<d:multistatus xmlns:d=\"DAV:\"></d:multistatus>")
            } else {
                Triple(405, "text/plain", "Method Not Allowed")
            }
        }) { root ->
            val url = "$root/dav/"
            val hostPort = PinnedTls.canonicalHostPort(url)!!
            val unpinned = RemoteSource(name = "NAS", kind = RemoteSource.Kind.WEBDAV, url = url)
            var tlsErr: RemoteTlsError? = null
            try {
                RemoteClient(unpinned, password = "").data(url)
            } catch (e: RemoteTlsError) {
                tlsErr = e
            }
            assertNotNull("Expected RemoteTlsError on untrusted self-signed cert", tlsErr)
            assertEquals(cert.sha256, tlsErr!!.cert?.sha256)

            val pinned = unpinned.copy(trustedCertSha256 = cert.sha256, trustedCertHost = hostPort)
            val body = RemoteClient(pinned, password = "").data(url)
            assertTrue(body.isEmpty() || String(body).contains("multistatus"))
        }

        withHttpServer({ _, _ -> Triple(405, "text/plain", "Method Not Allowed") }) { root, _ ->
            val src = RemoteSource(name = "OpenList", kind = RemoteSource.Kind.WEBDAV, url = "$root/")
            var err: RemoteError? = null
            try {
                RemoteClient(src, password = "").feed()
            } catch (e: RemoteError) {
                err = e
            }
            assertNotNull(err)
            assertTrue(err!!.message!!.contains("405"))
            assertTrue(err.message!!.contains("/dav/"))
        }
    }

    @Test
    fun syncMessagesAndHelpersHandleSslAnd405AndHtmlSanitization() {
        assertNull(PinnedTls.extractServerDetail("<html><body>405</body></html>", "text/html"))
        assertNull(PinnedTls.extractServerDetail("<!DOCTYPE html><h1>405</h1>", "text/plain"))
        assertEquals("Method Not Allowed", PinnedTls.extractServerDetail("  Method\n  Not Allowed ", "text/plain"))

        val sslMsg = Sync.message(SSLHandshakeException("Chain validation failed"))
        assertTrue("SSL message must mention certificate, got: $sslMsg", sslMsg.contains("证书"))
        assertFalse("SSL message must never fall through to file IO error", sslMsg.contains("读写文件"))

        val prop405 = Sync.message(Sync.Status(405, WebDAVMethod.PROPFIND))
        assertTrue(prop405.contains("/dav/"))
        val put405 = Sync.message(Sync.Status(405, WebDAVMethod.PUT))
        assertTrue(put405.contains("写入"))

        val sha = "a".repeat(64)
        val noPin = RemoteSource(id = "1", name = "Calibre", kind = RemoteSource.Kind.OPDS, url = "http://127.0.0.1:8080/opds")
        assertNull(noPin.pinnedCert)
        val withPin = RemoteSource(id = "2", name = "NAS", kind = RemoteSource.Kind.WEBDAV, url = "https://nas.local:5006/dav/", trustedCertSha256 = sha, trustedCertHost = "nas.local:5006")
        assertEquals(sha, withPin.pinnedCert?.sha256)
        assertEquals("nas.local:5006", withPin.pinnedCert?.hostPort)
        assertEquals("nas.local", withPin.pinnedCert?.host)
    }
}
