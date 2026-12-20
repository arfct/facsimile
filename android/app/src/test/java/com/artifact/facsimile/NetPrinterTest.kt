package com.artifact.facsimile

import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Before
import org.junit.Test
import java.io.ByteArrayOutputStream
import java.net.ServerSocket
import java.net.Socket
import kotlin.concurrent.thread

/** Network printers: raw ESC/POS on TCP 9100. docs/plans/2026-12-13-network-printers.md. */
class NetPrinterTest {
    /**
     * A stand-in printer on 127.0.0.1: answers DLE EOT 1 with [status] (none when null) and
     * GS I 66/67 as the NT-861 does; keeps everything each connection sent.
     */
    private class FakePrinter(val status: Int? = 0x16, val maker: String = "_ZYWELL\u0000", val model: String = "_P80-Serials\u0000") : AutoCloseable {
        val server = ServerSocket(0, 50, java.net.InetAddress.getByName("127.0.0.1"))
        val port get() = server.localPort
        val connections = mutableListOf<ByteArray>()
        private val lock = Object()

        init {
            thread(isDaemon = true) {
                while (!server.isClosed) {
                    val s = runCatching { server.accept() }.getOrNull() ?: break
                    thread(isDaemon = true) { serve(s) }
                }
            }
        }

        private fun serve(s: Socket) {
            val got = ByteArrayOutputStream()
            s.use {
                val input = it.getInputStream()
                val out = it.getOutputStream()
                val buf = ByteArray(4096)
                var answered = 0
                while (true) {
                    val n = runCatching { input.read(buf) }.getOrDefault(-1)
                    if (n < 0) break
                    got.write(buf, 0, n)
                    val all = got.toByteArray()
                    // Answer each three-byte question once, as it arrives.
                    var i = answered
                    while (i + 3 <= all.size) {
                        val q = all.copyOfRange(i, i + 3)
                        when {
                            q.contentEquals(NetPrinter.STATUS) -> { status?.let { b -> out.write(b) }; i += 3; answered = i }
                            q.contentEquals(NetPrinter.MAKER) -> { out.write(maker.toByteArray()); i += 3; answered = i }
                            q.contentEquals(NetPrinter.MODEL) -> { out.write(model.toByteArray()); i += 3; answered = i }
                            else -> i = all.size
                        }
                    }
                    out.flush()
                }
            }
            synchronized(lock) { connections += got.toByteArray() }
        }

        fun received(): List<ByteArray> = synchronized(lock) { connections.toList() }

        fun awaitConnections(n: Int): List<ByteArray> {
            val until = System.currentTimeMillis() + 5_000
            while (received().size < n && System.currentTimeMillis() < until) Thread.sleep(10)
            return received()
        }

        override fun close() = server.close()
    }

    @Before fun forgetIpp() = Ipp.forget()

    private fun job(storeBands: Boolean): ByteArray {
        val height = 40
        val rows = ByteArray(PrinterRaster.ROW_BYTES * height) { if (it % 7 == 0) 0xFF.toByte() else 0 }
        return RasterJobs.buildJob(rows, height, PrinterProfile.NT861, storeBands)
    }

    @Test fun aJobArrivesByteForByteAfterTheStatus() = runBlocking {
        for (store in listOf(true, false)) {
            FakePrinter().use { fake ->
                val job = job(store)
                val status = NetPrinter.sendJob("127.0.0.1", fake.port, job, xon = false)
                assertEquals(NetPrinter.Status.ONLINE, status)
                val got = fake.awaitConnections(1)
                assertEquals(1, got.size)
                assertArrayEquals(NetPrinter.STATUS + job, got[0])
                assertEquals(0x1B, job[0].toInt())
                assertEquals('@'.code, job[1].toInt())
            }
        }
    }

    @Test fun offlineSendsNothingButTheQuestion() = runBlocking {
        FakePrinter(status = 0x1E).use { fake ->
            try {
                NetPrinter.sendJob("127.0.0.1", fake.port, job(true), xon = false)
                fail("sent to an offline printer")
            } catch (e: PrinterException) {
                assertTrue(e.message!!.contains("offline"))
            }
            assertArrayEquals(NetPrinter.STATUS, fake.awaitConnections(1)[0])
        }
    }

    @Test fun noStatusReplyStillPrintsWhenTheMakerAnswers() = runBlocking {
        FakePrinter(status = null).use { fake ->
            val job = job(false)
            assertEquals(NetPrinter.Status.NONE, NetPrinter.sendJob("127.0.0.1", fake.port, job, xon = false))
            assertArrayEquals(NetPrinter.STATUS + NetPrinter.MAKER + job, fake.awaitConnections(1)[0])
        }
    }

    /** A standard printer's raw port: takes the connection, answers nothing. */
    private fun standardPrinter() = FakePrinter(status = null, maker = "", model = "")

    @Test fun aPrinterThatAnswersNothingGetsNoJob() = runBlocking {
        standardPrinter().use { fake ->
            try {
                NetPrinter.sendJob("127.0.0.1", fake.port, job(false), xon = false)
                fail("sent ESC/POS to a printer that answered nothing")
            } catch (e: PrinterException) {
                assertEquals(NetPrinter.NOT_RECEIPT_PRINTER, e.message)
            }
            assertArrayEquals(NetPrinter.STATUS + NetPrinter.MAKER, fake.awaitConnections(1)[0])
        }
    }

    @Test fun theSearchSkipsAPrinterThatAnswersNothing() = runBlocking {
        standardPrinter().use { silent ->
            assertTrue(NetPrinter.search(listOf("127.0.0.1"), silent.port).isEmpty())
            val probe = NetPrinter.probe("127.0.0.1", silent.port)!!
            assertFalse(probe.answers)
        }
        FakePrinter().use { real ->
            assertEquals(listOf(PrinterProfile.NT861), NetPrinter.search(listOf("127.0.0.1"), real.port).map { it.profile })
        }
    }

    @Test fun anAnswerToAnyQuestionIsAReceiptPrinter() {
        assertFalse(NetPrinter.Probe("h", 9100, NetPrinter.Status.NONE, null, null).answers)
        assertTrue(NetPrinter.Probe("h", 9100, NetPrinter.Status.ONLINE, null, null).answers)
        assertTrue(NetPrinter.Probe("h", 9100, NetPrinter.Status.OFFLINE, null, null).answers)
        assertTrue(NetPrinter.Probe("h", 9100, NetPrinter.Status.NONE, "ZYWELL", null).answers)
        assertTrue(NetPrinter.Probe("h", 9100, NetPrinter.Status.NONE, null, "P80-Serials").answers)
    }

    @Test fun eachJobHasItsOwnConnection() = runBlocking {
        FakePrinter().use { fake ->
            val a = job(true)
            val b = job(false)
            NetPrinter.sendJob("127.0.0.1", fake.port, a, xon = false)
            NetPrinter.sendJob("127.0.0.1", fake.port, b, xon = false)
            val got = fake.awaitConnections(2)
            assertEquals(2, got.size)
            assertEquals(setOf((NetPrinter.STATUS + a).toList(), (NetPrinter.STATUS + b).toList()), got.map { it.toList() }.toSet())
        }
    }

    @Test fun noPrinterThrows() = runBlocking {
        val port = ServerSocket(0).use { it.localPort }
        try {
            NetPrinter.sendJob("127.0.0.1", port, job(true), xon = false, connectMs = 500)
            fail("connected to nothing")
        } catch (e: PrinterException) {
            assertTrue(e.message!!.contains("no printer"))
        }
    }

    @Test fun theProbeNamesTheNt861() = runBlocking {
        FakePrinter().use { fake ->
            val p = NetPrinter.probe("127.0.0.1", fake.port)!!
            assertEquals(NetPrinter.Status.ONLINE, p.status)
            assertEquals("ZYWELL", p.maker)
            assertEquals("P80-Serials", p.model)
            assertEquals(PrinterProfile.NT861, p.profile)
            assertEquals("127.0.0.1:${fake.port}", p.address)
            // Nothing but the three questions.
            assertArrayEquals(NetPrinter.STATUS + NetPrinter.MAKER + NetPrinter.MODEL, fake.awaitConnections(1)[0])
        }
        FakePrinter(maker = "EPSON", model = "TM-T88V").use { fake ->
            assertEquals(PrinterProfile.ESCPOS80, NetPrinter.probe("127.0.0.1", fake.port)!!.profile)
        }
    }

    @Test fun theProbeNamesTheTmM30iii() = runBlocking {
        FakePrinter(maker = "_EPSON\u0000", model = "_TM-m30III\u0000").use { fake ->
            val p = NetPrinter.probe("127.0.0.1", fake.port)!!
            assertEquals("EPSON", p.maker)
            assertEquals("TM-m30III", p.model)
            assertEquals(PrinterProfile.TM_M30III, p.profile)
            assertEquals("TM-M30III", NetPrinter.nameFor(p.profile))
        }
    }

    @Test fun statusParses() {
        assertEquals(NetPrinter.Status.ONLINE, NetPrinter.parseStatus(byteArrayOf(0x16)))
        assertEquals(NetPrinter.Status.ONLINE, NetPrinter.parseStatus(byteArrayOf(0x12)))
        assertEquals(NetPrinter.Status.OFFLINE, NetPrinter.parseStatus(byteArrayOf(0x1E)))
        assertEquals(NetPrinter.Status.OFFLINE, NetPrinter.parseStatus(byteArrayOf(0x1A)))
        assertEquals(NetPrinter.Status.NONE, NetPrinter.parseStatus(byteArrayOf()))
        assertEquals(NetPrinter.Status.NONE, NetPrinter.parseStatus(byteArrayOf(0x00, 0xFF.toByte())))
    }

    @Test fun identityParses() {
        assertEquals("ZYWELL", NetPrinter.parseIdentity("_ZYWELL\u0000".toByteArray()))
        assertEquals("P80-Serials", NetPrinter.parseIdentity("P80-Serials".toByteArray()))
        assertEquals("P80-Serials", NetPrinter.parseIdentity(" P80-Serials\r\n".toByteArray()))
        assertNull(NetPrinter.parseIdentity(byteArrayOf()))
        assertNull(NetPrinter.parseIdentity("_\u0000".toByteArray()))
        assertEquals(PrinterProfile.NT861, NetPrinter.profileFor("ZYWELL", null))
        assertEquals(PrinterProfile.NT861, NetPrinter.profileFor(null, "P80-Serials"))
        assertEquals(PrinterProfile.ESCPOS80, NetPrinter.profileFor(null, null))
        assertEquals(PrinterProfile.ESCPOS80, NetPrinter.profileFor("EPSON", "TM-T20"))
        assertEquals(PrinterProfile.TM_M30III, NetPrinter.profileFor("EPSON", "TM-m30III"))
        assertEquals(PrinterProfile.TM_M30III, NetPrinter.profileFor("EPSON", "TM-m30III-H"))
        assertEquals(PrinterProfile.NT861, NetPrinter.profileFor("ZYWELL", "P80-Serials"))
    }

    @Test fun theSubnetIsEveryOtherHostOfTheSlash24() {
        val hosts = NetPrinter.subnetHosts("10.0.5.20")
        assertEquals(253, hosts.size)
        assertEquals("10.0.5.1", hosts.first())
        assertEquals("10.0.5.254", hosts.last())
        assertFalse("10.0.5.20" in hosts)
        assertTrue("10.0.5.35" in hosts)
        assertFalse(hosts.any { it.endsWith(".0") || it.endsWith(".255") })
        assertEquals(254, NetPrinter.subnetHosts("192.168.1.0").size)
        assertEquals(emptyList<String>(), NetPrinter.subnetHosts("fe80::1"))
        assertEquals(emptyList<String>(), NetPrinter.subnetHosts("10.0.5"))
        assertEquals(emptyList<String>(), NetPrinter.subnetHosts("10.0.5.300"))
    }

    @Test fun addressesParse() {
        assertEquals("10.0.5.35" to 9100, NetPrinter.parseAddress("10.0.5.35"))
        assertEquals("10.0.5.35" to 9101, NetPrinter.parseAddress(" 10.0.5.35:9101 "))
        assertEquals("printer.local" to 9100, NetPrinter.parseAddress("printer.local"))
        assertEquals("fe80::1" to 9100, NetPrinter.parseAddress("fe80::1"))
        assertEquals("fe80::1" to 9200, NetPrinter.parseAddress("[fe80::1]:9200"))
        assertNull(NetPrinter.parseAddress(""))
        assertNull(NetPrinter.parseAddress("10.0.5.35:0"))
        assertNull(NetPrinter.parseAddress("10.0.5.35:70000"))
        assertNull(NetPrinter.parseAddress("10.0.5.35:abc"))
        assertNull(NetPrinter.parseAddress(":9100"))
        assertNull(NetPrinter.parseAddress("http://10.0.5.35"))
        assertEquals("10.0.5.35:9100", NetPrinter.formatAddress("10.0.5.35", 9100))
        assertEquals("[fe80::1]:9100", NetPrinter.formatAddress("fe80::1", 9100))
    }

    @Test fun networkPrintersKeepInTheBook() {
        val net = SavedPrinter("10.0.5.35:9100", "NT-861", PrinterTransport.NETWORK, PrinterDialect.ESCPOS, profile = PrinterProfile.NT861)
        val generic = SavedPrinter("10.0.5.40:9100", "ESC/POS PRINTER", PrinterTransport.NETWORK, PrinterDialect.ESCPOS, profile = PrinterProfile.ESCPOS80)
        val ble = SavedPrinter("DC:0D:30:AA:01:04", "M02 Pro", PrinterTransport.LE, PrinterDialect.ESCPOS)
        val list = listOf(ble, net, generic)
        assertEquals(list, PrinterBook.decode(PrinterBook.encode(list)))
        assertTrue(net.rotate)
        assertTrue(net.storeBands)
        assertFalse(generic.rotate)
        assertFalse(generic.storeBands)
        // An old list (before NETWORK) decodes as before.
        val old = PrinterBook.decode("""[{"address":"DC:0D:30:AA:01:04","name":"M02 Pro","transport":"LE","dialect":"ESCPOS"},{"address":"AA:BB:CC:DD:EE:FF","name":"Stone Printer"}]""")
        assertEquals(listOf(PrinterTransport.LE, PrinterTransport.LE), old.map { it.transport })
        assertTrue(old.all { it.transport.isBluetooth })
        // Moving one keeps its place and switches.
        val moved = PrinterBook.readdress(list, "10.0.5.35:9100", "10.0.5.36:9100")
        assertEquals("10.0.5.36:9100", moved[1].address)
        assertEquals(net.copy(address = "10.0.5.36:9100"), moved[1])
        val queues = PrintQueues().add("fax-1", "10.0.5.35:9100").readdress("10.0.5.35:9100", "10.0.5.36:9100")
        assertEquals(listOf("fax-1"), queues.of("10.0.5.36:9100"))
        assertEquals(emptyList<String>(), queues.of("10.0.5.35:9100"))
    }

    @Test fun theGenericProfileIsAReceiptJob() {
        val rows = ByteArray(PrinterRaster.ROW_BYTES * 2)
        val j = RasterJobs.buildJob(rows, 2, PrinterProfile.ESCPOS80)
        assertEquals(0x1B, j[0].toInt())
        assertEquals('@'.code, j[1].toInt())
        assertEquals(576, PrinterProfile.ESCPOS80.dots)
        assertEquals("network", WritePacing.network().mode.label)
    }

    @Test fun aReceiptPrinterThatAnswersIppWithAnErrorStillPrints() = runBlocking {
        IppTest.FakeIpp(IppTest.EPSON_RESPONSE).use { ipp ->
            FakePrinter(maker = "_EPSON\u0000", model = "_TM-m30III\u0000").use { fake ->
                val p = NetPrinter.probe("127.0.0.1", fake.port, ippPort = ipp.port)!!
                assertNull(p.standard)
                assertEquals(PrinterProfile.TM_M30III, p.profile)
                assertEquals(listOf(PrinterProfile.TM_M30III), NetPrinter.search(listOf("127.0.0.1"), fake.port, ippPort = ipp.port).map { it.profile })
                val job = job(false)
                assertEquals(NetPrinter.Status.ONLINE, NetPrinter.sendJob("127.0.0.1", fake.port, job, xon = false, ippPort = ipp.port))
                assertTrue(fake.awaitConnections(4).any { it.contentEquals(NetPrinter.STATUS + job) })
            }
            assertTrue(ipp.requests.isNotEmpty())
        }
    }

    @Test fun aReceiptPrinterWithNoIppStillPrints() = runBlocking {
        val closed = ServerSocket(0).use { it.localPort }
        FakePrinter().use { fake ->
            assertEquals(PrinterProfile.NT861, NetPrinter.probe("127.0.0.1", fake.port, ippPort = closed)!!.profile)
            assertEquals(1, NetPrinter.search(listOf("127.0.0.1"), fake.port, ippPort = closed).size)
            val job = job(true)
            assertEquals(NetPrinter.Status.ONLINE, NetPrinter.sendJob("127.0.0.1", fake.port, job, xon = false, ippPort = closed))
            assertTrue(fake.awaitConnections(4).any { it.contentEquals(NetPrinter.STATUS + job) })
        }
    }

    @Test fun anEpsonTmThatSaysItPrintsPdfIsStillAReceiptPrinter() = runBlocking {
        IppTest.FakeIpp(IppTest.reply(0, "EPSON TM-m30III", listOf("application/pdf", "image/urf"))).use { ipp ->
            FakePrinter(maker = "_EPSON\u0000", model = "_TM-m30III\u0000").use { fake ->
                assertTrue(NetPrinter.probe("127.0.0.1", fake.port, ippPort = ipp.port)!!.answers)
            }
        }
    }
}
