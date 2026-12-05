package app.yuyue.sync

import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import uniffi.yuyue_core.BookFormat
import uniffi.yuyue_core.BookSummary
import uniffi.yuyue_core.ReadingStatus
import java.io.File
import java.nio.file.Files

class CellularSyncAndBookDownloadTest {

    private fun unavailableBook(
        id: String,
        title: String,
        format: BookFormat = BookFormat.EPUB,
    ) = BookSummary(
        id = id,
        title = title,
        authors = listOf("Author"),
        language = "zh",
        format = format,
        coverPath = null,
        addedAt = 1L,
        openedAt = null,
        finishedAt = null,
        progress = 0.25,
        status = ReadingStatus.READING,
        collections = emptyList(),
        readMinutes = 60u,
        listenMinutes = 0u,
        available = false,
        page = 0u,
        record = false,
    )

    private class FakeSyncFolder(
        private val files: Map<String, ByteArray>,
    ) : SyncFolder {
        val downloadedNames = mutableListOf<String>()

        override fun prepare() = Unit
        override fun list(): Map<String, String> = files.mapValues { "tag-${it.value.size}" }
        override fun read(name: String): ByteArray = files[name] ?: throw Sync.Status(404)
        override fun write(name: String, data: ByteArray) = Unit
        override fun upload(name: String, file: File) = Unit
        override fun download(name: String, to: File) {
            downloadedNames += name
            val bytes = files[name] ?: throw Sync.Status(404)
            to.writeBytes(bytes)
        }
    }

    @Test
    fun shouldSyncBookFilesRespectsToggleAndWifi() {
        assertFalse(Sync.shouldSyncBookFiles(syncsFiles = false, allowCellular = false, onWifi = true))
        assertFalse(Sync.shouldSyncBookFiles(syncsFiles = false, allowCellular = true, onWifi = true))
        assertFalse(Sync.shouldSyncBookFiles(syncsFiles = false, allowCellular = true, onWifi = false))

        assertTrue(Sync.shouldSyncBookFiles(syncsFiles = true, allowCellular = false, onWifi = true))
        assertFalse(Sync.shouldSyncBookFiles(syncsFiles = true, allowCellular = false, onWifi = false))

        assertTrue(Sync.shouldSyncBookFiles(syncsFiles = true, allowCellular = true, onWifi = true))
        assertTrue(Sync.shouldSyncBookFiles(syncsFiles = true, allowCellular = true, onWifi = false))
    }

    @Test
    fun shouldConfirmCellularDownloadOnlyWhenOnCellularAndDisallowed() {
        assertTrue(Sync.shouldConfirmCellularDownload(allowCellular = false, onCellular = true))
        assertFalse(Sync.shouldConfirmCellularDownload(allowCellular = true, onCellular = true))
        assertFalse(Sync.shouldConfirmCellularDownload(allowCellular = false, onCellular = false))
        assertFalse(Sync.shouldConfirmCellularDownload(allowCellular = true, onCellular = false))
    }

    @Test
    fun remoteAndLocalBookFileNamesHandleStandardAndMarkdownBooks() {
        val remoteNames = setOf("abc.book.epub", "md1.book.txt", "md1.mdbook.md", "md2.book.txt")

        assertEquals("abc.book.epub", Sync.remoteBookFileName("abc", isMarkdown = false, remoteNames = remoteNames))
        assertEquals("md1.mdbook.md", Sync.remoteBookFileName("md1", isMarkdown = true, remoteNames = remoteNames))
        assertEquals("md2.book.txt", Sync.remoteBookFileName("md2", isMarkdown = true, remoteNames = remoteNames))
        assertNull(Sync.remoteBookFileName("missing", isMarkdown = false, remoteNames = remoteNames))

        assertEquals("三体-地球往事.epub", Sync.localBookFileName("三体/地球往事", "abc.book.epub", isMarkdown = false))
        assertEquals("笔记.md", Sync.localBookFileName("笔记", "md2.book.txt", isMarkdown = true))
        assertEquals("book.epub", Sync.localBookFileName("...", "abc.book.epub", isMarkdown = false))
    }

    @Test
    fun downloadBookFromFolderDownloadsAndImportsSingleBook() = runBlocking {
        val tempRoot = Files.createTempDirectory("yuyue-single-download-").toFile()
        try {
            val payload = "epub-bytes".toByteArray()
            val folder = FakeSyncFolder(mapOf("b1.book.epub" to payload, "m1.mdbook.md" to "# Hi".toByteArray()))
            val importedFiles = mutableListOf<Pair<String, ByteArray>>()

            val result = Sync.downloadBookFromFolder(
                book = unavailableBook(id = "b1", title = "背影"),
                folder = folder,
                tempRoot = tempRoot,
            ) { path ->
                val f = File(path)
                importedFiles += f.name to f.readBytes()
            }

            assertEquals(Sync.BookDownloadResult.Downloaded, result)
            assertEquals(listOf("b1.book.epub"), folder.downloadedNames)
            assertEquals(1, importedFiles.size)
            assertEquals("背影.epub", importedFiles[0].first)
            assertEquals("epub-bytes", String(importedFiles[0].second))
            assertTrue("temp directory should be cleaned up", tempRoot.listFiles().isNullOrEmpty())

            val mdResult = Sync.downloadBookFromFolder(
                book = unavailableBook(id = "m1", title = "读书笔记", format = BookFormat.MARKDOWN),
                folder = folder,
                tempRoot = tempRoot,
            ) { path ->
                val f = File(path)
                importedFiles += f.name to f.readBytes()
            }
            assertEquals(Sync.BookDownloadResult.Downloaded, mdResult)
            assertEquals("读书笔记.md", importedFiles[1].first)

            val missingResult = Sync.downloadBookFromFolder(
                book = unavailableBook(id = "absent", title = "未上传"),
                folder = folder,
                tempRoot = tempRoot,
            ) {
                error("should not import missing book")
            }
            assertEquals(Sync.BookDownloadResult.NotFoundOnRemote, missingResult)
        } finally {
            tempRoot.deleteRecursively()
        }
    }
}
