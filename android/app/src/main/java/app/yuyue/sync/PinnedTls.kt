package app.yuyue.sync

import okhttp3.OkHttpClient
import java.net.URI
import java.security.KeyStore
import java.security.MessageDigest
import java.security.SecureRandom
import java.security.cert.CertificateException
import java.security.cert.CertificateExpiredException
import java.security.cert.CertificateNotYetValidException
import java.security.cert.CertPathValidatorException
import java.security.cert.X509Certificate
import javax.net.ssl.HostnameVerifier
import javax.net.ssl.HttpsURLConnection
import javax.net.ssl.SSLContext
import javax.net.ssl.SSLException
import javax.net.ssl.SSLHandshakeException
import javax.net.ssl.SSLPeerUnverifiedException
import javax.net.ssl.SSLSession
import javax.net.ssl.TrustManagerFactory
import javax.net.ssl.X509TrustManager

/** A user-confirmed leaf certificate pin scoped strictly to one host:port. */
data class PinnedCert(
    val hostPort: String,
    val sha256: String,
) {
    val host: String
        get() = PinnedTls.extractHost(hostPort)

    val shortFingerprint: String
        get() = PinnedTls.shortFingerprint(sha256)
}

enum class CertFailureKind {
    UNTRUSTED,
    EXPIRED,
    NOT_YET_VALID,
    HOSTNAME_MISMATCH,
}

/** Leaf certificate metadata presented to the user before explicit TOFU confirmation. */
data class CertInfo(
    val hostPort: String,
    val subject: String,
    val issuer: String,
    val sans: List<String>,
    val notBeforeMs: Long,
    val notAfterMs: Long,
    val sha256: String,
    val reason: CertFailureKind,
) {
    val formattedFingerprint: String
        get() = PinnedTls.formatFingerprint(sha256)

    val shortFingerprint: String
        get() = PinnedTls.shortFingerprint(sha256)
}

/**
 * Per-connection TLS verification with explicit certificate fingerprint pinning (TOFU).
 *
 * Security & Play compliance invariants:
 * - Default connections use the platform TrustManager and HostnameVerifier unmodified.
 * - Probing untrusted certificates ALWAYS delegates to the system TrustManager and RE-THROWS
 *   any CertificateException after recording the peer leaf certificate for UI display.
 * - Pinned connections ALWAYS run standard verification first, and only accept a non-system
 *   certificate when its leaf SHA-256 strictly matches the user-approved 32-byte digest for that
 *   exact host:port. Any mismatch throws CertificateException / returns false.
 */
object PinnedTls {

    private val hexRegex = Regex("^[0-9a-f]{64}$")

    fun normalizeSha256(raw: String?): String? {
        if (raw.isNullOrBlank()) return null
        val cleaned = raw.trim().replace(":", "").replace(" ", "").lowercase()
        return cleaned.takeIf { hexRegex.matches(it) }
    }

    fun formatFingerprint(sha256Hex: String): String {
        val norm = normalizeSha256(sha256Hex) ?: return sha256Hex.uppercase()
        return norm.uppercase().chunked(2).joinToString(":")
    }

    fun shortFingerprint(sha256Hex: String): String {
        val full = formatFingerprint(sha256Hex)
        return if (full.length > 23) full.take(23) + "…" else full
    }

    fun decodeHex(hex: String): ByteArray? {
        val norm = normalizeSha256(hex) ?: return null
        return ByteArray(32) { i ->
            norm.substring(i * 2, i * 2 + 2).toInt(16).toByte()
        }
    }

    fun canonicalHostPort(rawUrl: String): String? {
        val uri = runCatching { URI(rawUrl.trim()) }.getOrNull() ?: return null
        val host = uri.host?.lowercase()?.trimEnd('.')?.takeIf { it.isNotEmpty() } ?: return null
        val scheme = uri.scheme?.lowercase() ?: ""
        val port = when {
            uri.port > 0 -> uri.port
            scheme == "https" -> 443
            scheme == "http" -> 80
            else -> return null
        }
        val formattedHost = if (':' in host && !host.startsWith("[")) "[$host]" else host
        return "$formattedHost:$port"
    }

    internal fun extractHost(hostPort: String): String {
        val s = hostPort.trim().lowercase()
        if (s.startsWith("[")) {
            val end = s.indexOf(']')
            if (end > 1) return s.substring(1, end)
        }
        val colon = s.lastIndexOf(':')
        return if (colon > 0 && s.indexOf(':') == colon) s.substring(0, colon) else s
    }

    fun pinnedCert(hostPort: String?, sha256: String?): PinnedCert? {
        val normHash = normalizeSha256(sha256) ?: return null
        val normHost = hostPort?.trim()?.lowercase()?.takeIf { it.isNotEmpty() } ?: return null
        return PinnedCert(normHost, normHash)
    }

    fun sha256Bytes(cert: X509Certificate): ByteArray =
        MessageDigest.getInstance("SHA-256").digest(cert.encoded)

    fun sha256Hex(cert: X509Certificate): String =
        sha256Bytes(cert).joinToString("") { "%02x".format(it) }

    fun certInfo(cert: X509Certificate, hostPort: String, reason: CertFailureKind): CertInfo {
        val sans = runCatching {
            cert.subjectAlternativeNames.orEmpty().mapNotNull { entry ->
                val type = entry.getOrNull(0) as? Int
                val value = entry.getOrNull(1) as? String
                if (type == 2 || type == 7) value else null
            }
        }.getOrDefault(emptyList())
        return CertInfo(
            hostPort = hostPort,
            subject = extractCnOrDn(cert.subjectX500Principal.name),
            issuer = extractCnOrDn(cert.issuerX500Principal.name),
            sans = sans,
            notBeforeMs = cert.notBefore.time,
            notAfterMs = cert.notAfter.time,
            sha256 = sha256Hex(cert),
            reason = reason,
        )
    }

    internal fun extractCnOrDn(rfc2253Dn: String): String {
        // Parse CN= from RFC 2253 DN without relying on desktop-only javax.naming.ldap.LdapName.
        val parts = splitDn(rfc2253Dn)
        val cn = parts.firstOrNull { it.startsWith("CN=", ignoreCase = true) }?.substring(3)?.trim()
        if (!cn.isNullOrEmpty()) return unescapeDnValue(cn)
        val o = parts.firstOrNull { it.startsWith("O=", ignoreCase = true) }?.substring(2)?.trim()
        if (!o.isNullOrEmpty()) return unescapeDnValue(o)
        return rfc2253Dn.trim()
    }

    private fun splitDn(dn: String): List<String> {
        val out = mutableListOf<String>()
        val cur = StringBuilder()
        var escaped = false
        for (ch in dn) {
            if (escaped) {
                cur.append('\\').append(ch)
                escaped = false
            } else if (ch == '\\') {
                escaped = true
            } else if (ch == ',') {
                out += cur.toString().trim()
                cur.setLength(0)
            } else {
                cur.append(ch)
            }
        }
        if (cur.isNotEmpty()) out += cur.toString().trim()
        return out
    }

    private fun unescapeDnValue(v: String): String {
        val sb = StringBuilder(v.length)
        var i = 0
        while (i < v.length) {
            if (v[i] == '\\' && i + 1 < v.length) {
                sb.append(v[i + 1])
                i += 2
            } else {
                sb.append(v[i])
                i++
            }
        }
        return sb.toString()
    }

    fun classifySslFailure(error: Throwable): CertFailureKind? {
        val chain = generateSequence(error) { it.cause }.toList()
        for (t in chain) {
            if (t is CertificateExpiredException) return CertFailureKind.EXPIRED
            if (t is CertificateNotYetValidException) return CertFailureKind.NOT_YET_VALID
        }
        for (t in chain) {
            if (t is SSLPeerUnverifiedException) return CertFailureKind.HOSTNAME_MISMATCH
        }
        for (t in chain) {
            if (t is CertPathValidatorException || t is CertificateException || t is SSLHandshakeException || t is SSLException) {
                return CertFailureKind.UNTRUSTED
            }
        }
        return null
    }

    /** Extracts a short plain-text server diagnostic body; ignores HTML error pages. */
    fun extractServerDetail(body: String?, contentType: String?): String? {
        if (body.isNullOrBlank()) return null
        val ct = contentType?.lowercase() ?: ""
        if ("text/html" in ct) return null
        val trimmed = body.trim()
        if (trimmed.isEmpty()) return null
        if (trimmed.startsWith("<!doctype", ignoreCase = true) || trimmed.startsWith("<html", ignoreCase = true)) {
            return null
        }
        val singleLine = trimmed.replace(Regex("""\s+"""), " ")
        return if (singleLine.length > 140) singleLine.take(140) + "…" else singleLine
    }

    fun defaultSystemTrustManager(): X509TrustManager {
        val tmf = TrustManagerFactory.getInstance(TrustManagerFactory.getDefaultAlgorithm())
        tmf.init(null as KeyStore?)
        return tmf.trustManagers.filterIsInstance<X509TrustManager>().first()
    }

    /** Returns an OkHttpClient scoped to [url] with optional pinned certificate verification. */
    fun clientFor(base: OkHttpClient, url: String, pinned: PinnedCert?): OkHttpClient {
        if (pinned == null || !url.trim().startsWith("https:", ignoreCase = true)) return base
        val targetHostPort = canonicalHostPort(url) ?: return base
        if (!targetHostPort.equals(pinned.hostPort, ignoreCase = true)) return base
        val expectedBytes = decodeHex(pinned.sha256) ?: return base
        val systemTm = defaultSystemTrustManager()
        val tm = PinnedTrustManager(systemTm, expectedBytes)
        val ssl = SSLContext.getInstance("TLS").apply {
            init(null, arrayOf(tm), SecureRandom())
        }
        return base.newBuilder()
            .sslSocketFactory(ssl.socketFactory, tm)
            .hostnameVerifier(PinnedHostnameVerifier(pinned.host, expectedBytes))
            .build()
    }

    /**
     * Builds an isolated OkHttpClient for connection probing that observes the server's leaf
     * certificate while strictly preserving standard or pinned verification.
     */
    fun probingClient(base: OkHttpClient, url: String, pinned: PinnedCert?): Pair<OkHttpClient, ProbeObserver> {
        val observer = ProbeObserver()
        if (!url.trim().startsWith("https:", ignoreCase = true)) return base to observer
        val targetHostPort = canonicalHostPort(url)
        val activePin = if (pinned != null && targetHostPort != null && targetHostPort.equals(pinned.hostPort, ignoreCase = true)) {
            decodeHex(pinned.sha256)?.let { pinned to it }
        } else {
            null
        }
        val systemTm = defaultSystemTrustManager()
        val tm: X509TrustManager = if (activePin != null) {
            PinnedTrustManager(systemTm, activePin.second, observer)
        } else {
            ObservingSystemTrustManager(systemTm, observer)
        }
        val ssl = SSLContext.getInstance("TLS").apply {
            init(null, arrayOf(tm), SecureRandom())
        }
        val builder = base.newBuilder().sslSocketFactory(ssl.socketFactory, tm)
        if (activePin != null) {
            builder.hostnameVerifier(PinnedHostnameVerifier(activePin.first.host, activePin.second, observer))
        }
        return builder.build() to observer
    }

    class ProbeObserver {
        @Volatile var observedLeaf: X509Certificate? = null
            internal set
        @Volatile var matchedPin: Boolean = false
            internal set
    }

    /** Delegates strictly to the system TrustManager; only records the leaf cert before rethrowing. */
    private class ObservingSystemTrustManager(
        private val delegate: X509TrustManager,
        private val observer: ProbeObserver,
    ) : X509TrustManager {
        override fun checkClientTrusted(chain: Array<out X509Certificate>, authType: String) {
            delegate.checkClientTrusted(chain, authType)
        }

        override fun checkServerTrusted(chain: Array<out X509Certificate>, authType: String) {
            observer.observedLeaf = chain.firstOrNull()
            delegate.checkServerTrusted(chain, authType)
        }

        override fun getAcceptedIssuers(): Array<X509Certificate> = delegate.acceptedIssuers
    }

    /**
     * Delegates to system verification first. Only if system verification throws
     * [CertificateException], checks constant-time equality of the leaf certificate's SHA-256
     * digest against the user-approved pin. Always rethrows [CertificateException] on mismatch.
     */
    private class PinnedTrustManager(
        private val delegate: X509TrustManager,
        private val expectedSha256: ByteArray,
        private val observer: ProbeObserver? = null,
    ) : X509TrustManager {
        init {
            require(expectedSha256.size == 32) { "SHA-256 pin must be 32 bytes" }
        }

        override fun checkClientTrusted(chain: Array<out X509Certificate>, authType: String) {
            delegate.checkClientTrusted(chain, authType)
        }

        override fun checkServerTrusted(chain: Array<out X509Certificate>, authType: String) {
            val leaf = chain.firstOrNull()
            observer?.observedLeaf = leaf
            try {
                delegate.checkServerTrusted(chain, authType)
            } catch (e: CertificateException) {
                val actual = leaf?.let { sha256Bytes(it) } ?: throw e
                if (!MessageDigest.isEqual(actual, expectedSha256)) {
                    throw e
                }
                observer?.matchedPin = true
            }
        }

        override fun getAcceptedIssuers(): Array<X509Certificate> = delegate.acceptedIssuers
    }

    /**
     * Delegates to the default platform HostnameVerifier first. Only if that rejects (e.g. a LAN
     * self-signed cert lacking an IP/local SAN), permits the connection when BOTH the hostname
     * matches the user-pinned host AND the peer leaf certificate SHA-256 strictly matches the pin.
     */
    private class PinnedHostnameVerifier(
        private val expectedHost: String,
        private val expectedSha256: ByteArray,
        private val observer: ProbeObserver? = null,
    ) : HostnameVerifier {
        private val defaultVerifier = HttpsURLConnection.getDefaultHostnameVerifier()

        override fun verify(hostname: String, session: SSLSession): Boolean {
            if (defaultVerifier.verify(hostname, session)) return true
            if (!hostname.equals(expectedHost, ignoreCase = true)) return false
            val leaf = runCatching { session.peerCertificates.firstOrNull() as? X509Certificate }.getOrNull()
                ?: return false
            val matched = MessageDigest.isEqual(sha256Bytes(leaf), expectedSha256)
            if (matched) observer?.matchedPin = true
            return matched
        }
    }
}
