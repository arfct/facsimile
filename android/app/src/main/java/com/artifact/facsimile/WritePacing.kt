package com.artifact.facsimile

/**
 * How a job's bytes go out on a link: in what size, how they are written, and how long to wait
 * after each. docs/plans/2026-12-13-fast-multi-printer.md, "Throughput", has the table.
 *
 * - [Mode.FAST]: write without response, the next write waiting only for the stack's callback.
 * - [Mode.ACKNOWLEDGED]: write with response; the printer's module sets the pace.
 * - [Mode.PACED]: write without response (or a socket write) with a pause after each.
 *
 * The CTP500 and the P1 keep their paths: their tests and protocol notes were made at those paces.
 */
data class WritePacing(val mode: Mode, val chunk: Int, val delayMs: Long) {
    enum class Mode(val label: String) {
        FAST("fast writes"),
        ACKNOWLEDGED("acknowledged writes"),
        PACED("paced writes"),
        /** A TCP stream to a network printer: large writes, TCP paces them. */
        NETWORK("network"),
    }

    companion object {
        /** The most one Low Energy write carries, whatever the MTU. */
        const val MAX_LE_CHUNK = 512
        /** The pause after each Low Energy write on the CTP500's paths. */
        const val LEGACY_LE_DELAY_MS = 8L
        /** RFCOMM writes for printers that take a stream: its credits pace it. */
        const val FAST_RFCOMM_CHUNK = 1024

        /**
         * A Low Energy link: [mtu] as negotiated; [writeNoResponse] and [writeAcked] what the write
         * characteristic allows; [escPosLink] when it is an ESC/POS-only service (FF00, 18F0, E7810A71).
         */
        fun le(profile: PrinterProfile, mtu: Int, writeNoResponse: Boolean, writeAcked: Boolean, escPosLink: Boolean): WritePacing {
            val payload = (mtu - 3).coerceIn(20, MAX_LE_CHUNK)
            return when {
                profile == PrinterProfile.P1 -> WritePacing(Mode.PACED, minOf(P1_CHUNK, payload), P1_CHUNK_DELAY_MS)
                // Bytes went missing on the NT-861 (2026-12-24), and a write without response reports no loss.
                profile == PrinterProfile.NT861 && writeAcked -> WritePacing(Mode.ACKNOWLEDGED, payload, 0)
                profile.escPosOnly && writeNoResponse -> WritePacing(Mode.FAST, payload, 0)
                profile.escPosOnly && writeAcked -> WritePacing(Mode.ACKNOWLEDGED, payload, 0)
                escPosLink && writeAcked -> WritePacing(Mode.ACKNOWLEDGED, payload, LEGACY_LE_DELAY_MS)
                else -> WritePacing(Mode.PACED, payload, LEGACY_LE_DELAY_MS)
            }
        }

        /** Writes to a network printer: what one TCP write takes at a time. */
        const val NETWORK_CHUNK = 16_384

        /** A TCP connection to a network printer, any model: no pause of our own. */
        fun network(): WritePacing = WritePacing(Mode.NETWORK, NETWORK_CHUNK, 0)

        /** Bluetooth Classic RFCOMM. */
        fun rfcomm(profile: PrinterProfile): WritePacing = when {
            profile == PrinterProfile.P1 -> WritePacing(Mode.PACED, P1_CHUNK, P1_CHUNK_DELAY_MS)
            profile.escPosOnly -> WritePacing(Mode.FAST, FAST_RFCOMM_CHUNK, 0)
            else -> WritePacing(Mode.PACED, EscPos.CHUNK_SIZE, EscPos.CHUNK_DELAY_MS)
        }
    }
}

/** XOFF (13) and XON (11) in what a printer sent: true to pause, false to resume, null when neither. The last wins. */
internal fun xonXoff(bytes: ByteArray): Boolean? {
    for (i in bytes.indices.reversed()) {
        when (bytes[i].toInt()) {
            0x13 -> return true
            0x11 -> return false
        }
    }
    return null
}

/** The per-job log line: bytes, rows, encoding, write path, seconds and KB/s (KB = 1,000 bytes). */
internal fun jobLine(printer: String, bytes: Int, rows: Int, encoding: String, path: String, elapsedMs: Long): String {
    val seconds = elapsedMs / 1000.0
    val rate = if (elapsedMs > 0) bytes / seconds / 1000.0 else 0.0
    return "Job $printer: $bytes bytes, $rows rows, $encoding, $path, ${"%.2f".format(java.util.Locale.US, seconds)} s, " +
        "${"%.1f".format(java.util.Locale.US, rate)} KB/s"
}
