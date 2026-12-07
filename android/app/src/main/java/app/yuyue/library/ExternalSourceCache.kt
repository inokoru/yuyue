package app.yuyue.library

import android.content.Context
import android.net.Uri
import uniffi.yuyue_core.BookIdHasher
import uniffi.yuyue_core.CoreException
import uniffi.yuyue_core.YuyueCore
import java.io.File
import java.io.InputStream
import java.nio.charset.Charset
import java.nio.charset.StandardCharsets
import java.util.UUID
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.atomic.AtomicInteger
import java.util.zip.ZipFile
import java.util.zip.ZipInputStream

/**
 * Manages on-demand materialization and bounded LRU eviction for Android SAF-linked books
 * (`StructuredSource::External`), plus streaming BLAKE3 hashing for zero-copy PDF linking.
 */
object ExternalSourceCache {
    private const val MAX_FILES = 12
    private const val MAX_BYTES = 512L * 1024L * 1024L
    private const val MAX_BOOK_BYTES = 512L * 1024L * 1024L

    private val bookLocks = ConcurrentHashMap<String, Any>()
    private val pruneLock = Any()
    private val batchPinCount = AtomicInteger(0)

    private val zipCharsets: List<Charset> by lazy {
        listOf(StandardCharsets.UTF_8, Charset.forName("GB18030"))
    }

    /**
     * Streams a SAF content URI through core's BLAKE3 hasher without copying the file to disk.
     * When [requirePdfMagic] is true, verifies the non-empty `%PDF-` header in the same pass so
     * corrupt or empty `.pdf` files are rejected before any library record is created.
     */
    fun hashUri(context: Context, uri: Uri, requirePdfMagic: Boolean = false): String {
        val hasher = BookIdHasher()
        val buf = ByteArray(64 * 1024)
        val head = ByteArray(5)
        var headLen = 0
        var total = 0L
        val input = context.contentResolver.openInputStream(uri)
            ?: throw java.io.FileNotFoundException(uri.toString())
        input.use { stream ->
            while (true) {
                val n = stream.read(buf)
                if (n < 0) break
                if (n == 0) continue
                if (headLen < head.size) {
                    val take = minOf(head.size - headLen, n)
                    System.arraycopy(buf, 0, head, headLen, take)
                    headLen += take
                }
                total += n
                if (total > MAX_BOOK_BYTES) {
                    throw CoreException.BadBook("too large")
                }
                hasher.update(if (n == buf.size) buf.copyOf() else buf.copyOf(n))
            }
        }
        if (total == 0L) {
            throw CoreException.BadBook("empty")
        }
        if (requirePdfMagic) {
            val isPdf = headLen == 5 &&
                head[0] == '%'.code.toByte() &&
                head[1] == 'P'.code.toByte() &&
                head[2] == 'D'.code.toByte() &&
                head[3] == 'F'.code.toByte() &&
                head[4] == '-'.code.toByte()
            if (!isPdf) {
                throw CoreException.BadBook("not a pdf")
            }
        }
        return hasher.finish()
    }

    /** Pins materialized files against concurrent LRU eviction during a batch operation (e.g. snapshot). */
    fun beginBatch() {
        batchPinCount.incrementAndGet()
    }

    /** Releases a batch pin and restores the LRU file/size cap once all active batches complete. */
    fun endBatch(cacheDir: File?) {
        val remaining = batchPinCount.updateAndGet { cur -> maxOf(0, cur - 1) }
        if (remaining == 0 && cacheDir != null && cacheDir.isDirectory) {
            pruneLru(cacheDir, keep = null)
        }
    }

    /** Restores the LRU file/size cap on the materialized cache folder when no batch is active. */
    fun pruneCacheDir(cacheDir: File) {
        if (cacheDir.isDirectory) {
            pruneLru(cacheDir, keep = null)
        }
    }

    /**
     * Ensures an SAF-linked book's original file exists at `core.materializeCachePath(bookID)`.
     * Returns `null` if the book is not externally linked or if the SAF source is no longer reachable.
     */
    fun ensureMaterialized(
        context: Context,
        core: YuyueCore,
        bookID: String,
        skipPrune: Boolean = false,
    ): File? {
        val ext = runCatching { core.externalSource(bookID) }.getOrNull() ?: return null
        val destPath = runCatching { core.materializeCachePath(bookID) }.getOrNull() ?: return null
        val lock = bookLocks.computeIfAbsent(bookID) { Any() }
        synchronized(lock) {
            val dest = File(destPath)
            if (dest.isFile && dest.length() > 0L) {
                runCatching { dest.setLastModified(System.currentTimeMillis()) }
                return dest
            }
            val uri = Uri.parse(ext.uri)
            val entryName = ext.entry
            val parent = dest.parentFile ?: return null
            parent.mkdirs()
            val tmp = File(parent, ".tmp-${bookID}-${UUID.randomUUID()}")
            return try {
                val ok = if (entryName == null) {
                    copyUriToFile(context, uri, tmp)
                } else {
                    extractZipEntriesFromUri(context, uri, mapOf(canonicalPath(entryName) to tmp))
                        .contains(canonicalPath(entryName))
                }
                if (!ok || !tmp.isFile || tmp.length() == 0L) {
                    tmp.delete()
                    return null
                }
                commitTempFile(tmp, dest)
                if (!skipPrune) {
                    pruneLru(parent, keep = dest)
                }
                dest
            } catch (_: Exception) {
                tmp.delete()
                null
            }
        }
    }

    /**
     * Materializes multiple books backed by the same SAF ZIP URI in a single streaming pass
     * (`O(U)` instead of `O(K · U)`). Returns the map of `bookID -> materialized File` for books
     * that succeeded.
     */
    fun ensureZipBatchMaterialized(
        context: Context,
        core: YuyueCore,
        uriString: String,
        bookEntries: List<Pair<String, String>>,
    ): Map<String, File> {
        val results = LinkedHashMap<String, File>(bookEntries.size)
        data class Pending(val bookID: String, val canonicalEntry: String, val dest: File, val tmp: File)
        val pending = mutableListOf<Pending>()
        for ((bookID, entryName) in bookEntries) {
            val destPath = runCatching { core.materializeCachePath(bookID) }.getOrNull() ?: continue
            val dest = File(destPath)
            if (dest.isFile && dest.length() > 0L) {
                runCatching { dest.setLastModified(System.currentTimeMillis()) }
                results[bookID] = dest
                continue
            }
            val parent = dest.parentFile ?: continue
            parent.mkdirs()
            val tmp = File(parent, ".tmp-${bookID}-${UUID.randomUUID()}")
            pending += Pending(bookID, canonicalPath(entryName), dest, tmp)
        }
        if (pending.isEmpty()) return results

        val targets = LinkedHashMap<String, File>(pending.size)
        for (item in pending) {
            targets.putIfAbsent(item.canonicalEntry, item.tmp)
        }
        try {
            val extracted = extractZipEntriesFromUri(context, Uri.parse(uriString), targets)
            for (item in pending) {
                val srcTmp = targets[item.canonicalEntry]
                if (item.canonicalEntry in extracted && srcTmp != null && srcTmp.isFile && srcTmp.length() > 0L) {
                    val lock = bookLocks.computeIfAbsent(item.bookID) { Any() }
                    synchronized(lock) {
                        if (srcTmp == item.tmp) {
                            commitTempFile(srcTmp, item.dest)
                        } else {
                            // Duplicate entry referenced by two books: copy from the already-committed sibling.
                            val siblingDest = pending.firstOrNull { it.tmp == srcTmp }?.dest
                            if (siblingDest != null && siblingDest.isFile) {
                                siblingDest.copyTo(item.tmp, overwrite = true)
                                commitTempFile(item.tmp, item.dest)
                            }
                        }
                    }
                    if (item.dest.isFile && item.dest.length() > 0L) {
                        results[item.bookID] = item.dest
                    }
                }
            }
        } finally {
            for (item in pending) {
                if (item.tmp.exists()) item.tmp.delete()
            }
        }
        return results
    }

    /**
     * Random-access extraction of a single named entry from a local ZIP file via [ZipFile]
     * (`O(1)` central-directory lookup, UTF-8 with GB18030 fallback).
     */
    fun extractZipEntryFromFile(zipFile: File, canonicalEntry: String, dest: File): Boolean {
        val target = canonicalPath(canonicalEntry)
        for (cs in zipCharsets) {
            val extracted = runCatching {
                ZipFile(zipFile, cs).use { zf ->
                    val entry = zf.getEntry(canonicalEntry)?.takeIf { !it.isDirectory }
                        ?: zf.getEntry(target)?.takeIf { !it.isDirectory }
                        ?: findZipFileEntry(zf, target)
                        ?: return@use false
                    zf.getInputStream(entry).use { input -> writeBounded(input, dest) }
                }
            }.getOrDefault(false)
            if (extracted) return true
        }
        return false
    }

    /** Single-pass streaming extraction of multiple entries from a ZIP input stream (UTF-8 + GB18030 fallback). */
    internal fun extractZipEntriesFromStreams(
        openStream: () -> InputStream?,
        targets: Map<String, File>,
    ): Set<String> {
        if (targets.isEmpty()) return emptySet()
        val remaining = LinkedHashMap<String, File>(targets.size)
        for ((k, v) in targets) remaining[canonicalPath(k)] = v
        val extracted = LinkedHashSet<String>(targets.size)

        for (cs in zipCharsets) {
            if (remaining.isEmpty()) break
            runCatching {
                openStream()?.use { input ->
                    ZipInputStream(input, cs).use { zis ->
                        while (remaining.isNotEmpty()) {
                            val entry = zis.nextEntry ?: break
                            if (entry.isDirectory) continue
                            val key = canonicalPath(entry.name)
                            val dest = remaining[key] ?: continue
                            if (writeBounded(zis, dest)) {
                                remaining.remove(key)
                                extracted += key
                            }
                        }
                    }
                }
            }
        }
        return extracted
    }

    private fun extractZipEntriesFromUri(
        context: Context,
        uri: Uri,
        targets: Map<String, File>,
    ): Set<String> = extractZipEntriesFromStreams(
        openStream = { context.contentResolver.openInputStream(uri) },
        targets = targets,
    )

    private fun copyUriToFile(context: Context, uri: Uri, dest: File): Boolean {
        val input = context.contentResolver.openInputStream(uri) ?: return false
        return input.use { src -> writeBounded(src, dest) }
    }

    private fun findZipFileEntry(zf: ZipFile, target: String): java.util.zip.ZipEntry? {
        val entries = zf.entries()
        while (entries.hasMoreElements()) {
            val e = entries.nextElement()
            if (!e.isDirectory && canonicalPath(e.name) == target) return e
        }
        return null
    }

    private fun writeBounded(src: InputStream, dest: File): Boolean {
        dest.parentFile?.mkdirs()
        val buf = ByteArray(64 * 1024)
        var total = 0L
        var exceeded = false
        dest.outputStream().use { out ->
            while (true) {
                val n = src.read(buf)
                if (n < 0) break
                if (n == 0) continue
                total += n
                if (total > MAX_BOOK_BYTES) {
                    exceeded = true
                    break
                }
                out.write(buf, 0, n)
            }
        }
        if (exceeded || total == 0L) {
            dest.delete()
            return false
        }
        return true
    }

    private fun commitTempFile(tmp: File, dest: File) {
        // On POSIX/Linux, rename(2) atomically replaces `dest` without a missing-file window.
        if (!tmp.renameTo(dest)) {
            tmp.copyTo(dest, overwrite = true)
            tmp.delete()
        }
    }

    internal fun canonicalPath(raw: String): String {
        var s = raw.replace('\\', '/')
        while (s.startsWith("./")) s = s.removePrefix("./")
        return s
    }

    private fun pruneLru(dir: File, keep: File?) {
        synchronized(pruneLock) {
            if (batchPinCount.get() > 0) return
            val files = dir.listFiles()
                ?.filter { it.isFile && !it.name.startsWith(".tmp-") && !it.name.endsWith(".meta") }
                ?.sortedBy { it.lastModified() }
                ?: return
            var count = files.size
            var totalBytes = files.sumOf { it.length() }
            for (f in files) {
                if (count <= MAX_FILES && totalBytes <= MAX_BYTES) break
                if (f == keep) continue
                val len = f.length()
                if (f.delete()) {
                    count--
                    totalBytes -= len
                }
            }
        }
    }
}
