package com.artifact.facsimile

import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import java.io.ByteArrayOutputStream
import java.net.InetSocketAddress
import java.net.Socket
import java.net.SocketTimeoutException
import java.util.concurrent.ConcurrentHashMap

/**
 * The IPP question asked on TCP 631 before any byte goes to a host's 9100 (#140): a standard
 * laser or inkjet printer takes raw jobs on 9100 and prints even the ESC/POS status question as a
 * page of text, but it also answers IPP Get-Printer-Attributes with the page formats it prints
 * (PDF, PostScript, PCL, PWG raster, URF). A receipt printer has no IPP, or answers it with an
 * error (the TM-m30III: server-error-version-not-supported). docs/plans/2026-12-13-network-printers.md.
 *
 * The request and the reply are encoded by hand: only what the question needs.
 */
object Ipp {
    const val PORT = 631
    const val PATH = "/ipp/print"
    /** The whole question, connect and reply, is given this long. */
    const val TIMEOUT_MS = 1_000

    /** A page format no receipt printer takes. */
    val PAGE_FORMATS = setOf(
        "application/pdf", "application/postscript", "application/vnd.hp-pcl", "application/vnd.hp-pclxl",
        "image/pwg-raster", "image/urf", "application/pclm",
    )

    /** What a Get-Printer-Attributes reply says. */
    data class Answer(val status: Int, val makeAndModel: String?, val formats: List<String>)

    /** The host and port as a URI or a Host header has them. */
    private fun authority(host: String, port: Int): String {
        val h = if (':' in host) "[$host]" else host
        return if (port == PORT) h else "$h:$port"
    }

    /** The IPP/1.1 Get-Printer-Attributes body asking for the make and model and the formats. */
    fun request(host: String, port: Int = PORT, requestId: Int = 1): ByteArray {
        val out = ByteArrayOutputStream()
        fun u16(n: Int) { out.write(n shr 8 and 0xFF); out.write(n and 0xFF) }
        fun attr(tag: Int, name: String, value: String) {
            val n = name.toByteArray(Charsets.UTF_8)
            val v = value.toByteArray(Charsets.UTF_8)
            out.write(tag); u16(n.size); out.write(n); u16(v.size); out.write(v)
        }
        out.write(1); out.write(1) // version 1.1
        u16(0x000B) // Get-Printer-Attributes
        u16(requestId ushr 16); u16(requestId and 0xFFFF)
        out.write(0x01) // operation-attributes-tag
        attr(0x47, "attributes-charset", "utf-8")
        attr(0x48, "attributes-natural-language", "en")
        attr(0x45, "printer-uri", "ipp://${authority(host, port)}$PATH")
        attr(0x44, "requested-attributes", "printer-make-and-model")
        attr(0x44, "", "document-format-supported")
        out.write(0x03) // end-of-attributes-tag
        return out.toByteArray()
    }

    /** The HTTP POST carrying [request]. */
    fun httpRequest(host: String, port: Int = PORT): ByteArray {
        val body = request(host, port)
        val head = "POST $PATH HTTP/1.1\r\nHost: ${authority(host, port)}\r\nContent-Type: application/ipp\r\n" +
            "Content-Length: ${body.size}\r\nConnection: close\r\n\r\n"
        return head.toByteArray(Charsets.US_ASCII) + body
    }

    /**
     * An HTTP response's status code and body (Content-Length, chunked, or up to the close when
     * [closed]); null while it is incomplete or when it is not HTTP.
     */
    fun parseHttp(raw: ByteArray, closed: Boolean): Pair<Int, ByteArray>? {
        val end = indexOf(raw, "\r\n\r\n".toByteArray(), 0)
        if (end < 0) return null
        val lines = String(raw, 0, end, Charsets.ISO_8859_1).split("\r\n")
        val parts = lines[0].split(' ')
        if (parts.size < 2 || !parts[0].startsWith("HTTP/")) return null
        val code = parts[1].toIntOrNull() ?: return null
        val headers = lines.drop(1).mapNotNull { l ->
            val c = l.indexOf(':')
            if (c <= 0) null else l.substring(0, c).trim().lowercase() to l.substring(c + 1).trim()
        }.toMap()
        val body = raw.copyOfRange(end + 4, raw.size)
        if (headers["transfer-encoding"]?.lowercase()?.contains("chunked") == true) return dechunk(body)?.let { code to it }
        headers["content-length"]?.toIntOrNull()?.let { n -> return if (body.size >= n) code to body.copyOf(n) else null }
        return if (closed) code to body else null
    }

    private fun dechunk(b: ByteArray): ByteArray? {
        val out = ByteArrayOutputStream()
        var i = 0
        while (true) {
            val eol = indexOf(b, "\r\n".toByteArray(), i)
            if (eol < 0) return null
            val size = String(b, i, eol - i, Charsets.ISO_8859_1).substringBefore(';').trim().toIntOrNull(16) ?: return null
            if (size == 0) return out.toByteArray()
            val start = eol + 2
            if (start + size + 2 > b.size) return null
            out.write(b, start, size)
            i = start + size + 2
        }
    }

    private fun indexOf(a: ByteArray, needle: ByteArray, from: Int): Int {
        outer@ for (i in from..a.size - needle.size) {
            for (j in needle.indices) if (a[i + j] != needle[j]) continue@outer
            return i
        }
        return -1
    }

    /** An IPP response's status, printer-make-and-model and document-format-supported; null when it does not parse. */
    fun parse(body: ByteArray): Answer? {
        if (body.size < 9) return null
        fun u16(at: Int) = (body[at].toInt() and 0xFF shl 8) or (body[at + 1].toInt() and 0xFF)
        val status = u16(2)
        var i = 8
        var make: String? = null
        val formats = mutableListOf<String>()
        var name = ""
        while (i < body.size) {
            val tag = body[i].toInt() and 0xFF
            i++
            if (tag == 0x03) return Answer(status, make, formats)
            if (tag < 0x10) continue // a group's delimiter
            if (i + 2 > body.size) return null
            val nameLen = u16(i); i += 2
            if (i + nameLen + 2 > body.size) return null
            if (nameLen > 0) name = String(body, i, nameLen, Charsets.UTF_8)
            i += nameLen
            val valueLen = u16(i); i += 2
            if (i + valueLen > body.size) return null
            val value = String(body, i, valueLen, Charsets.UTF_8)
            i += valueLen
            when (name) {
                "printer-make-and-model" -> if (make == null && (tag == 0x41 || tag == 0x42)) make = value
                "document-format-supported" -> if (tag == 0x49) formats += value
            }
        }
        return null
    }

    /**
     * A standard printer: it answered successful-ok and prints a page format. An Epson TM- is a
     * receipt printer whatever it answers.
     */
    fun isStandardPrinter(a: Answer): Boolean {
        val m = a.makeAndModel.orEmpty().uppercase()
        if ("EPSON" in m && "TM-" in m) return false
        return a.status in 0x0000..0x00FF && a.formats.any { it.trim().lowercase() in PAGE_FORMATS }
    }

    /** What a host answered, kept for the app's run: its make and model when it is a standard printer. */
    private data class Verdict(val standard: String?)
    private val verdicts = ConcurrentHashMap<String, Verdict>()

    /** Forgets what each host answered (tests). */
    fun forget() = verdicts.clear()

    /**
     * Asks [host] on [port] for its attributes. Its make and model (or `STANDARD PRINTER`) when it
     * is a standard printer; null when it is not or does not say (631 closed, no reply within
     * [timeoutMs], an HTTP or IPP error, a reply that does not parse). A host that answered is
     * remembered; one that did not is asked again next time.
     */
    suspend fun standardPrinter(host: String, port: Int = PORT, connectMs: Int = TIMEOUT_MS, timeoutMs: Int = TIMEOUT_MS): String? {
        val key = "$host|$port"
        verdicts[key]?.let { return it.standard }
        val answered = ask(host, port, minOf(connectMs, timeoutMs), timeoutMs) ?: return null
        val (code, body) = answered
        val answer = if (code == 200) parse(body) else null
        val standard = answer?.takeIf { isStandardPrinter(it) }?.let { it.makeAndModel?.trim()?.ifEmpty { null } ?: "STANDARD PRINTER" }
        verdicts[key] = Verdict(standard)
        return standard
    }

    /** One POST on its own connection; the HTTP status and body, or null with no complete reply in time. */
    private suspend fun ask(host: String, port: Int, connectMs: Int, timeoutMs: Int): Pair<Int, ByteArray>? = withContext(Dispatchers.IO) {
        val deadline = System.currentTimeMillis() + timeoutMs
        try {
            Socket().use { s ->
                s.connect(InetSocketAddress(host, port), connectMs.coerceAtLeast(1))
                s.getOutputStream().apply { write(httpRequest(host, port)); flush() }
                val raw = ByteArrayOutputStream()
                val buf = ByteArray(4096)
                val input = s.getInputStream()
                var reply: Pair<Int, ByteArray>? = null
                while (reply == null) {
                    val left = deadline - System.currentTimeMillis()
                    if (left <= 0) break
                    s.soTimeout = left.toInt()
                    val n = try { input.read(buf) } catch (_: SocketTimeoutException) { break }
                    if (n < 0) {
                        reply = parseHttp(raw.toByteArray(), closed = true)
                        break
                    }
                    raw.write(buf, 0, n)
                    reply = parseHttp(raw.toByteArray(), closed = false)
                }
                reply
            }
        } catch (_: Exception) {
            null
        }
    }
}
