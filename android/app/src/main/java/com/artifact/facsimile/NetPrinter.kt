package com.artifact.facsimile

import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitAll
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.sync.Semaphore
import kotlinx.coroutines.sync.withPermit
import kotlinx.coroutines.withContext
import java.io.IOException
import java.net.InetSocketAddress
import java.net.Socket
import kotlin.concurrent.thread

/**
 * Receipt printers on the network: raw ESC/POS on TCP 9100, as the NETUM NT-861 takes it over
 * Ethernet (devices/netum-nt-861/README.md). docs/plans/2026-12-13-network-printers.md.
 *
 * A network printer's address is `host:port`. The pure parts (address, status, identity, subnet)
 * are here, free of Android, so they can be tested.
 */
object NetPrinter {
    const val PORT = 9100
    /** Connect timeout for a job or an address typed in. */
    const val CONNECT_MS = 4_000
    /** Connect timeout for each host in the subnet search. */
    const val SEARCH_CONNECT_MS = 600
    /** Hosts tried at once in the search (each is asked IPP on 631 first, so 64 keep it near 5 s). */
    const val SEARCH_PARALLEL = 64
    /** How long a status reply is waited for. */
    const val STATUS_MS = 1_500L
    /** How long each `GS I` reply is waited for. */
    const val IDENTITY_MS = 800L

    /** DLE EOT 1: transmit printer status. */
    val STATUS = byteArrayOf(0x10, 0x04, 0x01)
    /** GS I 66: the maker (`ZYWELL` on the NT-861). */
    val MAKER = byteArrayOf(0x1D, 0x49, 66)
    /** GS I 67: the model (`P80-Serials` on the NT-861). */
    val MODEL = byteArrayOf(0x1D, 0x49, 67)

    enum class Status(val label: String) { ONLINE("ONLINE"), OFFLINE("OFFLINE"), NONE("NO STATUS") }

    /**
     * DLE EOT 1's reply, Epson's printer status `0xx1xx10`: bit 3 set is offline (cover open,
     * paper out, an error). Nothing that fits the pattern: no status.
     */
    fun parseStatus(reply: ByteArray): Status {
        val b = reply.lastOrNull { (it.toInt() and 0x93) == 0x12 }?.toInt() ?: return Status.NONE
        return if (b and 0x08 != 0) Status.OFFLINE else Status.ONLINE
    }

    /** A `GS I` reply as text: Epson's `_` … `NUL` wrapping or bare text, trimmed; null when empty. */
    fun parseIdentity(reply: ByteArray): String? {
        var bytes = reply.toList()
        val nul = bytes.indexOf(0.toByte())
        if (nul >= 0) bytes = bytes.subList(0, nul)
        if (bytes.firstOrNull() == '_'.code.toByte()) bytes = bytes.drop(1)
        val text = bytes.filter { it in 0x20..0x7E }.map { it.toInt().toChar() }.joinToString("").trim()
        return text.ifEmpty { null }
    }

    /**
     * ZYWELL or P80-Serials is the NT-861; EPSON with a TM-m30III model (the TM-m30III-H too) the
     * TM-m30III, any other EPSON the generic profile; a NETUM name the NT-861; anything else
     * answering on 9100 a generic 80 mm printer.
     */
    fun profileFor(maker: String?, model: String?): PrinterProfile {
        val m = "${maker.orEmpty()} ${model.orEmpty()}".uppercase()
        return when {
            "ZYWELL" in m || "P80" in m -> PrinterProfile.NT861
            "EPSON" in maker.orEmpty().uppercase() -> if ("TM-M30III" in model.orEmpty().uppercase()) PrinterProfile.TM_M30III else PrinterProfile.ESCPOS80
            PrinterProfile.forName(m) == PrinterProfile.NT861 -> PrinterProfile.NT861
            else -> PrinterProfile.ESCPOS80
        }
    }

    /** The name a found printer gets. */
    fun nameFor(profile: PrinterProfile): String = when (profile) {
        PrinterProfile.NT861 -> "NT-861"
        PrinterProfile.TM_M30III -> "TM-M30III"
        else -> "ESC/POS PRINTER"
    }

    /** `host`, `host:port` or `[v6]:port` to host and port; null when it is not an address. */
    fun parseAddress(text: String): Pair<String, Int>? {
        val s = text.trim()
        if (s.isEmpty() || s.any { it.isWhitespace() || it == '/' }) return null
        if (s.startsWith("[")) {
            val end = s.indexOf(']')
            if (end < 2) return null
            val host = s.substring(1, end)
            val rest = s.substring(end + 1)
            if (rest.isEmpty()) return host to PORT
            return if (rest.startsWith(":")) port(rest.drop(1))?.let { host to it } else null
        }
        val colons = s.count { it == ':' }
        if (colons > 1) return s to PORT // bare IPv6
        if (colons == 0) return s to PORT
        val host = s.substringBefore(':')
        if (host.isEmpty()) return null
        return port(s.substringAfter(':'))?.let { host to it }
    }

    private fun port(s: String): Int? = s.toIntOrNull()?.takeIf { it in 1..65535 }

    /** The stored address: `host:port`. */
    fun formatAddress(host: String, port: Int): String = if (':' in host) "[$host]:$port" else "$host:$port"

    /** Every other host of [own]'s /24 (a wider or narrower mask is held to the /24), `.1` to `.254`. */
    fun subnetHosts(own: String): List<String> {
        val parts = own.split('.').map { it.toIntOrNull() ?: return emptyList() }
        if (parts.size != 4 || parts.any { it !in 0..255 }) return emptyList()
        val base = parts.take(3).joinToString(".")
        return (1..254).filter { it != parts[3] }.map { "$base.$it" }
    }

    /** Orders dotted addresses by number. */
    fun sortKey(host: String): Long =
        host.split('.').mapNotNull { it.toLongOrNull() }.takeIf { it.size == 4 }?.fold(0L) { acc, n -> acc * 256 + n } ?: Long.MAX_VALUE

    /** What answered at an address. */
    data class Probe(val host: String, val port: Int, val status: Status, val maker: String?, val model: String?, val standard: String? = null) {
        val profile: PrinterProfile get() = profileFor(maker, model)
        val address: String get() = formatAddress(host, port)

        /**
         * It answered the status or a `GS I` question, so it speaks ESC/POS. A standard printer's
         * raw port (9100 on most office laser and inkjet printers) answers neither, and prints
         * ESC/POS as text. One that said over IPP it is a standard printer ([standard], its make and
         * model) was asked nothing on 9100.
         */
        val answers: Boolean get() = standard == null && (status != Status.NONE || maker != null || model != null)
    }

    /** Why a job was not sent to a printer that answers nothing. */
    const val NOT_RECEIPT_PRINTER = "not a receipt printer: it answered neither the status nor GS I"

    /**
     * Asks [host] over IPP ([Ipp.standardPrinter], on [ippPort]) first: a standard printer is
     * returned as one ([Probe.standard]) and nothing is sent to [port]. Otherwise connects to
     * [host]:[port], asks status and `GS I 66`/`67`, closes. Null when it does not take a
     * connection. Nothing but those three questions is sent.
     */
    suspend fun probe(host: String, port: Int = PORT, connectMs: Int = CONNECT_MS, ippPort: Int = Ipp.PORT): Probe? {
        Ipp.standardPrinter(host, ippPort, connectMs)?.let { return Probe(host, port, Status.NONE, null, null, standard = it) }
        return ask(host, port, connectMs)
    }

    /** Status and `GS I 66`/`67` on [host]:[port], with no IPP question first. */
    private suspend fun ask(host: String, port: Int, connectMs: Int): Probe? {
        val l = TcpLink(host, port, connectMs)
        return try {
            l.open()
            val status = parseStatus(l.request(STATUS, STATUS_MS))
            val maker = parseIdentity(l.request(MAKER, IDENTITY_MS))
            val model = parseIdentity(l.request(MODEL, IDENTITY_MS))
            Probe(host, port, status, maker, model)
        } catch (_: IOException) {
            null
        } finally {
            l.close()
        }
    }

    /**
     * A host that says over IPP it is a standard printer throws [NOT_RECEIPT_PRINTER] with nothing
     * sent to [port]. Otherwise one job on one connection: DLE EOT 1 first (OFFLINE throws and sends nothing more). With no
     * reply, `GS I 66` is asked; no reply to that either throws [NOT_RECEIPT_PRINTER] and the job
     * is not sent, because a standard printer on 9100 would print it as text. Then every byte of
     * [job], then close. Returns the status.
     */
    suspend fun sendJob(host: String, port: Int, job: ByteArray, xon: Boolean, connectMs: Int = CONNECT_MS, ippPort: Int = Ipp.PORT, progress: (PrintSent) -> Unit = {}): Status {
        if (Ipp.standardPrinter(host, ippPort, connectMs) != null) throw PrinterException(NOT_RECEIPT_PRINTER)
        val l = TcpLink(host, port, connectMs)
        try {
            l.open()
            val status = parseStatus(l.request(STATUS, STATUS_MS))
            if (status == Status.OFFLINE) throw PrinterException("the printer is offline (out of paper or the lid is open?)")
            if (status == Status.NONE && parseIdentity(l.request(MAKER, IDENTITY_MS)) == null) throw PrinterException(NOT_RECEIPT_PRINTER)
            l.writeJob(job, progress, flow = false, xon = xon)
            return status
        } finally {
            l.close()
        }
    }

    /**
     * Each of [hosts], [SEARCH_PARALLEL] at a time: IPP on [ippPort] first, and a standard printer
     * is left out with nothing sent to [port]; then TCP 9100, and each that connects is probed, and
     * only those that answer are found.
     */
    suspend fun search(hosts: List<String>, port: Int = PORT, ippPort: Int = Ipp.PORT, onFound: (Probe) -> Unit = {}): List<Probe> = coroutineScope {
        val gate = Semaphore(SEARCH_PARALLEL)
        hosts.map { h ->
            async {
                gate.withPermit {
                    if (Ipp.standardPrinter(h, ippPort, SEARCH_CONNECT_MS) != null) null
                    else if (!reachable(h, port, SEARCH_CONNECT_MS)) null
                    else ask(h, port, CONNECT_MS)?.takeIf { it.answers }?.also(onFound)
                }
            }
        }.awaitAll().filterNotNull()
    }

    /** Takes a TCP connection on [port] within [timeoutMs]; closed at once, nothing sent. */
    suspend fun reachable(host: String, port: Int, timeoutMs: Int): Boolean = withContext(Dispatchers.IO) {
        try {
            Socket().use { it.connect(InetSocketAddress(host, port), timeoutMs) }
            true
        } catch (_: Exception) {
            false
        }
    }
}

/**
 * One TCP connection to a network printer, for one job: the whole job in large writes, no pause
 * of our own (TCP paces it), XON/XOFF still honoured. Opened for each job and closed after.
 */
class TcpLink(private val host: String, private val port: Int, private val connectMs: Int = NetPrinter.CONNECT_MS) : PrinterLink() {
    @Volatile private var socket: Socket? = null
    override val pacing: WritePacing get() = WritePacing.network()

    override suspend fun open() = withContext(Dispatchers.IO) {
        val s = Socket()
        try {
            s.tcpNoDelay = true
            s.connect(InetSocketAddress(host, port), connectMs)
        } catch (e: Exception) {
            runCatching { s.close() }
            throw PrinterException("no printer at ${NetPrinter.formatAddress(host, port)}")
        }
        socket = s
        thread(name = "printer-tcp-read", isDaemon = true) {
            val buf = ByteArray(256)
            try {
                val input = s.getInputStream()
                while (true) {
                    val n = input.read(buf)
                    if (n < 0) break
                    if (n > 0) inbox.add(buf.copyOf(n))
                }
            } catch (_: IOException) {
            }
        }
        Unit
    }

    override suspend fun send(chunk: ByteArray) = withContext(Dispatchers.IO) {
        val s = socket ?: throw PrinterException("not connected")
        try {
            s.getOutputStream().write(chunk)
            s.getOutputStream().flush()
        } catch (e: IOException) {
            close()
            throw PrinterException("lost the printer while sending")
        }
    }

    override fun close() {
        val s = socket ?: return
        socket = null
        runCatching { s.shutdownOutput() }
        runCatching { s.close() }
    }
}
