package com.artifact.facsimile

import org.json.JSONObject
import java.io.ByteArrayOutputStream
import java.io.IOException
import java.io.InputStream
import java.net.Inet4Address
import java.net.Inet6Address
import java.net.InetAddress
import java.net.InetSocketAddress
import java.net.Socket

/**
 * The CrossPoint reader on the network, free of Android so it can be tested
 * (docs/plans/2026-12-13-crosspoint.md, decision 6): the address typed or
 * found, the discovery reply, and a small HTTP client for the reader's
 * file-transfer server.
 */
object ReaderNet {
    /** The reader's file-transfer server. */
    const val HTTP_PORT = 80
    /** The reader's discovery listener: `hello` in, `crosspoint (on <hostname>);<ws port>` back. */
    const val DISCOVERY_PORT = 8134
    val HELLO = "hello".toByteArray(Charsets.US_ASCII)
    /** How long discovery waits for replies. */
    const val DISCOVERY_MS = 2_000

    data class Endpoint(val host: String, val port: Int = HTTP_PORT) {
        /** For the Host header and the field: `host`, `host:port`, `[v6]:port`. */
        val text: String get() {
            val h = if (':' in host) "[$host]" else host
            return if (port == HTTP_PORT) h else "$h:$port"
        }
    }

    /**
     * The reader's address from what was typed: a name, an IPv4 or IPv6
     * address, with or without `:port`, `http://` and a path. Lower case.
     * Null when it is not an address.
     */
    fun parse(raw: String): Endpoint? {
        var s = raw.trim()
        if (s.contains("://")) s = s.substringAfter("://")
        s = s.substringBefore('/').substringBefore('?').substringBefore('#').trim().lowercase()
        if (s.isEmpty() || s.any { it.isWhitespace() || it == '@' }) return null
        val host: String
        var port = HTTP_PORT
        if (s.startsWith("[")) {
            val end = s.indexOf(']')
            if (end < 2) return null
            host = s.substring(1, end)
            val rest = s.substring(end + 1)
            if (rest.isNotEmpty()) port = (if (rest.startsWith(":")) port(rest.drop(1)) else null) ?: return null
            if (!host.all { it.isLetterOrDigit() || it == ':' || it == '.' || it == '%' }) return null
            return Endpoint(host, port)
        }
        val colons = s.count { it == ':' }
        if (colons > 1) {
            if (!s.all { it in '0'..'9' || it in 'a'..'f' || it == ':' || it == '.' || it == '%' }) return null
            return Endpoint(s, port) // bare IPv6
        }
        if (colons == 1) {
            port = port(s.substringAfter(':')) ?: return null
            host = s.substringBefore(':')
        } else host = s
        if (host.isEmpty() || host.startsWith('.') || host.endsWith('.') || ".." in host) return null
        if (!host.all { it in 'a'..'z' || it in '0'..'9' || it == '-' || it == '.' }) return null
        return Endpoint(host, port)
    }

    private fun port(s: String): Int? = s.toIntOrNull()?.takeIf { it in 1..65535 }

    /** An IPv4 address literal's four numbers; null for anything else. */
    fun ipv4(host: String): IntArray? {
        val parts = host.split('.')
        if (parts.size != 4) return null
        val n = parts.map { p -> p.takeIf { it.isNotEmpty() && it.length <= 3 && it.all(Char::isDigit) }?.toInt() ?: return null }
        return if (n.all { it in 0..255 }) n.toIntArray() else null
    }

    /**
     * A host the app may talk to the reader at, before it is looked up: an
     * IPv4 address in a private (RFC 1918) or link-local range, an IPv6
     * address that is unique-local or link-local, or a `.local` name. The
     * looked-up address is checked again with [isLocal].
     */
    fun isAllowedHost(host: String): Boolean {
        ipv4(host)?.let { return isLocalV4(it) }
        if (':' in host) return isLocalV6(host)
        return host.endsWith(".local") && host.length > ".local".length
    }

    fun isLocalV4(n: IntArray): Boolean = n[0] == 10 ||
        (n[0] == 172 && n[1] in 16..31) ||
        (n[0] == 192 && n[1] == 168) ||
        (n[0] == 169 && n[1] == 254)

    private fun isLocalV6(host: String): Boolean {
        val h = host.substringBefore('%').lowercase()
        val first = h.substringBefore(':').ifEmpty { return false }.padStart(4, '0')
        val word = first.toIntOrNull(16) ?: return false
        return (word and 0xFE00) == 0xFC00 || (word and 0xFFC0) == 0xFE80
    }

    /** A looked-up address on this network: private, link-local or unique-local. Never loopback. */
    fun isLocal(address: InetAddress): Boolean = when (address) {
        is Inet4Address -> isLocalV4(address.address.map { it.toInt() and 0xFF }.toIntArray())
        is Inet6Address -> {
            val b = address.address
            ((b[0].toInt() and 0xFE) == 0xFC) || ((b[0].toInt() and 0xFF) == 0xFE && (b[1].toInt() and 0xC0) == 0x80)
        }
        else -> false
    }

    /** The reader's name from a discovery reply, `crosspoint (on <hostname>);81`; null when it is not one. */
    fun parseReply(text: String): String? {
        val m = REPLY.matchEntire(text.trim()) ?: return null
        return m.groupValues[1]
    }

    private val REPLY = Regex("""crosspoint \(on (.*)\);(\d+)""")

    /**
     * Whether `GET /api/status` came from a CrossPoint reader: JSON with a
     * firmwareFamily, or the version and pluginApi older firmware has.
     */
    fun isReaderStatus(body: String): Boolean = try {
        val o = JSONObject(body)
        o.has("firmwareFamily") || (o.has("version") && o.has("pluginApi"))
    } catch (_: Exception) {
        false
    }

    /** Every address of [own]'s /24 but its own, for the unicast discovery sweep. */
    fun subnetHosts(own: String): List<String> {
        val n = ipv4(own) ?: return emptyList()
        val base = "${n[0]}.${n[1]}.${n[2]}"
        return (1..254).filter { it != n[3] }.map { "$base.$it" }
    }

    /** The broadcast address of [own] with a prefix of [prefix] bits; null outside 8..30. */
    fun broadcast(own: String, prefix: Int): String? {
        val n = ipv4(own) ?: return null
        if (prefix !in 8..30) return null
        val ip = n.fold(0L) { acc, b -> acc * 256 + b }
        val host = (1L shl (32 - prefix)) - 1
        val b = ip or host
        return listOf(24, 16, 8, 0).joinToString(".") { ((b shr it) and 0xFF).toString() }
    }

    // HTTP

    data class Response(val status: Int, val body: ByteArray) {
        val text: String get() = String(body, Charsets.UTF_8)
    }

    /**
     * One request's bytes: HTTP/1.0 with `Connection: close`, so the reader
     * answers without chunks and closes after. [body] null sends no
     * Content-Type or Content-Length.
     */
    fun requestBytes(method: String, path: String, endpoint: Endpoint, contentType: String? = null, body: ByteArray? = null): ByteArray {
        val head = StringBuilder()
            .append("$method $path HTTP/1.0\r\n")
            .append("Host: ${endpoint.text}\r\n")
            .append("User-Agent: Facsimile\r\n")
            .append("Connection: close\r\n")
        if (body != null) {
            if (contentType != null) head.append("Content-Type: $contentType\r\n")
            head.append("Content-Length: ${body.size}\r\n")
        }
        head.append("\r\n")
        return head.toString().toByteArray(Charsets.ISO_8859_1) + (body ?: ByteArray(0))
    }

    /** Status and body of a whole answer, read to the close. Chunked bodies are joined. */
    fun parseResponse(bytes: ByteArray): Response {
        val end = indexOf(bytes, CRLF2, 0)
        if (end < 0) throw IOException("no end to the reader's headers")
        val head = String(bytes, 0, end, Charsets.ISO_8859_1).split("\r\n")
        val status = head.first().split(' ').getOrNull(1)?.toIntOrNull() ?: throw IOException("not HTTP: ${head.first().take(40)}")
        val headers = head.drop(1).mapNotNull { line ->
            val i = line.indexOf(':')
            if (i <= 0) null else line.substring(0, i).trim().lowercase() to line.substring(i + 1).trim()
        }.toMap()
        var body = bytes.copyOfRange(end + 4, bytes.size)
        if (headers["transfer-encoding"]?.lowercase()?.contains("chunked") == true) body = dechunk(body)
        else headers["content-length"]?.toIntOrNull()?.let { if (it in 0..body.size) body = body.copyOf(it) }
        return Response(status, body)
    }

    private fun dechunk(b: ByteArray): ByteArray {
        val out = ByteArrayOutputStream()
        var at = 0
        while (at < b.size) {
            val lineEnd = indexOf(b, CRLF, at).takeIf { it >= 0 } ?: break
            val size = String(b, at, lineEnd - at, Charsets.ISO_8859_1).substringBefore(';').trim().toIntOrNull(16) ?: break
            if (size == 0) break
            val start = lineEnd + 2
            if (start + size > b.size) throw IOException("chunk past the end")
            out.write(b, start, size)
            at = start + size + 2
        }
        return out.toByteArray()
    }

    private val CRLF = byteArrayOf(13, 10)
    private val CRLF2 = byteArrayOf(13, 10, 13, 10)

    private fun indexOf(b: ByteArray, what: ByteArray, from: Int): Int {
        outer@ for (i in from..b.size - what.size) {
            for (j in what.indices) if (b[i + j] != what[j]) continue@outer
            return i
        }
        return -1
    }

    /**
     * One request on its own socket ([socket], made by the caller so it can
     * be bound to Wi-Fi), to [address]. Plain sockets are outside Android's
     * cleartext policy, which is why the reader is reached this way and not
     * through HttpURLConnection: the address check is the app's own.
     */
    fun send(
        socket: Socket,
        address: InetSocketAddress,
        endpoint: Endpoint,
        method: String,
        path: String,
        contentType: String? = null,
        body: ByteArray? = null,
        connectMs: Int = 5_000,
        readMs: Int = 20_000,
        limit: Int = 1 shl 20,
    ): Response = socket.use { s ->
        s.connect(address, connectMs)
        s.soTimeout = readMs
        s.getOutputStream().apply {
            write(requestBytes(method, path, endpoint, contentType, body))
            flush()
        }
        parseResponse(readAll(s.getInputStream(), limit))
    }

    /** To the close, or to the end of the body its Content-Length gives, whichever comes first. */
    private fun readAll(input: InputStream, limit: Int): ByteArray {
        val out = ByteArrayOutputStream()
        val buf = ByteArray(4096)
        var expected = -1
        while (true) {
            val n = input.read(buf)
            if (n < 0) break
            out.write(buf, 0, n)
            if (out.size() > limit) throw IOException("the reader's answer is too long")
            if (expected < 0) expected = expectedLength(out.toByteArray())
            if (expected >= 0 && out.size() >= expected) break
        }
        return out.toByteArray()
    }

    /** Header bytes plus Content-Length, once the headers are in and give one; else -1. */
    private fun expectedLength(b: ByteArray): Int {
        val end = indexOf(b, CRLF2, 0)
        if (end < 0) return -1
        val length = String(b, 0, end, Charsets.ISO_8859_1).split("\r\n")
            .firstOrNull { it.lowercase().startsWith("content-length:") }
            ?.substringAfter(':')?.trim()?.toIntOrNull() ?: return -1
        return end + 4 + length
    }
}
