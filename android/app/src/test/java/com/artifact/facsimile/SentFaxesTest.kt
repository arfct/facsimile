package com.artifact.facsimile

import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder

/** Sent faxes: kept, listed, pruned, and their statuses (docs/plans/2026-12-13-sent-faxes.md). */
class SentFaxesTest {
    @get:Rule val tmp = TemporaryFolder()

    private val from = Party("MARGOT", "+151****0142", "4M8RZT2KQB")

    private fun fax(id: String, at: Long, photos: Int = 0, recipients: List<SentRecipient>? = null) =
        SentFax(id, "FX-$id", at, from, photos, recipients ?: listOf(SentRecipient("+14155550188", "Dan", DeliveryStatus.WAITING)))

    @Test fun savesAndListsWithFiles() {
        val store = SentStore(tmp.root)
        val t = 1_800_000_000_000L
        store.save(fax("b", t + 60_000, photos = 2), "<article><p>two</p></article>", listOf(byteArrayOf(1), byteArrayOf(2)))
        store.save(fax("a", t), "<article><p>one</p></article>", emptyList())
        val list = store.list()
        assertEquals(listOf("a", "b"), list.map { it.id })
        assertEquals(2, list[1].photos)
        assertEquals("<article><p>two</p></article>", store.html(list[1]))
        assertArrayEquals(byteArrayOf(2), store.photoFile(list[1], 1).readBytes())
        assertEquals(from, list[0].from)
        assertEquals(DeliveryStatus.WAITING, list[0].recipients.single().status)
        assertEquals("Dan", list[0].recipients.single().name)
        assertFalse(list[0].isRendered)
    }

    @Test fun updateKeepsOneRecord() {
        val store = SentStore(tmp.root)
        val f = fax("x", 1L)
        store.save(f, "<article></article>", emptyList())
        store.update(f.copy(width = 384, height = 500, recipients = f.recipients.map { it.copy(status = DeliveryStatus.OK) }))
        val list = store.list()
        assertEquals(1, list.size)
        assertTrue(list[0].isRendered)
        // DELIVERED: every transmission done, the receipts still to ask.
        assertTrue(list[0].isDelivered)
        assertFalse(list[0].isSettled)
        assertEquals(500f, list[0].rows(384))
    }

    @Test fun prunesOldestPastTheLimit() {
        val store = SentStore(tmp.root)
        for (i in 0 until 5) store.save(fax("f$i", 1_000L + i, photos = 1), "<article></article>", listOf(byteArrayOf(9)), limit = 3)
        assertEquals(listOf("f2", "f3", "f4"), store.list().map { it.id })
        assertFalse(store.photoFile(fax("f0", 0), 0).exists())
        assertFalse(store.htmlFile(fax("f1", 0)).exists())
        store.removeAll()
        assertTrue(store.list().isEmpty())
    }

    @Test fun initialStatusFromSendResponse() {
        val response = ApiClient.parseSent(
            """{"ref":"FX-1","transmissions":[{}],"recipients":[{"to":"+14155550188","status":201},{"to":"~7K3M9QXA2F","status":404,"error":"unclaimed"}]}""",
        ).recipients
        val r = SentStatus.initial(listOf("+14155550188", "~7k3m9qxa2f"), listOf("Dan"), response)
        assertEquals(listOf(DeliveryStatus.WAITING, DeliveryStatus.UNCLAIMED), r.map { it.status })
        assertEquals("Dan", r[0].name)
        assertNull(r[1].name)
        // A repeated send has no recipients: all waiting.
        assertEquals(listOf(DeliveryStatus.WAITING), SentStatus.initial(listOf("+14155550188"), emptyList(), emptyList()).map { it.status })
        // 202: nobody has claimed the address yet; the server holds the fax for it.
        val held = ApiClient.parseSent("""{"ref":"FX-2","transmissions":[],"recipients":[{"to":"+14155550199","status":202}]}""").recipients
        assertEquals(listOf(DeliveryStatus.WAITING), SentStatus.initial(listOf("+14155550199"), emptyList(), held).map { it.status })
    }

    @Test fun aggregatesTransmissions() {
        assertNull(SentStatus.aggregate(emptyList()))
        assertEquals(DeliveryStatus.WAITING, SentStatus.aggregate(listOf("queued" to null)))
        assertEquals(DeliveryStatus.SENDING, SentStatus.aggregate(listOf("queued" to null, "sent" to null)))
        assertEquals(DeliveryStatus.OK, SentStatus.aggregate(listOf("done" to "OK", "sent" to null)))
        assertEquals(DeliveryStatus.OK, SentStatus.aggregate(listOf("done" to "OK", "done" to "OK")))
        assertEquals(DeliveryStatus.OK, SentStatus.aggregate(listOf("done" to "OK", "done" to "FAIL")))
        assertEquals(DeliveryStatus.WAITING, SentStatus.aggregate(listOf("queued" to null, "done" to "FAIL")))
        assertEquals(DeliveryStatus.FAIL, SentStatus.aggregate(listOf("done" to "FAIL", "done" to "FAIL")))
    }

    @Test fun appliesReport() {
        val f = fax("r", System.currentTimeMillis(), recipients = listOf(
            SentRecipient("+14155550188", null, DeliveryStatus.WAITING),
            SentRecipient("~7K3M9QXA2F", "Margot", DeliveryStatus.WAITING),
            SentRecipient("a@b.co", null, DeliveryStatus.UNCLAIMED),
        ))
        val report = """
            {"id":"r","ref":"FX-000001","transmissions":[
              {"id":"t1","to":"+14155550188","start":null,"duration":null,"state":"done","result":"OK","reason":null,"attempts":1},
              {"id":"t2","to":"+14155550188","start":null,"duration":null,"state":"sent","result":null,"reason":null,"attempts":1},
              {"id":"t3","to":"~7K3M9QXA2F","start":null,"duration":null,"state":"done","result":"OK","reason":null,"attempts":2}
            ]}
        """.trimIndent()
        val next = SentStatus.applying(report, f, now = 5L)
        assertEquals(listOf(DeliveryStatus.OK, DeliveryStatus.OK, DeliveryStatus.UNCLAIMED), next.recipients.map { it.status })
        assertEquals(5L, next.checkedAt)
        // Junk leaves the statuses alone.
        assertEquals(f.recipients, SentStatus.applying("nope", f).recipients)
    }

    @Test fun goneMeansOkWithinTheHold() {
        val now = 10_000_000_000L
        val f = fax("g", now - 3_600_000, recipients = listOf(
            SentRecipient("+14155550188", null, DeliveryStatus.SENDING),
            SentRecipient("+14155550123", null, DeliveryStatus.UNCLAIMED),
        ))
        assertEquals(listOf(DeliveryStatus.OK, DeliveryStatus.UNCLAIMED), SentStatus.applyingGone(f, now).recipients.map { it.status })
        assertEquals(listOf(DeliveryStatus.ENDED), SentStatus.applyingGone(fax("o", now - SentStatus.HOLD_MS - 10), now).recipients.map { it.status })
        assertTrue(SentStatus.worthAsking(f, now))
        assertNull(SentStatus.expired(f, now))
        val older = fax("p", now - SentStatus.HOLD_MS - SentStatus.SLACK_MS - 1)
        assertFalse(SentStatus.worthAsking(older, now))
        assertEquals(listOf(DeliveryStatus.ENDED), SentStatus.expired(older, now)?.recipients?.map { it.status })
    }

    @Test fun masksAsTheServerDoes() {
        assertEquals("+151****0142", SentStatus.mask("+15105550142"))
        assertEquals("+1234567", SentStatus.mask("+1234567"))
        assertEquals("m***@example.com", SentStatus.mask("margot@example.com"))
        assertEquals("~7K3M9QXA2F", SentStatus.mask("~7K3M9QXA2F"))
    }

    @Test fun transmissionForTheRenderer() {
        val f = fax("t", 1_800_000_000_000L, photos = 1, recipients = listOf(SentRecipient("+14155550188", "Dan", DeliveryStatus.OK)))
        val t = SentStatus.transmission(f, "<article></article>")
        assertEquals("FX-t", t.getString("ref"))
        assertEquals(1, t.getInt("photos"))
        assertEquals("4M8RZT2KQB", t.getJSONObject("from").getString("handle"))
        assertEquals("DAN", t.getJSONObject("to").getString("name"))
        assertEquals("+141****0188", t.getJSONObject("to").getString("number"))
        assertEquals("2027-01-15T08:00:00Z", t.getString("date"))
        assertNotNull(Transmission.parse(t.toString()))
    }

    @Test fun labelsAreCapsAndFinality() {
        assertTrue(DeliveryStatus.entries.all { it.label == it.label.uppercase() })
        assertEquals(
            listOf(DeliveryStatus.UNCLAIMED, DeliveryStatus.OK, DeliveryStatus.VIEWED, DeliveryStatus.PRINTED, DeliveryStatus.FAIL, DeliveryStatus.ENDED),
            DeliveryStatus.entries.filter { it.isFinal },
        )
        assertEquals("7K3M9QXA2F", SentRecipient("~7k3m9qxa2f", null, DeliveryStatus.OK).display.removePrefix("~"))
        assertEquals("DAN +1 415 555 0188", SentRecipient("+14155550188", "Dan", DeliveryStatus.OK).display)
        assertEquals("+1 415 555 0188", SentRecipient("+14155550188", null, DeliveryStatus.OK).display)
        assertEquals(DeliveryStatus.ENDED, DeliveryStatus.parse("ended"))
        assertEquals(DeliveryStatus.WAITING, DeliveryStatus.parse(null))
    }
}
