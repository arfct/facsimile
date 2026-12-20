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
import java.net.InetAddress
import java.net.ServerSocket
import java.util.Base64
import kotlin.concurrent.thread

/**
 * The IPP question on 631 before anything goes to 9100 (#140). Fixtures captured from an HP
 * Color LaserJet M553 (10.0.1.120) on 2026-12-20.
 */
class IppTest {
    companion object {
        /** The M553's whole HTTP reply to [HP_REQUEST]: chunked, successful-ok. */
        val HP_RESPONSE: ByteArray = Base64.getDecoder().decode(
            "SFRUUC8xLjEgMjAwIE9LDQpTZXJ2ZXI6IFZpcmF0YS1FbVdlYi9SNl8yXzENClgtRnJhbWUtT3B0aW9uczogU0FNRU9SSUdJTg0KQ29ubmVjdGlvbjogY2xvc2UNClRyYW5zZmVyLUVuY29kaW5nOiBjaHVua2VkDQpDb250ZW50LVR5cGU6IGFwcGxpY2F0aW9uL2lwcA0KQ2FjaGUtQ29udHJvbDogbWF4LWFnZT0zNjAwLCBwdWJsaWMNCg0KMDAwMDAxN2MNCgEBAAAAAAABAUcAEmF0dHJpYnV0ZXMtY2hhcnNldAAFdXRmLThIABthdHRyaWJ1dGVzLW5hdHVyYWwtbGFuZ3VhZ2UAAmVuBEkAGWRvY3VtZW50LWZvcm1hdC1zdXBwb3J0ZWQACnRleHQvcGxhaW5JAAAAGGFwcGxpY2F0aW9uL29jdGV0LXN0cmVhbUkAAAAKaW1hZ2UvanBlZ0kAAAAWYXBwbGljYXRpb24vdm5kLmhwLVBDTEkAAAAYYXBwbGljYXRpb24vdm5kLmhwLVBDTFhMSQAAABZhcHBsaWNhdGlvbi9wb3N0c2NyaXB0SQAAAA9hcHBsaWNhdGlvbi9wZGZJAAAACWltYWdlL3VyZkkAAAAQaW1hZ2UvcHdnLXJhc3RlckkAAAAKaW1hZ2UvdGlmZkkAAAAQYXBwbGljYXRpb24vUENMbUEAFnByaW50ZXItbWFrZS1hbmQtbW9kZWwAFkhQIENvbG9yIExhc2VySmV0IE01NTMDDQowDQoNCg==",
        )

        /** The request body the M553 answered, for `10.0.1.120`. */
        val HP_REQUEST: ByteArray = Base64.getDecoder().decode(
            "AQEACwAAAAEBRwASYXR0cmlidXRlcy1jaGFyc2V0AAV1dGYtOEgAG2F0dHJpYnV0ZXMtbmF0dXJhbC1sYW5ndWFnZQACZW5FAAtwcmludGVyLXVyaQAaaXBwOi8vMTAuMC4xLjEyMC9pcHAvcHJpbnREABRyZXF1ZXN0ZWQtYXR0cmlidXRlcwAWcHJpbnRlci1tYWtlLWFuZC1tb2RlbEQAAAAZZG9jdW1lbnQtZm9ybWF0LXN1cHBvcnRlZAM=",
        )

        /** An IPP reply with [status], [make] and [formats], as HTTP with a Content-Length. */
        fun reply(status: Int, make: String? = null, formats: List<String> = emptyList(), version: Int = 0x0101): ByteArray {
            val b = ByteArrayOutputStream()
            fun u16(n: Int) { b.write(n shr 8 and 0xFF); b.write(n and 0xFF) }
            fun attr(tag: Int, name: String, value: String) {
                b.write(tag); u16(name.length); b.write(name.toByteArray()); u16(value.length); b.write(value.toByteArray())
            }
            u16(version); u16(status); u16(0); u16(1)
            b.write(0x01)
            attr(0x47, "attributes-charset", "utf-8")
            attr(0x48, "attributes-natural-language", "en")
            if (make != null || formats.isNotEmpty()) b.write(0x04)
            formats.forEachIndexed { i, f -> attr(0x49, if (i == 0) "document-format-supported" else "", f) }
            make?.let { attr(0x41, "printer-make-and-model", it) }
            b.write(0x03)
            val body = b.toByteArray()
            return "HTTP/1.1 200 OK\r\nContent-Type: application/ipp\r\nContent-Length: ${body.size}\r\n\r\n".toByteArray() + body
        }

        /** The TM-m30III's answer to every IPP version: server-error-version-not-supported. */
        val EPSON_RESPONSE = reply(0x0503)
    }

    /** A stand-in IPP server on 127.0.0.1: reads each request, answers [response], closes. */
    class FakeIpp(private val response: ByteArray) : AutoCloseable {
        private val server = ServerSocket(0, 50, InetAddress.getByName("127.0.0.1"))
        val port get() = server.localPort
        val requests = mutableListOf<ByteArray>()

        init {
            thread(isDaemon = true) {
                while (!server.isClosed) {
                    val s = runCatching { server.accept() }.getOrNull() ?: break
                    thread(isDaemon = true) {
                        s.use {
                            val got = ByteArrayOutputStream()
                            val buf = ByteArray(4096)
                            while (true) {
                                val n = runCatching { it.getInputStream().read(buf) }.getOrDefault(-1)
                                if (n < 0) break
                                got.write(buf, 0, n)
                                val all = got.toByteArray()
                                val head = String(all, Charsets.ISO_8859_1)
                                val end = head.indexOf("\r\n\r\n")
                                val len = Regex("Content-Length: (\\d+)").find(head)?.groupValues?.get(1)?.toInt()
                                if (end >= 0 && len != null && all.size >= end + 4 + len) break
                            }
                            synchronized(requests) { requests += got.toByteArray() }
                            runCatching { it.getOutputStream().write(response); it.getOutputStream().flush() }
                        }
                    }
                }
            }
        }

        override fun close() = server.close()
    }

    @Before fun forget() = Ipp.forget()

    @Test fun theRequestIsTheOneTheM553Answered() {
        assertArrayEquals(HP_REQUEST, Ipp.request("10.0.1.120"))
        val http = String(Ipp.httpRequest("10.0.1.120"), Charsets.ISO_8859_1)
        assertTrue(http.startsWith("POST /ipp/print HTTP/1.1\r\nHost: 10.0.1.120\r\nContent-Type: application/ipp\r\n"))
        assertTrue(String(Ipp.request("127.0.0.1", 6310), Charsets.ISO_8859_1).contains("ipp://127.0.0.1:6310/ipp/print"))
        assertTrue(String(Ipp.request("fe80::1"), Charsets.ISO_8859_1).contains("ipp://[fe80::1]/ipp/print"))
    }

    @Test fun theM553IsAStandardPrinter() {
        val (code, body) = Ipp.parseHttp(HP_RESPONSE, closed = false)!!
        assertEquals(200, code)
        val a = Ipp.parse(body)!!
        assertEquals(0, a.status)
        assertEquals("HP Color LaserJet M553", a.makeAndModel)
        assertEquals(
            listOf(
                "text/plain", "application/octet-stream", "image/jpeg", "application/vnd.hp-PCL", "application/vnd.hp-PCLXL",
                "application/postscript", "application/pdf", "image/urf", "image/pwg-raster", "image/tiff", "application/PCLm",
            ),
            a.formats,
        )
        assertTrue(Ipp.isStandardPrinter(a))
        // Cut short: not yet a reply.
        assertNull(Ipp.parseHttp(HP_RESPONSE.copyOf(HP_RESPONSE.size - 7), closed = false))
    }

    @Test fun whatIsAStandardPrinter() {
        assertTrue(Ipp.isStandardPrinter(Ipp.Answer(0x0000, "Brother HL-L2350DW", listOf("image/urf"))))
        assertTrue(Ipp.isStandardPrinter(Ipp.Answer(0x0001, null, listOf("APPLICATION/PDF"))))
        // An error, or only formats a receipt printer may also list.
        assertFalse(Ipp.isStandardPrinter(Ipp.Answer(0x0503, "HP LaserJet", listOf("application/pdf"))))
        assertFalse(Ipp.isStandardPrinter(Ipp.Answer(0x0000, "Star TSP143IV", listOf("text/plain", "application/octet-stream", "image/jpeg"))))
        // An Epson TM- is a receipt printer.
        assertFalse(Ipp.isStandardPrinter(Ipp.Answer(0x0000, "EPSON TM-m30III", listOf("application/pdf", "image/urf"))))
        assertTrue(Ipp.isStandardPrinter(Ipp.Answer(0x0000, "EPSON ET-2850 Series", listOf("image/pwg-raster"))))
        // Epson's answer parses to an error.
        val (_, body) = Ipp.parseHttp(EPSON_RESPONSE, closed = false)!!
        assertEquals(0x0503, Ipp.parse(body)!!.status)
        assertNull(Ipp.parse(byteArrayOf(1, 1, 0)))
        assertNull(Ipp.parseHttp("garbage\r\n\r\n".toByteArray(), closed = true))
    }

    @Test fun theM553AnswersOverTheWire() = runBlocking {
        FakeIpp(HP_RESPONSE).use { ipp ->
            assertEquals("HP Color LaserJet M553", Ipp.standardPrinter("127.0.0.1", ipp.port))
            val req = ipp.requests.single()
            assertTrue(String(req, Charsets.ISO_8859_1).startsWith("POST /ipp/print HTTP/1.1\r\n"))
            // Remembered: no second question.
            assertEquals("HP Color LaserJet M553", Ipp.standardPrinter("127.0.0.1", ipp.port))
            assertEquals(1, ipp.requests.size)
        }
        FakeIpp(EPSON_RESPONSE).use { ipp -> assertNull(Ipp.standardPrinter("127.0.0.1", ipp.port)) }
        FakeIpp("HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\n\r\n".toByteArray()).use { ipp -> assertNull(Ipp.standardPrinter("127.0.0.1", ipp.port)) }
        val closed = ServerSocket(0).use { it.localPort }
        assertNull(Ipp.standardPrinter("127.0.0.1", closed))
        Unit
    }

    @Test fun aSilentIppPortTimesOut() = runBlocking {
        // Takes the connection, never answers.
        ServerSocket(0, 50, InetAddress.getByName("127.0.0.1")).use { silent ->
            thread(isDaemon = true) { runCatching { silent.accept().also { Thread.sleep(5_000) } } }
            val started = System.currentTimeMillis()
            assertNull(Ipp.standardPrinter("127.0.0.1", silent.localPort))
            assertTrue(System.currentTimeMillis() - started < 2_000)
        }
    }

    @Test fun aStandardPrinterGetsNothingOn9100() = runBlocking {
        FakeIpp(HP_RESPONSE).use { ipp ->
            // A raw port that would take the job, as an HP's 9100 does.
            val raw = ServerSocket(0, 50, InetAddress.getByName("127.0.0.1"))
            var connections = 0
            thread(isDaemon = true) { while (!raw.isClosed) { runCatching { raw.accept().close() }.onSuccess { connections++ } } }
            raw.use {
                val p = NetPrinter.probe("127.0.0.1", raw.localPort, ippPort = ipp.port)!!
                assertEquals("HP Color LaserJet M553", p.standard)
                assertFalse(p.answers)
                assertTrue(NetPrinter.search(listOf("127.0.0.1"), raw.localPort, ippPort = ipp.port).isEmpty())
                try {
                    NetPrinter.sendJob("127.0.0.1", raw.localPort, byteArrayOf(0x1B, 0x40), xon = false, ippPort = ipp.port)
                    fail("sent to a standard printer")
                } catch (e: PrinterException) {
                    assertEquals(NetPrinter.NOT_RECEIPT_PRINTER, e.message)
                }
                Thread.sleep(200)
                assertEquals(0, connections)
            }
        }
    }
}
