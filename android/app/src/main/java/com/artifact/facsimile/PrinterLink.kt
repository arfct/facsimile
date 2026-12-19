package com.artifact.facsimile

import android.annotation.SuppressLint
import android.bluetooth.BluetoothAdapter
import android.bluetooth.BluetoothDevice
import android.bluetooth.BluetoothGatt
import android.bluetooth.BluetoothGattCallback
import android.bluetooth.BluetoothGattCharacteristic
import android.bluetooth.BluetoothGattDescriptor
import android.bluetooth.BluetoothProfile
import android.bluetooth.BluetoothSocket
import android.bluetooth.BluetoothStatusCodes
import android.content.Context
import android.os.Build
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeout
import java.io.ByteArrayOutputStream
import java.io.IOException
import java.util.UUID
import kotlin.concurrent.thread

class PrinterException(message: String) : IOException(message)

/** Bytes the printer has sent and nobody has read yet. */
class Inbox {
    private val buffer = ByteArrayOutputStream()

    @Synchronized
    fun add(bytes: ByteArray) = buffer.write(bytes)

    @Synchronized
    fun take(): ByteArray = buffer.toByteArray().also { buffer.reset() }
}

/**
 * One connection to a printer. Writes are chunked and paced as [pacing] says; with [flow] the
 * printer's cat-dialect pause and resume packets hold sending off, and with [xon] its XOFF and
 * XON. As CTP500-Print-Server's transport.py. The P1 takes chunks of at most 180 bytes, 4 ms
 * apart, on either transport.
 */
abstract class PrinterLink {
    protected val inbox = Inbox()
    private var pending = ByteArray(0)
    private var pausedSince: Long? = null

    /** Sets the pacing; the printer's model, once known. */
    var profile: PrinterProfile = PrinterProfile.CTP500

    /** A3 replies read while writing or waiting, and the flags of the last one. */
    private var stateReplies = 0
    private var lastStateFlags: Int? = null

    abstract suspend fun open()
    abstract fun close()
    /** How writes go on this link, known once it is open. */
    abstract val pacing: WritePacing
    protected abstract suspend fun send(chunk: ByteArray)

    suspend fun write(data: ByteArray, flow: Boolean, xon: Boolean = false) {
        var sent = 0
        pausedSince = null
        if (xon) inbox.take()
        val p = pacing
        while (sent < data.size) {
            if (flow) readFlow()
            if (xon) xonXoff(inbox.take())?.let { pause -> pausedSince = if (pause) (pausedSince ?: System.currentTimeMillis()) else null }
            if (flow || xon) {
                val since = pausedSince
                if (since != null) {
                    if (System.currentTimeMillis() - since > 20_000) throw PrinterException("the printer stopped taking paper (out of paper or lid open?)")
                    delay(if (xon) 5 else 20)
                    continue
                }
            }
            val end = minOf(data.size, sent + p.chunk)
            send(data.copyOfRange(sent, end))
            sent = end
            written = end
            if (p.delayMs > 0) delay(p.delayMs)
        }
    }

    /** Bytes of the write under way, or of the last one, handed to the link. */
    @Volatile var written = 0
        private set

    /** [write] of a print job, telling [progress] how much of it went: part once the first bytes go, all at the end. */
    suspend fun writeJob(data: ByteArray, progress: (PrintSent) -> Unit, flow: Boolean, xon: Boolean = false) {
        written = 0
        try {
            write(data, flow, xon)
            progress(PrintSent.ALL)
        } catch (e: Throwable) {
            progress(if (written > 0) PrintSent.PART else PrintSent.NOTHING)
            throw e
        }
    }

    /** How many state replies have come in so far; pass it to [awaitState] before writing a job. */
    fun stateMark(): Int {
        readFlow()
        return stateReplies
    }

    /**
     * Waits for a state reply after [mark]: the job's closing A3 is answered when
     * the printer gets there. Returns that reply's first byte, or null when none came.
     */
    suspend fun awaitState(mark: Int, timeoutMs: Long): Int? {
        val deadline = System.currentTimeMillis() + timeoutMs
        while (true) {
            readFlow()
            if (stateReplies > mark) return lastStateFlags ?: 0
            if (System.currentTimeMillis() >= deadline) return null
            delay(20)
        }
    }

    /** Reads pause, resume and state replies from what came in, keeping a packet cut in half for next time. */
    private fun readFlow() {
        val incoming = inbox.take()
        if (incoming.isEmpty()) return
        val data = pending + incoming
        val packets = CatProtocol.parsePackets(data)
        for (p in packets) {
            if (p.cmd == CatProtocol.FLOW && p.payload.isNotEmpty()) {
                pausedSince = if (p.payload[0].toInt() != 0) (pausedSince ?: System.currentTimeMillis()) else null
            } else if (p.cmd == CatProtocol.DEVICE_STATE) {
                stateReplies++
                lastStateFlags = p.payload.firstOrNull()?.let { it.toInt() and 0xFF }
            }
        }
        val rest = data.copyOfRange(packets.lastOrNull()?.end ?: 0, data.size)
        pending = if (rest.size > 512) rest.copyOfRange(rest.size - 512, rest.size) else rest
    }

    /** Sends [command] and collects what comes back until the line goes quiet for 250 ms. */
    suspend fun request(command: ByteArray, timeoutMs: Long): ByteArray {
        inbox.take()
        pending = ByteArray(0)
        send(command)
        val reply = ByteArrayOutputStream()
        val deadline = System.currentTimeMillis() + timeoutMs
        var lastAt = 0L
        while (System.currentTimeMillis() < deadline) {
            val got = inbox.take()
            val now = System.currentTimeMillis()
            if (got.isNotEmpty()) {
                reply.write(got)
                lastAt = now
            } else if (lastAt > 0 && now - lastAt > 250) {
                break
            }
            delay(20)
        }
        return reply.toByteArray()
    }
}

/**
 * Bluetooth Low Energy: service AE30 (some units AF30), write AE01 without
 * response, notifications on AE02, for the cat dialect; the ISSC UART or an
 * ESC/POS-only service otherwise. High connection priority once connected.
 */
@SuppressLint("MissingPermission")
class BleLink(private val context: Context, private val device: BluetoothDevice) : PrinterLink() {
    private var gatt: BluetoothGatt? = null
    private var writer: BluetoothGattCharacteristic? = null
    @Volatile private var notifyUuid: UUID = NOTIFY
    /** True when the printer is reached through the ISSC UART service, which carries either dialect. */
    @Volatile var isUart = false
        private set
    private var mtu = 23
    private val ops = Mutex()
    private var connected: CompletableDeferred<Boolean>? = null
    private var discovered: CompletableDeferred<Boolean>? = null
    private var op: CompletableDeferred<Int>? = null
    private var mtuDone: CompletableDeferred<Int>? = null

    /** True when the printer is reached through an ESC/POS-only service (Phomemo's FF00, 18F0, E7810A71). */
    @Volatile var isEscPos = false
        private set
    /** Chosen once the link is open: [WritePacing.le]. */
    override var pacing: WritePacing = WritePacing.le(PrinterProfile.CTP500, 23, writeNoResponse = true, writeAcked = false, escPosLink = false)
        private set

    private val callback = object : BluetoothGattCallback() {
        override fun onConnectionStateChange(g: BluetoothGatt, status: Int, newState: Int) {
            if (newState == BluetoothProfile.STATE_CONNECTED && status == BluetoothGatt.GATT_SUCCESS) {
                connected?.complete(true)
            } else {
                connected?.complete(false)
                discovered?.complete(false)
                op?.complete(-1)
                mtuDone?.complete(23)
                closed = true
            }
        }

        override fun onServicesDiscovered(g: BluetoothGatt, status: Int) {
            discovered?.complete(status == BluetoothGatt.GATT_SUCCESS)
        }

        override fun onMtuChanged(g: BluetoothGatt, mtu: Int, status: Int) {
            mtuDone?.complete(if (status == BluetoothGatt.GATT_SUCCESS) mtu else 23)
        }

        override fun onCharacteristicWrite(g: BluetoothGatt, c: BluetoothGattCharacteristic, status: Int) {
            op?.complete(status)
        }

        override fun onReadRemoteRssi(g: BluetoothGatt, value: Int, status: Int) {
            if (status == BluetoothGatt.GATT_SUCCESS) rssi = value
        }

        override fun onDescriptorWrite(g: BluetoothGatt, d: BluetoothGattDescriptor, status: Int) {
            op?.complete(status)
        }

        override fun onCharacteristicChanged(g: BluetoothGatt, c: BluetoothGattCharacteristic, value: ByteArray) {
            if (c.uuid == notifyUuid) inbox.add(value)
        }

        @Deprecated("Before API 33")
        @Suppress("DEPRECATION")
        override fun onCharacteristicChanged(g: BluetoothGatt, c: BluetoothGattCharacteristic) {
            if (Build.VERSION.SDK_INT < 33 && c.uuid == notifyUuid) c.value?.let(inbox::add)
        }
    }

    @Volatile private var closed = false

    /** Signal strength in dBm, as last read; null until the printer answers. How near it is. */
    @Volatile var rssi: Int? = null
        private set

    /** Asks for the signal strength; [rssi] has it when the printer answers. */
    fun readRssi() {
        runCatching { gatt?.readRemoteRssi() }
    }

    override suspend fun open() {
        val c = CompletableDeferred<Boolean>().also { connected = it }
        gatt = withContext(Dispatchers.Main) { connectLe() }
        val g = gatt ?: throw PrinterException("could not connect")
        if (!withTimeoutOrFalse(12_000) { c.await() }) throw PrinterException("could not connect").also { close() }
        // A short connection interval: more packets a second. Asked of every printer; it changes only the interval.
        runCatching { g.requestConnectionPriority(BluetoothGatt.CONNECTION_PRIORITY_HIGH) }
        val d = CompletableDeferred<Boolean>().also { discovered = it }
        if (!g.discoverServices() || !withTimeoutOrFalse(10_000) { d.await() }) throw PrinterException("could not read the printer's services").also { close() }
        // AE30 on most units, but the P1 advertises AF30 with AE30 primary: whichever holds AE01 and AE02.
        g.services.forEach { s ->
            logInfo(Tag.PRINTER, "Service ${s.uuid}: " + s.characteristics.joinToString { "${it.uuid} props ${it.properties}" })
        }
        // The cat printers' AE01/AE02 (in AE30, or AF30 on the P1), else the ISSC transparent UART that
        // some CTP500s ("Stone Printer") carry over Low Energy instead.
        val all = SERVICES.mapNotNull { g.getService(it) } + g.services
        val cat = all.firstOrNull { it.getCharacteristic(WRITE) != null && it.getCharacteristic(NOTIFY) != null }
        // A printer that speaks only ESC/POS (the Phomemo M02, NETUM NT-861) is not asked in the cat
        // dialect: its own ESC/POS service first, else the ISSC UART.
        val escPos = ESC_POS.firstNotNullOfOrNull { (s, wr, nt) ->
            g.getService(s)?.let { svc -> svc.getCharacteristic(wr)?.let { it to nt?.let(svc::getCharacteristic) } }
        }
        val service = cat?.takeUnless { profile.escPosOnly && escPos != null }
        val (w, n) = when {
            service != null -> service.getCharacteristic(WRITE) to service.getCharacteristic(NOTIFY)
            escPos != null -> escPos
            else -> g.getService(ISSC_SERVICE).let { it?.getCharacteristic(ISSC_WRITE) to it?.getCharacteristic(ISSC_NOTIFY) }
        }
        writer = w
        val notify = n
        isEscPos = service == null && escPos != null
        if (writer == null || (notify == null && !isEscPos)) {
            close()
            throw PrinterException("not a printer this app knows")
        }
        notify?.let { notifyUuid = it.uuid }
        isUart = service == null && !isEscPos
        val props = w!!.properties
        val m = CompletableDeferred<Int>().also { mtuDone = it }
        mtu = if (g.requestMtu(247)) withTimeoutOr(5_000, 23) { m.await() } else 23
        pacing = WritePacing.le(
            profile, mtu,
            writeNoResponse = props and BluetoothGattCharacteristic.PROPERTY_WRITE_NO_RESPONSE != 0,
            writeAcked = props and BluetoothGattCharacteristic.PROPERTY_WRITE != 0,
            escPosLink = isEscPos,
        )
        notify?.let { g.setCharacteristicNotification(it, true) }
        notify?.getDescriptor(CCCD)?.let { desc ->
            gattOp {
                if (Build.VERSION.SDK_INT >= 33) {
                    g.writeDescriptor(desc, BluetoothGattDescriptor.ENABLE_NOTIFICATION_VALUE) == BluetoothStatusCodes.SUCCESS
                } else {
                    @Suppress("DEPRECATION")
                    desc.value = BluetoothGattDescriptor.ENABLE_NOTIFICATION_VALUE
                    @Suppress("DEPRECATION")
                    g.writeDescriptor(desc)
                }
            }
        }
        logInfo(Tag.PRINTER, "LE connected, MTU $mtu, write ${w.uuid} props $props, " + when {
            service != null -> "cat"
            isEscPos -> "ESC/POS"
            else -> "ISSC UART"
        } + ", ${pacing.mode.label}, ${pacing.chunk} bytes, ${pacing.delayMs} ms apart")
    }

    override suspend fun send(chunk: ByteArray) {
        val g = gatt ?: throw PrinterException("not connected")
        val c = writer ?: throw PrinterException("not connected")
        if (closed) throw PrinterException("lost the printer")
        val type = if (pacing.mode == WritePacing.Mode.ACKNOWLEDGED) BluetoothGattCharacteristic.WRITE_TYPE_DEFAULT else BluetoothGattCharacteristic.WRITE_TYPE_NO_RESPONSE
        val status = gattOp {
            if (Build.VERSION.SDK_INT >= 33) {
                g.writeCharacteristic(c, chunk, type) == BluetoothStatusCodes.SUCCESS
            } else {
                @Suppress("DEPRECATION")
                c.writeType = type
                @Suppress("DEPRECATION")
                c.value = chunk
                @Suppress("DEPRECATION")
                g.writeCharacteristic(c)
            }
        }
        if (status != BluetoothGatt.GATT_SUCCESS) throw PrinterException("lost the printer while sending")
    }

    /**
     * One GATT operation at a time: start it, then wait for its callback (which for a write
     * without response comes when the stack has room again). A start the stack refuses (busy:
     * ERROR_GATT_WRITE_REQUEST_BUSY from Android 13, false before) is tried again 2 ms later, for
     * up to 5 s.
     */
    private suspend fun gattOp(start: () -> Boolean): Int = ops.withLock {
        val deadline = System.currentTimeMillis() + 5_000
        while (System.currentTimeMillis() < deadline) {
            val d = CompletableDeferred<Int>().also { op = it }
            if (start()) return@withLock withTimeoutOr(5_000, -1) { d.await() }
            if (closed) return@withLock -1
            delay(2)
        }
        -1
    }

    @Suppress("DEPRECATION") // its replacement is newer than minSdk
    private fun connectLe(): BluetoothGatt? = device.connectGatt(context, false, callback, BluetoothDevice.TRANSPORT_LE)

    override fun close() {
        closed = true
        runCatching { gatt?.disconnect() }
        runCatching { gatt?.close() }
        gatt = null
    }

    companion object {
        private fun uuid16(short: String): UUID = UUID.fromString("0000$short-0000-1000-8000-00805f9b34fb")
        val SERVICES = listOf(uuid16("ae30"), uuid16("af30"))
        val WRITE = uuid16("ae01")
        val NOTIFY = uuid16("ae02")
        val CCCD = uuid16("2902")
        val ISSC_SERVICE: UUID = UUID.fromString("49535343-fe7d-4ae5-8fa9-9fafd205e455")
        val ISSC_WRITE: UUID = UUID.fromString("49535343-8841-43f4-a8d4-ecbe34729bb3")
        val ISSC_NOTIFY: UUID = UUID.fromString("49535343-1e4d-4bd9-ba61-23c647249616")
        /**
         * ESC/POS over Low Energy with no cat dialect to ask, as (service, write, notify): Phomemo's
         * FF00, the generic 18F0 and the Gprinter-style E7810A71. docs/plans/2026-12-13-phomemo-netum.md.
         */
        val ESC_POS: List<Triple<UUID, UUID, UUID?>> = listOf(
            Triple(uuid16("ff00"), uuid16("ff02"), uuid16("ff01")),
            Triple(uuid16("18f0"), uuid16("2af1"), uuid16("2af0")),
            Triple(UUID.fromString("e7810a71-73ae-499d-8c15-faa9aef0c3f2"), UUID.fromString("bef8d6c9-9c21-4c9e-b632-bd58c1009f9f"), null),
        )
    }
}

/**
 * Bluetooth Classic RFCOMM, either dialect: the SPP service, or channel 1
 * when the printer does not publish it. 180-byte chunks, 10 ms apart (4 ms
 * for the P1); 1 KB writes with no pause for printers that speak only ESC/POS.
 */
@SuppressLint("MissingPermission")
class RfcommLink(private val adapter: BluetoothAdapter, private val device: BluetoothDevice) : PrinterLink() {
    private var socket: BluetoothSocket? = null
    override val pacing: WritePacing get() = WritePacing.rfcomm(profile)

    override suspend fun open() = withContext(Dispatchers.IO) {
        runCatching { adapter.cancelDiscovery() }
        val tries: List<() -> BluetoothSocket> = listOf(
            { device.createInsecureRfcommSocketToServiceRecord(SPP) },
            {
                // Channel 1 directly; a hidden method, so it may not be there.
                device.javaClass.getMethod("createInsecureRfcommSocket", Int::class.javaPrimitiveType).invoke(device, 1) as BluetoothSocket
            },
        )
        var last: Exception? = null
        for (make in tries) {
            val s = try { make() } catch (e: Exception) { last = e; continue }
            try {
                s.connect()
                socket = s
                break
            } catch (e: IOException) {
                last = e
                runCatching { s.close() }
            }
        }
        val s = socket ?: throw PrinterException("could not connect (${last?.message ?: "no answer"})")
        thread(name = "printer-rfcomm-read", isDaemon = true) {
            val buf = ByteArray(256)
            try {
                val input = s.inputStream
                while (true) {
                    val n = input.read(buf)
                    if (n < 0) break
                    if (n > 0) inbox.add(buf.copyOf(n))
                }
            } catch (_: IOException) {
            }
        }
        logInfo(Tag.PRINTER, "RFCOMM connected")
    }

    override suspend fun send(chunk: ByteArray) = withContext(Dispatchers.IO) {
        val s = socket ?: throw PrinterException("not connected")
        try {
            s.outputStream.write(chunk)
            s.outputStream.flush()
        } catch (e: IOException) {
            close()
            throw PrinterException("lost the printer while sending")
        }
    }

    override fun close() {
        runCatching { socket?.close() }
        socket = null
    }

    companion object {
        val SPP: UUID = UUID.fromString("00001101-0000-1000-8000-00805F9B34FB")
    }
}

/** The P1's pacing, from Dan's notes: at most 180 bytes (and MTU - 3 on Low Energy), 4 ms apart. */
internal const val P1_CHUNK = 180
internal const val P1_CHUNK_DELAY_MS = 4L

private suspend fun withTimeoutOrFalse(ms: Long, block: suspend () -> Boolean): Boolean =
    withTimeoutOr(ms, false, block)

private suspend fun <T> withTimeoutOr(ms: Long, fallback: T, block: suspend () -> T): T =
    try {
        withTimeout(ms) { block() }
    } catch (_: kotlinx.coroutines.TimeoutCancellationException) {
        fallback
    }
