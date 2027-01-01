package com.artifact.facsimile

import kotlinx.coroutines.runBlocking
import org.json.JSONObject
import org.junit.After
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.File
import java.time.Instant

/** FORWARD, and covers on SEND AGAIN (docs/plans/2026-12-29-forward-and-resend.md, step 3), against a server on 127.0.0.1. */
class ForwardTest {
    @get:Rule val tmp = TemporaryFolder()

    private val fake = FakeFaxServer()
    @Before fun use() = BundledManifest.use()
    @After fun stop() {
        fake.server.stop(0)
        RendererPackage.use(null)
    }

    private val config by lazy { MachineConfig(fake.url, "Nicholas", "+141****0142", "m1", "t1", handle = "9QXA27K3MF") }
    private val received by lazy { FaxStore(tmp.root) }
    private val sent by lazy { SentStore(tmp.root) }

    // Not images: an attempt to decode or encode them again would fail.
    private val photos = listOf(
        FaxSource.Photo(ByteArray(300) { (it * 7).toByte() }, "image/png"),
        FaxSource.Photo(byteArrayOf(-1, -40, 0, 13, 10, 26), "image/jpeg"),
    )
    private val html = "<article data-form=\"stamp\"><h1>Dinner</h1><img src=\"photo:0\" data-dither=\"dbs\"><img src=\"photo:1\"></article>"

    /** A fax from Margot, saved as a poll saves one. */
    private fun kept(html: String = this.html, photos: List<FaxSource.Photo> = this.photos): SavedFax {
        val from = Party("MARGOT", "+151****0188", "7K3M9QXA2F")
        val t = JSONObject().put("id", "r1").put("ref", "FX-000218").put("from", from.toJson())
            .put("to", Party("NICHOLAS", "+141****0142", "9QXA27K3MF").toJson())
            .put("date", "2026-12-12T17:14:00.000Z").put("html", html).put("photos", photos.size)
        return received.saveFax("r1", ByteArray(0), 384, 100, "FX-000218", from, "2026-12-12T17:14:00.000Z", source = FaxSource(t, photos))
    }

    private val cover get() = Outgoing.of(FaxForm.NONE, null, "See this.", listOf(byteArrayOf(1, 2, 3)), listOf(Dither.Choice()), emptySet())!!
    private val to = listOf("~4QP7ZX2M9K")

    private fun ids(fax: JSONObject) = fax.getJSONArray("photos").let { a -> List(a.length()) { a.getString(it) } }

    @Test fun forwardsWithNoCover() {
        val attached = AttachedFax.forward(kept(), received)!!
        runBlocking { Sender(config, sent).sendAttached(attached, to, listOf("Jo")) }

        val fax = fake.faxes.single()
        val posted = fax.getString("html")
        assertTrue(posted, posted.startsWith("<article></article><article data-attached=\"forward\" data-form=\"stamp\" data-from=\"MARGOT\" data-from-number=\"+151****0188\" data-from-handle=\"7K3M9QXA2F\""))
        assertTrue(posted, posted.contains("FORWARDED FAX. FROM MARGOT, ") && posted.endsWith("<h1>Dinner</h1><img src=\"photo:0\" data-dither=\"dbs\"><img src=\"photo:1\"></article>"))
        assertEquals("~4QP7ZX2M9K", fax.getJSONArray("to").getString(0))
        assertEquals(2, ids(fax).size)
        ids(fax).forEachIndexed { n, id ->
            assertArrayEquals(photos[n].data, fake.photos[id])
            assertEquals(photos[n].type, fake.types[id])
        }
    }

    @Test fun aCoverComesFirstAndItsPhotosAreNumberedFirst() {
        runBlocking { Sender(config, sent).sendAttached(AttachedFax.forward(kept(), received)!!, to, cover = cover) }
        val fax = fake.faxes.single()
        val posted = fax.getString("html")
        assertTrue(posted, posted.startsWith(cover.html + "<article data-attached=\"forward\""))
        assertEquals(listOf("0", "1", "2"), Regex("photo:(\\d)").findAll(posted).map { it.groupValues[1] }.toList())
        val bytes = ids(fax).map { fake.photos[it]!! }
        assertArrayEquals(byteArrayOf(1, 2, 3), bytes[0])
        assertArrayEquals(photos[0].data, bytes[1])
        assertArrayEquals(photos[1].data, bytes[2])
        assertEquals(listOf("image/jpeg", "image/png", "image/jpeg"), ids(fax).map { fake.types[it] })
    }

    @Test fun aForwardCanBeSentAgainAsItWas() {
        val sender = Sender(config, sent)
        runBlocking { sender.sendAttached(AttachedFax.forward(kept(), received)!!, to, listOf("Jo"), cover = cover) }
        val record = sent.list().single()
        assertEquals(3, record.photos)
        assertTrue(sent.hasSource(record))
        val again = AttachedFax.again(record, sent)!!
        assertEquals(Recipient("Jo", "~4QP7ZX2M9K"), again.to)
        runBlocking { sender.sendAttached(again, to) }
        val (first, second) = fake.faxes
        assertEquals(first.getString("html"), second.getString("html"))
        ids(first).zip(ids(second)).forEach { (a, b) ->
            assertArrayEquals(fake.photos[a], fake.photos[b])
            assertEquals(fake.types[a], fake.types[b])
        }
        assertTrue(ids(first).intersect(ids(second).toSet()).isEmpty())
    }

    @Test fun sendAgainUnderACoverAttachesTheOriginal() {
        val fax = SentFax("old", "FX-000001", 1_700_000_000_000L, Party("NICHOLAS", "+141****0142", "9QXA27K3MF"), 0, listOf(SentRecipient("+15105550188", "Margot", DeliveryStatus.OK)))
        sent.save(fax, "<article><p>Hi</p></article>", emptyList())
        runBlocking { Sender(config, sent).sendAttached(AttachedFax.again(fax, sent)!!, to, cover = cover) }
        val posted = fake.faxes.single().getString("html")
        assertTrue(posted, posted.startsWith(cover.html + "<article data-attached=\"again\" data-from=\"NICHOLAS\""))
        assertTrue(posted, posted.contains("data-to-number=\"+151****0188\"") && posted.contains("<p data-fallback=\"\">FAX SENT AGAIN. FROM NICHOLAS, "))
        assertFalse("the recipient's whole number", posted.contains("5105550188"))
    }

    @Test fun toIsEmpty() {
        received.rememberRecipient(Recipient("Dan", "~7K3M9QXA2F"))
        assertNull(AttachedFax.forward(kept(), received)!!.to)
    }

    @Test fun notOfferedWhenTheSourceIsNotKept() {
        val fax = kept()
        assertTrue(received.hasSource(fax.id))
        File(received.sourceFolder(fax.id), "photo-1").delete()
        assertFalse(received.hasSource(fax.id))
        assertNull(AttachedFax.forward(fax, received))
        kept()
        received.removeSource(fax.id)
        assertFalse(received.hasSource(fax.id))
        assertNull(AttachedFax.forward(fax, received))
    }

    @Test fun aCoverHasThePhotosTheFaxLeaves() {
        fun left(n: Int) = AttachedFax.forward(kept(photos = List(n) { photos[0] }), received)!!.photosLeft()
        assertEquals(listOf(4, 4, 4, 3, 2, 1, 0), listOf(0, 1, 4, 5, 6, 7, 8).map(::left))
    }

    @Test fun nothingTypedOnNoneIsNoCover() {
        assertNull(Outgoing.of(FaxForm.NONE, " ", "\n", emptyList(), emptyList(), setOf("reply")))
        assertNotNull(Outgoing.of(FaxForm.NONE, "Re", null, emptyList(), emptyList(), emptySet()))
        assertNotNull(Outgoing.of(FaxForm.NONE, null, null, listOf(ByteArray(1)), emptyList(), emptySet()))
        assertNotNull(Outgoing.of(FaxForm.all.first { it != FaxForm.NONE }, null, null, emptyList(), emptyList(), emptySet()))
    }

    @Test fun oneTooLargeIsNotSent() {
        val attached = AttachedFax.forward(kept(html = "<article><p>${"W".repeat(17_000)}</p></article>"), received)!!
        try {
            runBlocking { Sender(config, sent).sendAttached(attached, to) }
            fail("over 16 KB")
        } catch (e: AttachedFax.Failure) {
            assertEquals("NOT SENT. ATTACHED FAX OVER 16 KB", sendFailure(e, Recipient(null, to[0])))
        }
        val long = Outgoing.of(FaxForm.NONE, null, "W".repeat(17_000), emptyList(), emptyList(), emptySet())
        try {
            runBlocking { Sender(config, sent).sendAttached(AttachedFax.forward(kept(), received)!!, to, cover = long) }
            fail("cover over 16 KB")
        } catch (e: AttachedFax.Failure) {
            assertEquals("NOT SENT. COVER OVER 16 KB", sendFailure(e, Recipient(null, to[0])))
        }
        assertTrue(fake.faxes.isEmpty() && fake.photos.isEmpty() && sent.list().isEmpty())
        // It still shows on the sheet.
        assertTrue(attached.preview(null).html.length > 17_000)
    }

    /** The sheet draws what will be sent, the cover's own words and photos aside. */
    @Test fun aCoverIsDrawnOverTheFax() {
        val attached = AttachedFax.forward(kept(), received)!!
        val input = CoverInput.of(Recipient("Jo", "~4QP7ZX2M9K"), config, attached = attached)
        val now = Instant.parse("2026-12-29T18:00:00Z")
        for (form in FaxForm.all) {
            val drawn = attached.preview(input.html(form))
            // An empty first article would not be drawn, and its page not counted.
            assertFalse(form.id, drawn.html.startsWith("<article></article>"))
            assertTrue(form.id, drawn.html.endsWith(attached.preview(null).html.removePrefix("<article></article>")))
            assertEquals(form.id, photos.map { it.data.toList() }, drawn.photos.map { it.data.toList() })
        }
        val t = input.transmission(attached.preview(null).html, 2, now, self = true)
        assertTrue(t.getBoolean("self"))
        assertEquals("NICHOLAS", t.getJSONObject("from").getString("name"))
    }
}
