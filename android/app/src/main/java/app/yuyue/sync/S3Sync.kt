package app.yuyue.sync

import okhttp3.MediaType.Companion.toMediaType
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.RequestBody
import okhttp3.RequestBody.Companion.asRequestBody
import okhttp3.RequestBody.Companion.toRequestBody
import okhttp3.Response
import uniffi.yuyue_core.S3SignedRequest
import uniffi.yuyue_core.s3ParseError
import uniffi.yuyue_core.s3ParseList
import uniffi.yuyue_core.s3Sha256FileHex
import uniffi.yuyue_core.s3Sha256Hex
import uniffi.yuyue_core.s3SignList
import uniffi.yuyue_core.s3SignObject
import java.io.File
import java.io.IOException
import java.util.UUID
import java.util.concurrent.TimeUnit

/**
 * S3-compatible sync folder (AWS Signature Version 4): Cloudflare R2, MinIO, Aliyun OSS,
 * Tencent COS, AWS S3, Backblaze B2, etc. Signing and XML parsing live in `yuyue-core` (`s3.rs`).
 */
class S3Folder(private val account: Sync.S3Account) : SyncFolder {

    private fun buildRequest(signed: S3SignedRequest, body: RequestBody? = null): Request {
        val b = Request.Builder()
            .url(signed.url)
            .method(signed.method, body)
            .header("Cache-Control", "no-cache")
        for (h in signed.headers) {
            b.header(h.name, h.value)
        }
        return b.build()
    }

    private fun send(request: Request, client: OkHttpClient = http): Response {
        val response = client.newCall(request).execute()
        if (response.code !in 200..299) {
            val errBody = runCatching { response.body?.string() ?: "" }.getOrDefault("")
            val code = response.code
            response.close()
            val parsed = s3ParseError(errBody)
            throw Sync.S3Error(code, parsed?.code, parsed?.message)
        }
        return response
    }

    override fun prepare() {
        val signed = s3SignList(account.coreConfig, null, 1u, 0L)
        send(buildRequest(signed)).close()
    }

    /** Verifies list, write, and delete access under the configured prefix before saving. */
    fun verifyReadWrite() {
        prepare()
        val probe = ".yuyue-check-${UUID.randomUUID().toString().take(8)}"
        write(probe, "ok".toByteArray())
        runCatching { delete(probe) }
    }

    override fun list(): Map<String, String> {
        val out = mutableMapOf<String, String>()
        var token: String? = null
        repeat(500) {
            val signed = s3SignList(account.coreConfig, token, 1000u, 0L)
            val xml = send(buildRequest(signed)).use { it.body!!.string() }
            val page = s3ParseList(xml, account.prefix)
            for (item in page.items) {
                out[item.name] = item.tag
            }
            val next = page.nextContinuationToken
            if (next.isNullOrEmpty() || next == token) return out
            token = next
        }
        return out
    }

    override fun read(name: String): ByteArray {
        val signed = s3SignObject(account.coreConfig, "GET", name, "", 0L)
        return send(buildRequest(signed)).use { it.body!!.bytes() }
    }

    override fun write(name: String, data: ByteArray) {
        val sha = s3Sha256Hex(data)
        val signed = s3SignObject(account.coreConfig, "PUT", name, sha, 0L)
        val mediaType = if (name.endsWith(".json")) "application/json" else "application/octet-stream"
        send(buildRequest(signed, data.toRequestBody(mediaType.toMediaType()))).close()
    }

    override fun upload(name: String, file: File) {
        val sha = s3Sha256FileHex(file.absolutePath)
        val signed = s3SignObject(account.coreConfig, "PUT", name, sha, 0L)
        send(buildRequest(signed, file.asRequestBody("application/octet-stream".toMediaType())), slow).close()
    }

    override fun download(name: String, to: File) {
        val signed = s3SignObject(account.coreConfig, "GET", name, "", 0L)
        val part = File(to.path + ".download")
        send(buildRequest(signed), slow).use { r ->
            r.body!!.byteStream().use { input ->
                part.outputStream().use { input.copyTo(it) }
            }
        }
        if (!part.renameTo(to)) throw IOException("rename")
    }

    fun delete(name: String) {
        val signed = s3SignObject(account.coreConfig, "DELETE", name, "", 0L)
        send(buildRequest(signed)).close()
    }

    companion object {
        private val http = OkHttpClient.Builder()
            .connectTimeout(20, TimeUnit.SECONDS)
            .readTimeout(60, TimeUnit.SECONDS)
            .build()
        private val slow = http.newBuilder()
            .readTimeout(10, TimeUnit.MINUTES)
            .writeTimeout(10, TimeUnit.MINUTES)
            .build()
    }
}
