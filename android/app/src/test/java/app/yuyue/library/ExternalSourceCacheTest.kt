package app.yuyue.library

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Assume.assumeTrue
import org.junit.Test
import uniffi.yuyue_core.BookIdHasher
import uniffi.yuyue_core.YuyueCore
import java.io.File
import java.nio.charset.Charset
import java.nio.charset.StandardCharsets
import java.nio.file.Files
import java.util.zip.ZipEntry
import java.util.zip.ZipOutputStream

class ExternalSourceCacheTest {

    @Test
    fun extractsUtf8AndGbkNamedEntriesFromZip() {
        val dir = Files.createTempDirectory("yuyue-zip-cache-test").toFile()
        try {
            val utf8Zip = File(dir, "utf8.zip")
            ZipOutputStream(utf8Zip.outputStream(), StandardCharsets.UTF_8).use { zos ->
                zos.putNextEntry(ZipEntry("武侠/雪夜.txt"))
                zos.write("第一章 雪夜\n正文内容。".toByteArray(StandardCharsets.UTF_8))
                zos.closeEntry()
            }
            val utf8Out = File(dir, "out-utf8.txt")
            assertTrue(ExternalSourceCache.extractZipEntryFromFile(utf8Zip, "武侠/雪夜.txt", utf8Out))
            assertTrue(utf8Out.readText(StandardCharsets.UTF_8).contains("第一章 雪夜"))

            val gbk = Charset.forName("GB18030")
            val gbkZip = File(dir, "gbk.zip")
            ZipOutputStream(gbkZip.outputStream(), gbk).use { zos ->
                zos.putNextEntry(ZipEntry("小说/江湖.txt"))
                zos.write("第一章 江湖".toByteArray(gbk))
                zos.closeEntry()
            }
            val gbkOut = File(dir, "out-gbk.txt")
            assertTrue(ExternalSourceCache.extractZipEntryFromFile(gbkZip, "小说/江湖.txt", gbkOut))
            assertEquals("第一章 江湖", gbkOut.readText(gbk))

            // Repeating `./` prefixes and backslashes must canonicalize identically to Rust core.
            assertEquals("武侠/雪夜.txt", ExternalSourceCache.canonicalPath("././武侠\\雪夜.txt"))

            // Single-pass batch extraction from a multi-entry archive extracts all targets in one sweep.
            val batchZip = File(dir, "batch.zip")
            ZipOutputStream(batchZip.outputStream(), StandardCharsets.UTF_8).use { zos ->
                for (i in 1..20) {
                    zos.putNextEntry(ZipEntry("././dir/book-$i.txt"))
                    zos.write("content-$i".toByteArray(StandardCharsets.UTF_8))
                    zos.closeEntry()
                }
            }
            val targets = mapOf(
                "dir/book-1.txt" to File(dir, "b1.txt"),
                "dir/book-10.txt" to File(dir, "b10.txt"),
                "dir/book-20.txt" to File(dir, "b20.txt"),
            )
            var opens = 0
            val extracted = ExternalSourceCache.extractZipEntriesFromStreams(
                openStream = { opens++; batchZip.inputStream() },
                targets = targets,
            )
            assertEquals(1, opens)
            assertEquals(targets.keys, extracted)
            assertEquals("content-1", targets["dir/book-1.txt"]!!.readText())
            assertEquals("content-10", targets["dir/book-10.txt"]!!.readText())
            assertEquals("content-20", targets["dir/book-20.txt"]!!.readText())
        } finally {
            dir.deleteRecursively()
        }
    }

    @Test
    fun linksExternalPdfAndBookThroughCoreUniffi() {
        val nativeReady = runCatching { BookIdHasher().finish() }.isSuccess
        assumeTrue("Host libyuyue_core not on jna.library.path", nativeReady)

        val dir = Files.createTempDirectory("yuyue-ext-uniffi-test").toFile()
        try {
            val core = YuyueCore.open(dir.path, "Pixel", "android")
            val pdfBytes = "%PDF-1.4\n1 0 obj<<>>endobj\ntrailer<<>>\n%%EOF\n".toByteArray()
            val hasher = BookIdHasher()
            hasher.update(pdfBytes.copyOfRange(0, 12))
            hasher.update(pdfBytes.copyOfRange(12, pdfBytes.size))
            val pdfId = hasher.finish()

            val pdf = core.linkExternalPdf(pdfId, "测试PDF", "content://authority/tree/books/doc/1", null)
            assertEquals(pdfId, pdf.id)
            assertTrue(core.isLinkedBook(pdfId))
            assertFalse(File(dir, "books/$pdfId/original.pdf").exists())
            assertEquals("content://authority/tree/books/doc/1", core.externalSource(pdfId)?.uri)

            val stagedTxt = File(dir, "雪夜.txt").apply { writeText("第一章\n山上的雪落了下来。\n") }
            val txt = core.linkExternalBook(stagedTxt.path, "content://authority/tree/books/doc/2", "武侠/雪夜.txt", null)
            stagedTxt.delete()
            assertTrue(core.isLinkedBook(txt.id))
            assertFalse(File(dir, "books/${txt.id}/original.txt").exists())
            assertEquals("武侠/雪夜.txt", core.externalSource(txt.id)?.entry)

            val cachePath = File(core.materializeCachePath(txt.id))
            cachePath.parentFile?.mkdirs()
            cachePath.writeText("第一章\n山上的雪落了下来。\n")
            assertEquals(cachePath.path, core.originalFile(txt.id))
        } finally {
            dir.deleteRecursively()
        }
    }
}
