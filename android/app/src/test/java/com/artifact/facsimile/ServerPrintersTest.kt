package com.artifact.facsimile

import com.sun.net.httpserver.HttpServer
import kotlinx.coroutines.runBlocking
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertSame
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Test
import java.net.InetSocketAddress

/** ADD BY SERVER: the claim, its answer, the records kept and the duplicate rule. As iOS's ServerPrinterTests. */
class ServerPrintersTest {
    private val token = "fx_" + "A".repeat(43)

    /** A one-shot server on 127.0.0.1 that answers [status] [body] and keeps what it was sent. */
    private class Fake(status: Int, body: String) {
        var method: String? = null
        var path: String? = null
        var auth: String? = null
        var contentType: String? = null
        var sent: String? = null
        val server: HttpServer = HttpServer.create(InetSocketAddress("127.0.0.1", 0), 0).apply {
            createContext("/") { x ->
                method = x.requestMethod
                path = x.requestURI.path
                auth = x.requestHeaders.getFirst("Authorization")
                contentType = x.requestHeaders.getFirst("Content-Type")
                sent = x.requestBody.readBytes().toString(Charsets.UTF_8)
                val bytes = body.toByteArray()
                x.responseHeaders.add("Content-Type", "application/json")
                x.sendResponseHeaders(status, bytes.size.toLong())
                x.responseBody.use { it.write(bytes) }
            }
            start()
        }
        val url get() = "http://127.0.0.1:${server.address.port}/"
    }

    private val answer = """{"id":"m1","token":"fx_x","number":"+15105550142","name":"TM-M30III","kind":"bridge","width":576,"handle":"4M8RZT2KQB","transport":"epson-sdp","epson_id":"ep_EXAMPLEexample0123456789a"}"""

    @Test fun theClaimIsABridgeOnThisAddressWithTheToken() {
        val fake = Fake(201, answer)
        try {
            val text = runBlocking { ApiClient(fake.url, token).claimServerPrinter("+15105550142") }
            assertEquals("POST", fake.method)
            assertEquals("/api/v1/machines", fake.path)
            assertEquals("Bearer $token", fake.auth)
            assertEquals("application/json", fake.contentType)
            val body = JSONObject(fake.sent!!)
            assertEquals("TM-M30III", body.getString("name"))
            assertEquals("+15105550142", body.getString("number"))
            assertEquals("bridge", body.getString("kind"))
            assertEquals(576, body.getInt("width"))
            assertEquals("epson-sdp", body.getString("transport"))
            assertFalse(body.has("code"))
            assertEquals(5, body.length())
            assertEquals(answer, text)
        } finally {
            fake.server.stop(0)
        }
    }

    @Test fun badTransportIsNotSupportedYet() {
        val fake = Fake(400, """{"error":"bad-transport"}""")
        try {
            runBlocking { ApiClient(fake.url, token).claimServerPrinter("+15105550142") }
            fail("a 400 is an error")
        } catch (e: ApiError) {
            val f = ServerPrinterFailure.from(e)
            assertSame(ServerPrinterFailure.NotSupported, f)
            assertEquals("THE SERVER DOES NOT SUPPORT THIS YET.", f.message)
        } finally {
            fake.server.stop(0)
        }
        assertSame(ServerPrinterFailure.Unverified, ServerPrinterFailure.from(ApiError(401, "verification-required")))
        assertSame(ServerPrinterFailure.Unverified, ServerPrinterFailure.from(ApiError(403, "forbidden")))
    }

    @Test fun theAnswerGivesTheMachineAndItsEpsonId() {
        val p = ServerPrinterSetup.parse(answer, "https://facsimile.fyi", now = 0)
        assertEquals("m1", p.id)
        assertEquals("TM-M30III", p.name)
        assertEquals("ep_EXAMPLEexample0123456789a", p.epsonId)
        assertEquals("https://facsimile.fyi", p.server)
        assertFalse("the ID is not in its text", p.toString().contains("ep_"))
    }

    @Test fun anAnswerWithoutAnEpsonIdIsAFailure() {
        for (text in listOf("""{"id":"m1","token":"fx_x","name":"TM-M30III"}""", "not json")) {
            try {
                ServerPrinterSetup.parse(text, "https://facsimile.fyi")
                fail("no epson_id")
            } catch (e: ServerPrinterFailure) {
                assertSame(ServerPrinterFailure.NoId, e)
            }
        }
    }

    @Test fun thePrinterPostsToPrintFacsimileOrTheDevServer() {
        assertEquals("https://print.facsimile.fyi/v1/epson", ServerPrinterSetup.url("https://facsimile.fyi"))
        assertEquals("https://print.facsimile.fyi/v1/epson", ServerPrinterSetup.url("https://facsimile.fyi/"))
        assertEquals("http://10.0.2.2:8791/v1/epson", ServerPrinterSetup.url("http://10.0.2.2:8791/"))
    }

    @Test fun recordsAreKeptSealedAndReadBack() {
        var kept: String? = null
        fun book() = ServerPrinters({ kept }, { kept = it }, { "sealed:" + it.reversed() }, { it.removePrefix("sealed:").reversed() })
        val printers = book()
        assertTrue(printers.list.value.isEmpty())
        val p = ServerPrinter("m1", "TM-M30III", "ep_EXAMPLEexample0123456789", "https://facsimile.fyi", 1_800_000_000_000)
        printers.add(p)
        printers.add(p)
        assertEquals(listOf(p), printers.list.value)
        assertFalse("kept sealed", kept!!.contains("ep_EXAMPLE"))
        assertEquals(listOf(p), book().list.value)
        printers.remove("m1")
        assertNull(kept)
        assertTrue(book().list.value.isEmpty())
    }

    @Test fun aRecordWhoseIdDoesNotOpenIsDropped() {
        val text = ServerPrinterSetup.encode(listOf(ServerPrinter("m1", "TM-M30III", "ep_x", "s", 0)), { it })
        assertTrue(ServerPrinterSetup.decode(text) { null }.isEmpty())
        assertEquals(1, ServerPrinterSetup.decode(text) { it }.size)
    }

    @Test fun statusIsWaitingUntilTheServerSawIt() {
        var kept: String? = null
        val printers = ServerPrinters({ kept }, { kept = it }, { it }, { it })
        printers.add(ServerPrinter("m1", "TM-M30III", "ep_x", "https://facsimile.fyi", 0))
        assertEquals("WAITING FOR THE PRINTER", printers.status("m1"))
        printers.update(listOf(AccountMachine("m1", "TM-M30III", "bridge", "+1", null)))
        assertEquals("WAITING FOR THE PRINTER", printers.status("m1"))
        printers.update(listOf(AccountMachine("m1", "TM-M30III", "bridge", "+1", "2026-12-20T12:00:00Z"), AccountMachine("k", "Kitchen", "bridge", "+1", "2026-12-20T12:00:00Z")))
        assertEquals("CONNECTED", printers.status("m1"))
        assertNull(printers.seen.value["k"])
    }

    @Test fun aTmM30iiiThatPrintsFaxesIsADuplicate() {
        val on = SavedPrinter("DC:0D:30:AA:01:02", "TM-m30III", PrinterTransport.LE, PrinterDialect.ESCPOS, profile = PrinterProfile.TM_M30III)
        val off = SavedPrinter("DC:0D:30:AA:01:03", "TM-m30III", PrinterTransport.LE, PrinterDialect.ESCPOS, profile = PrinterProfile.TM_M30III, enabled = false)
        val other = SavedPrinter("DC:0D:30:AA:01:04", "M02 Pro", PrinterTransport.LE)
        assertEquals(PrinterProfile.TM_M30III, on.profile)
        assertEquals(listOf(on), ServerPrinterSetup.duplicates(listOf(on, off, other), null))
        assertEquals(listOf(off), ServerPrinterSetup.duplicates(listOf(off), off.address))
        assertTrue(ServerPrinterSetup.duplicates(listOf(other), null).isEmpty())
    }
}
