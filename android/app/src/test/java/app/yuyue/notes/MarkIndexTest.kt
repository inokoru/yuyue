package app.yuyue.notes

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Assume.assumeTrue
import org.junit.Test
import uniffi.yuyue_core.MarkStyle
import uniffi.yuyue_core.TextPoint
import uniffi.yuyue_core.YuyueCore
import java.io.File
import java.nio.file.Files

class MarkIndexTest {
    private fun repoRoot(): File {
        var dir = File(System.getProperty("user.dir") ?: ".").canonicalFile
        repeat(6) {
            if (File(dir, "fixtures/books").isDirectory) return dir
            dir = dir.parentFile ?: return dir
        }
        return dir
    }

    private fun nativeCoreAvailable(): Boolean = runCatching {
        val tmp = Files.createTempDirectory("yuyue-mark-index-probe").toFile()
        try {
            YuyueCore.open(tmp.path, "probe", "probe").close()
            true
        } finally {
            tmp.deleteRecursively()
        }
    }.getOrDefault(false)

    @Test
    fun persistentMarkIndexPowersAndroidNotesLoadSearchAndRebuild() {
        assumeTrue("Host yuyue_core native library not available on jna.library.path", nativeCoreAvailable())

        val root = repoRoot()
        val epub = File(root, "fixtures/books/beiying.epub")
        val md = File(root, "fixtures/books/lecture-1.md")
        assumeTrue(epub.isFile && md.isFile)

        val work = Files.createTempDirectory("yuyue-mark-index-android").toFile()
        try {
            val core = YuyueCore.open(work.path, "android-test", "Android Test")
            try {
                val b1 = core.importBook(epub.path)
                val b2 = core.importBook(md.path)

                val m1 = core.addMark(
                    b1.id, 0u,
                    TextPoint(0u, 0u), TextPoint(0u, 6u),
                    "买橘子背影片段", MarkStyle.YELLOW, "父亲月台思考",
                )
                val m2 = core.addMark(
                    b2.id, 0u,
                    TextPoint(0u, 0u), TextPoint(0u, 6u),
                    "Markdown heading quote", MarkStyle.BLUE, null,
                )

                val books = core.books()
                val booksById = books.associateBy { it.id }

                // 1. Full library + single-book load via markIndexBooks + queryMarkIndex
                val allLoaded = NotedBook.loadIndexed(core, books)
                assertEquals(2, allLoaded.size)
                assertEquals(2, allLoaded.sumOf { it.marks.size })

                val single = NotedBook.loadIndexed(core, books, only = setOf(b1.id))
                assertEquals(1, single.size)
                assertEquals(listOf(m1.id), single[0].marks.map { it.id })

                // 2. Multi-token cross-field search via queryMarkIndex
                val (hits, total) = NotedBook.searchIndexed(core, booksById, "橘子 月台", limit = 10)
                assertEquals(1, total)
                assertEquals(m1.id, hits[0].second.id)
                assertEquals(b1.id, hits[0].first.id)

                val (mdHits, mdTotal) = NotedBook.searchIndexed(core, booksById, "Markdown", limit = 10)
                assertEquals(1, mdTotal)
                assertEquals(m2.id, mdHits[0].second.id)

                // 3. Explicit rebuildMarkIndex returns live indexed highlight count
                val rebuilt = core.rebuildMarkIndex()
                assertEquals(2u, rebuilt)
                assertTrue(NotedBook.loadIndexed(core, books).size == 2)
            } finally {
                core.close()
            }
        } finally {
            work.deleteRecursively()
        }
    }
}
