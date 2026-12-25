package app.yuyue.sync

import app.yuyue.library.RemoteSource
import com.sun.net.httpserver.HttpServer
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Test
import uniffi.yuyue_core.KosyncErrorKind
import uniffi.yuyue_core.KosyncMatchMode
import uniffi.yuyue_core.Position
import uniffi.yuyue_core.YuyueCore
import uniffi.yuyue_core.kosyncBuildAuthRequest
import uniffi.yuyue_core.kosyncNormalizeServerUrl
import java.io.File
import java.net.InetSocketAddress
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.CopyOnWriteArrayList

class KosyncTest {

    @Test
    fun infersBookOrbitAndKomgaUrlsFromOpdsSources() {
        val bookorbit = RemoteSource(
            id = "1",
            name = "BookOrbit",
            kind = RemoteSource.Kind.OPDS,
            url = "https://orbit.example.com/api/v1/opds",
        )
        assertEquals(
            "BookOrbit" to "https://orbit.example.com/api/v1/koreader",
            KosyncSync.suggestServer(listOf(bookorbit)),
        )

        val komga = RemoteSource(
            id = "2",
            name = "Komga",
            kind = RemoteSource.Kind.OPDS,
            url = "http://192.168.1.8:25600/opds/v1.2/catalog",
        )
        assertEquals(
            "Komga" to "http://192.168.1.8:25600/koreader",
            KosyncSync.suggestServer(listOf(komga)),
        )
        assertEquals(
            "https://orbit.example.com/api/v1/koreader",
            kosyncNormalizeServerUrl("https://orbit.example.com/api/v1/koreader/syncs/progress/"),
        )
    }

    @Test
    fun roundtripsPushAndPullAgainstMockBookOrbitKosyncServer() {
        val stored = ConcurrentHashMap<String, String>()
        val authHeadersSeen = CopyOnWriteArrayList<Triple<String?, String?, String?>>()
        val server = HttpServer.create(InetSocketAddress("127.0.0.1", 0), 0)
        server.createContext("/api/v1/koreader/") { ex ->
            val accept = ex.requestHeaders.getFirst("Accept")
            val user = ex.requestHeaders.getFirst("x-auth-user")
            val key = ex.requestHeaders.getFirst("x-auth-key")
            authHeadersSeen.add(Triple(accept, user, key))
            val path = ex.requestURI.rawPath
            val resp: Pair<Int, String> = when {
                accept?.contains("application/vnd.koreader.v1+json") != true -> 412 to "{}"
                user != "alice" || key != "5ebe2294ecd0e0f08eab7690d2a6ee69" -> 401 to "{}"
                ex.requestMethod == "GET" && path == "/api/v1/koreader/users/auth" -> 200 to """{"authorized":"OK"}"""
                ex.requestMethod == "PUT" && path == "/api/v1/koreader/syncs/progress" -> {
                    val body = ex.requestBody.use { it.readBytes().toString(Charsets.UTF_8) }
                    val doc = Regex("\"document\"\\s*:\\s*\"([^\"]+)\"").find(body)?.groupValues?.get(1).orEmpty()
                    val ts = (System.currentTimeMillis() / 1000L) + 120L
                    val stamped = body.trimEnd().removeSuffix("}") + ",\"timestamp\":$ts}"
                    stored[doc] = stamped
                    200 to """{"document":"$doc","timestamp":$ts}"""
                }
                ex.requestMethod == "GET" && path.startsWith("/api/v1/koreader/syncs/progress/") -> {
                    val doc = path.removePrefix("/api/v1/koreader/syncs/progress/")
                    200 to (stored[doc] ?: "{}")
                }
                else -> 404 to "{}"
            }
            val bytes = resp.second.toByteArray(Charsets.UTF_8)
            ex.responseHeaders.add("Content-Type", "application/json")
            ex.sendResponseHeaders(resp.first, bytes.size.toLong())
            ex.responseBody.use { it.write(bytes) }
            ex.close()
        }
        server.start()

        val work = kotlin.io.path.createTempDirectory("yuyue-kosync-android").toFile()
        try {
            val baseUrl = "http://127.0.0.1:${server.address.port}/api/v1/koreader"
            val accountA = KosyncSync.Account(baseUrl, "alice", "secret", "Boox Tab", KosyncMatchMode.BINARY)
            val accountB = KosyncSync.Account(baseUrl, "alice", "secret", "Pixel Phone", KosyncMatchMode.BINARY)

            // Verify /users/auth succeeds with valid credentials and rejects wrong password with UNAUTHORIZED.
            KosyncSync.execute(kosyncBuildAuthRequest(accountA.coreConfig))
            var got401 = false
            try {
                KosyncSync.execute(kosyncBuildAuthRequest(accountA.copy(password = "bad").coreConfig))
            } catch (e: KosyncSync.HttpError) {
                got401 = e.kind == KosyncErrorKind.UNAUTHORIZED
            }
            assertTrue("expected 401 UNAUTHORIZED for bad password", got401)

            val txt = File(work, "orbit.txt").apply {
                writeText((1..30).joinToString("\n\n") { "Paragraph $it sample reading content for Android KOSync test." })
            }
            val coreA = YuyueCore.open(File(work, "libA").path, "Boox Tab", "android")
            val coreB = YuyueCore.open(File(work, "libB").path, "Pixel Phone", "android")
            val bookA = coreA.importBook(txt.path)
            val bookB = coreB.importBook(txt.path)

            coreA.saveProgress(bookA.id, Position(0u, 18u))
            assertTrue(KosyncSync.pushOne(coreA, accountA, bookA.id, force = false))
            // Second push without moving must skip redundant PUT.
            assertFalse(KosyncSync.pushOne(coreA, accountA, bookA.id, force = false))

            assertTrue(KosyncSync.pullOne(coreB, accountB, bookB.id))
            val latestB = coreB.latestProgress(bookB.id)
            assertNotNull(latestB)
            assertFalse(latestB!!.thisDevice)
            assertEquals("Boox Tab", latestB.deviceName)
            assertTrue("pulled sentence ${latestB.position.sentence} should reflect remote position", latestB.position.sentence >= 14u)

            // Repeat pull of identical remote state is idempotent.
            assertFalse(KosyncSync.pullOne(coreB, accountB, bookB.id))
            assertTrue(authHeadersSeen.any { it.first == "application/vnd.koreader.v1+json" })
        } finally {
            server.stop(0)
            work.deleteRecursively()
        }
    }
}
