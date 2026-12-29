package com.artifact.facsimile

import com.sun.net.httpserver.HttpServer
import kotlinx.coroutines.runBlocking
import org.json.JSONObject
import org.junit.After
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.net.InetSocketAddress
import java.time.Instant

/** SEND AGAIN with no cover (docs/plans/2026-12-29-forward-and-resend.md, step 1), against a server on 127.0.0.1. */
class SendAgainTest {
    @get:Rule val tmp = TemporaryFolder()

    /** Takes photos and faxes as the server does, and keeps what it was sent. */
    private class Fake {
        var status = 201
        val photos = LinkedHashMap<String, ByteArray>()
        val faxes = mutableListOf<JSONObject>()
        val server: HttpServer = HttpServer.create(InetSocketAddress("127.0.0.1", 0), 0).apply {
            createContext("/") { x ->
                val body = x.requestBody.readBytes()
                val path = x.requestURI.path
                var code = 204
                var answer = ""
                if (x.requestMethod == "PUT" && path.startsWith("/api/v1/photos/")) {
                    photos[path.substringAfterLast('/')] = body
                } else if (x.requestMethod == "POST" && path == "/api/v1/faxes") {
                    faxes.add(JSONObject(body.toString(Charsets.UTF_8)))
                    code = status
                    answer = if (status == 201) """{"ref":"FX-000900","transmissions":[{}],"recipients":[]}""" else """{"error":"no-machine"}"""
                } else {
                    code = 500
                }
                val bytes = answer.toByteArray()
                x.sendResponseHeaders(code, if (bytes.isEmpty()) -1 else bytes.size.toLong())
                if (bytes.isNotEmpty()) x.responseBody.write(bytes)
                x.close()
            }
            start()
        }
        val url get() = "http://127.0.0.1:${server.address.port}"
    }

    private val fake = Fake()
    @After fun stop() = fake.server.stop(0)

    private val config by lazy { MachineConfig(fake.url, "Margot", "+15105550142", "m1", "t1", handle = "4M8RZT2KQB") }

    // Not what Payload.html would write today: spacing, entities and characters a rebuild would change.
    private val html = "<article data-form=\"stamp\"  data-checks=\"reply\">\n<h1>Caf\u00e9 &amp; co/</h1><p>\u201cNoon\u201d \u2603<br>\ud83d\udce0</p>\r\n" +
        "<img src=\"photo:0\" data-dither=\"dbs\"><img src=\"photo:1\" data-dither=\"bayer\" data-levels></article>\n"
    // Not JPEGs, so an attempt to decode or encode them again would fail.
    private val jpegs = listOf(ByteArray(300) { (it * 7).toByte() }, byteArrayOf(-1, -40, 0, 13, 10, 26))

    private fun fax(status: DeliveryStatus = DeliveryStatus.OK, to: String = "~7K3M9QXA2F") = SentFax(
        "old", "FX-000001", 1_700_000_000_000L, Party("OLD NAME", "+151****0100"), jpegs.size,
        listOf(SentRecipient(to, "Dan", status), SentRecipient("+14155550123", "Theo", DeliveryStatus.WAITING)),
    )

    private fun kept(fax: SentFax = fax()) = SentStore(tmp.root).also { it.save(fax, html, jpegs) }

    @Test fun postsTheKeptBytesUnderNewIds() {
        val store = kept()
        val attached = AttachedFax.again(fax(), store)!!
        runBlocking { Sender(config, store).sendAgain(attached, listOf("~7K3M9QXA2F"), listOf("Dan")) }

        val sent = fake.faxes.single()
        assertEquals(html, sent.getString("html"))
        assertEquals("~7K3M9QXA2F", sent.getJSONArray("to").getString(0))
        assertEquals(1, sent.getJSONArray("to").length())
        assertFalse(sent.has("machines"))
        val ids = (0 until sent.getJSONArray("photos").length()).map { sent.getJSONArray("photos").getString(it) }
        assertEquals(fake.photos.keys.toList(), ids)
        assertEquals(2, ids.toSet().size)
        jpegs.forEachIndexed { n, bytes -> assertArrayEquals(bytes, fake.photos[ids[n]]) }
        assertNotEquals("old", sent.getString("id"))

        // A record of its own, headed as this machine is now; the first is as it was.
        val list = store.list()
        assertEquals(listOf("old", sent.getString("id")), list.map { it.id })
        val new = list[1]
        assertEquals("FX-000900", new.ref)
        assertEquals("MARGOT", new.from.name)
        assertEquals(listOf(SentRecipient("~7K3M9QXA2F", "Dan", DeliveryStatus.WAITING)), new.recipients)
        assertArrayEquals(html.toByteArray(), store.htmlFile(new).readBytes())
        jpegs.forEachIndexed { n, bytes -> assertArrayEquals(bytes, store.photoFile(new, n).readBytes()) }
        assertEquals(fax(), list[0])
    }

    @Test fun everySendHasItsOwnIds() {
        val store = kept()
        val attached = AttachedFax.again(fax(), store)!!
        val sender = Sender(config, store)
        runBlocking { repeat(2) { sender.sendAgain(attached, listOf("+14155550188")) } }
        assertEquals(2, fake.faxes.map { it.getString("id") }.toSet().size)
        assertEquals(4, fake.photos.size)
        assertEquals(3, store.list().size)
    }

    @Test fun toAnotherOfMyMachinesItGoesToThatOneAlone() {
        val store = kept()
        runBlocking { Sender(config, store).sendAgain(AttachedFax.again(fax(), store)!!, listOf(config.number), listOf("Myself"), listOf("desk")) }
        assertEquals(html, fake.faxes.single().getString("html"))
        assertEquals("[\"desk\"]", fake.faxes.single().getJSONArray("machines").toString())
        assertTrue(store.list().last().isSelf)
    }

    @Test fun aRefusedSendKeepsNothing() {
        val store = kept()
        fake.status = 404
        val to = Recipient("Dan", "~7K3M9QXA2F")
        try {
            runBlocking { Sender(config, store).sendAgain(AttachedFax.again(fax(), store)!!, listOf(to.number)) }
            fail("a 404 is an error")
        } catch (e: ApiError) {
            assertEquals("NO MACHINE HAS THE HANDLE 7K3M9QXA2F.", sendFailure(e, to))
        }
        assertEquals(listOf("old"), store.list().map { it.id })
    }

    @Test fun opensToTheFirstRecipient() {
        val store = kept()
        assertEquals(Recipient("Dan", "~7K3M9QXA2F"), AttachedFax.again(fax(), store)!!.to)
        val number = fax(to = "+14155550188")
        assertEquals(Recipient("Dan", "+14155550188"), AttachedFax.again(number, store)!!.to)
        assertNull(AttachedFax.again(fax().copy(recipients = emptyList()), store)!!.to)
    }

    @Test fun offeredInEveryStateWhileTheSourceIsKept() {
        for (status in DeliveryStatus.entries) assertTrue(status.name, kept(fax(status)).hasSource(fax(status)))
    }

    @Test fun notOfferedWhenTheSourceIsGone() {
        val store = kept()
        store.photoFile(fax(), 1).delete()
        assertFalse(store.hasSource(fax()))
        assertNull(AttachedFax.again(fax(), store))
        kept()
        assertTrue(store.hasSource(fax()))
        store.htmlFile(fax()).delete()
        assertFalse(store.hasSource(fax()))
        assertNull(AttachedFax.again(fax(), store))
    }

    @Test fun drawnAsItWillPrintNow() {
        val store = kept()
        val now = Instant.parse("2026-12-29T18:00:00Z")
        val attached = AttachedFax.again(fax(), store)!!
        val t = attached.transmission(CoverInput.of(Recipient("Jo", "~4QP7ZX2M9K"), config), now, self = false)
        assertEquals(html, t.getString("html"))
        assertEquals(2, t.getInt("photos"))
        assertEquals("2026-12-29T18:00:00Z", t.getString("date"))
        assertEquals("", t.getString("ref"))
        assertEquals("MARGOT", t.getJSONObject("from").getString("name"))
        assertEquals("4M8RZT2KQB", t.getJSONObject("from").getString("handle"))
        assertEquals("JO", t.getJSONObject("to").getString("name"))
        assertEquals("~4QP7ZX2M9K", t.getJSONObject("to").getString("number"))
        assertFalse(t.has("self"))
        assertTrue(attached.transmission(CoverInput.of(attached.to, config), now, self = true).getBoolean("self"))
    }
}
