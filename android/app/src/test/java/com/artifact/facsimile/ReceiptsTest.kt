package com.artifact.facsimile

import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.time.Instant
import java.util.TimeZone

/** docs/plans/2026-12-20-viewed-printed.md: the sender's DELIVERED, VIEWED and PRINTED, and what a recipient reports. */
class ReceiptsTest {
    private val from = Party("MARGOT", "+151****0142", null)

    private fun fax(recipients: List<SentRecipient>, at: Long = System.currentTimeMillis()) =
        SentFax("f", "FX-000001", at, from, 0, recipients)

    private fun body(vararg r: Map<String, String?>): String = JSONObject()
        .put("id", "f")
        .put("receipts", JSONArray(r.map { m -> JSONObject().apply { m.forEach { (k, v) -> put(k, v ?: JSONObject.NULL) } } }))
        .toString()

    private fun ms(s: String) = Instant.parse(s).toEpochMilli()

    @Test fun labelsTheSteps() {
        assertEquals("DELIVERED", DeliveryStatus.OK.label)
        assertEquals("SEEN", DeliveryStatus.VIEWED.label)
        assertEquals("PRINTED", DeliveryStatus.PRINTED.label)
        assertTrue(DeliveryStatus.OK.awaitsReceipt && DeliveryStatus.PRINTED.awaitsReceipt && !DeliveryStatus.VIEWED.awaitsReceipt)
        // A record saved before keeps reading: OK is still stored as `ok`.
        val old = SentRecipient.fromJson(JSONObject("""{"to":"+141****0188","status":"ok"}"""))
        assertEquals(DeliveryStatus.OK, old?.status)
        assertNull(old?.viewedAt)
        val r = SentRecipient("x", null, DeliveryStatus.PRINTED, viewedAt = 1L, printedAt = 2L)
        assertEquals(r, SentRecipient.fromJson(r.toJson()))
        assertEquals("printed", r.toJson().getString("status"))
    }

    @Test fun takesTheFurthestStepOfAnyMachine() {
        val f = fax(listOf(
            SentRecipient("+141****0188", "Dan", DeliveryStatus.OK),
            SentRecipient("~7K3M9QXA2F", "Margot", DeliveryStatus.OK),
            SentRecipient("+141****0123", null, DeliveryStatus.OK),
            SentRecipient("a@b.co", null, DeliveryStatus.UNCLAIMED),
        ))
        val next = SentStatus.applyingReceipts(receipts = body(
            mapOf("to" to "+141****0188", "delivered" to "2026-12-20T10:00:00.000Z", "viewed" to null, "printed" to null),
            mapOf("to" to "+141****0188", "delivered" to "2026-12-20T10:00:01.000Z", "viewed" to null, "printed" to "2026-12-20T10:01:00.000Z"),
            mapOf("to" to "~7k3m9qxa2f", "delivered" to "2026-12-20T10:00:00.000Z", "viewed" to "2026-12-20T10:02:00Z", "printed" to null),
            mapOf("to" to "+141****0123", "delivered" to "2026-12-20T10:00:00.000Z", "viewed" to null, "printed" to null),
        ), fax = f)
        assertEquals(listOf(DeliveryStatus.PRINTED, DeliveryStatus.VIEWED, DeliveryStatus.OK, DeliveryStatus.UNCLAIMED), next.recipients.map { it.status })
        assertEquals(ms("2026-12-20T10:01:00Z"), next.recipients[0].statusTime)
        assertEquals(ms("2026-12-20T10:02:00Z"), next.recipients[1].statusTime)
        assertNull(next.recipients[2].statusTime)
        assertFalse(next.isSettled)
        assertEquals(f.recipients, SentStatus.applyingReceipts(receipts = "nope", fax = f).recipients)
    }

    @Test fun seenComesAfterPrinted() {
        val f = fax(listOf(SentRecipient("+141****0188", "Dan", DeliveryStatus.PRINTED)))
        val next = SentStatus.applyingReceipts(receipts = body(
            mapOf("to" to "+141****0188", "delivered" to "2026-12-20T10:00:00.000Z", "viewed" to "2026-12-20T10:05:00.000Z", "printed" to "2026-12-20T10:01:00.000Z"),
        ), fax = f)
        assertEquals(DeliveryStatus.VIEWED, next.recipients[0].status)
        assertEquals(ms("2026-12-20T10:05:00Z"), next.recipients[0].statusTime)
        assertTrue(next.isSettled)
    }

    @Test fun namesTheAddress() {
        val number = PhoneNumber.display("+14155550188")
        assertEquals("DAN $number", SentRecipient("+14155550188", "Dan", DeliveryStatus.OK).display)
        assertEquals(number, SentRecipient("+14155550188", " ", DeliveryStatus.OK).display)
        assertEquals("MARGOT ~7K3M9QXA2F", SentRecipient("~7k3m9qxa2f", "Margot", DeliveryStatus.OK).display)
        assertEquals("A@B.CO", SentRecipient("a@b.co", "a@b.co", DeliveryStatus.OK).display)
    }

    @Test fun neverMovesBack() {
        val f = fax(listOf(SentRecipient("+141****0188", null, DeliveryStatus.PRINTED, printedAt = 5L),
            SentRecipient("+141****0199", null, DeliveryStatus.FAIL)))
        val next = SentStatus.applyingReceipts(receipts = body(
            mapOf("to" to "+141****0188", "delivered" to "2026-12-20T10:00:00.000Z", "viewed" to null, "printed" to null),
            mapOf("to" to "+141****0199", "delivered" to "2026-12-20T10:00:00.000Z", "viewed" to null, "printed" to "2026-12-20T10:00:00.000Z"),
        ), fax = f)
        assertEquals(listOf(DeliveryStatus.PRINTED, DeliveryStatus.FAIL), next.recipients.map { it.status })
        assertEquals(5L, next.recipients[0].printedAt)
        val viewed = fax(listOf(SentRecipient("+141****0188", null, DeliveryStatus.VIEWED, viewedAt = 5L)))
        val report = """{"id":"f","transmissions":[{"id":"t","to":"+141****0188","state":"done","result":"OK"}]}"""
        assertEquals(DeliveryStatus.VIEWED, SentStatus.applying(report, viewed).recipients[0].status)
    }

    @Test fun deliveredWaitsForEveryMachineButViewedDoesNot() {
        val f = fax(listOf(SentRecipient("+141****0188", null, DeliveryStatus.SENDING)))
        val delivered = body(mapOf("to" to "+141****0188", "delivered" to "2026-12-20T10:00:00.000Z", "viewed" to null, "printed" to null))
        assertEquals(DeliveryStatus.SENDING, SentStatus.applyingReceipts(receipts = delivered, fax = f).recipients[0].status)
        val viewed = body(mapOf("to" to "+141****0188", "delivered" to "2026-12-20T10:00:00.000Z", "viewed" to "2026-12-20T10:00:09.000Z", "printed" to null))
        assertEquals(DeliveryStatus.VIEWED, SentStatus.applyingReceipts(receipts = viewed, fax = f).recipients[0].status)
    }

    @Test fun asksUntilPrintedOrPastTheHold() {
        val now = 10_000_000_000L
        val delivered = fax(listOf(SentRecipient("+141****0188", null, DeliveryStatus.OK)), now - 3_600_000)
        assertTrue(delivered.isDelivered && !delivered.isSettled)
        assertTrue(SentStatus.worthAsking(delivered, now))
        assertTrue(SentStatus.wantsReceipts(delivered, false))
        assertNull(SentStatus.expired(delivered, now))
        val printed = fax(listOf(SentRecipient("+141****0188", null, DeliveryStatus.VIEWED)), now - 3_600_000)
        assertTrue(printed.isSettled)
        assertFalse(SentStatus.worthAsking(printed, now))
        val sending = fax(listOf(SentRecipient("+141****0188", null, DeliveryStatus.SENDING)), now)
        assertFalse(SentStatus.wantsReceipts(sending, false))
        assertTrue(SentStatus.wantsReceipts(sending, true))
        val old = fax(listOf(SentRecipient("+141****0188", null, DeliveryStatus.OK), SentRecipient("+141****0199", null, DeliveryStatus.SENDING)),
            now - SentStatus.HOLD_MS - SentStatus.SLACK_MS - 1)
        assertFalse(SentStatus.worthAsking(old, now))
        assertEquals(listOf(DeliveryStatus.OK, DeliveryStatus.ENDED), SentStatus.expired(old, now)?.recipients?.map { it.status })
        val oldViewed = fax(listOf(SentRecipient("+141****0188", null, DeliveryStatus.VIEWED)), now - SentStatus.HOLD_MS - SentStatus.SLACK_MS - 1)
        assertNull(SentStatus.expired(oldViewed, now))
    }

    @Test fun linesGiveTheTime() {
        val zone = TimeZone.getTimeZone("America/Los_Angeles")
        val at = ms("2026-12-20T18:05:00Z")
        val now = at + 600_000
        fun line(r: SentRecipient) = ReceiptLine.status(r, now, zone)
        assertEquals("DELIVERED", line(SentRecipient("x", null, DeliveryStatus.OK)))
        assertEquals("SEEN 10:05 AM", line(SentRecipient("x", null, DeliveryStatus.VIEWED, viewedAt = at)))
        assertEquals("PRINTED 10:05 AM", line(SentRecipient("x", null, DeliveryStatus.PRINTED, viewedAt = at, printedAt = at)))
        assertEquals("PRINTED 10:05", ReceiptLine.status(SentRecipient("x", null, DeliveryStatus.PRINTED, printedAt = at), now, zone, hours24 = true))
        assertEquals("WAITING FOR RECEIVER", line(SentRecipient("x", null, DeliveryStatus.WAITING)))
    }

    // The recipient's side

    @Test fun reportsEachEventOnceAfterTheConfirmation() {
        var o = ReceiptOutbox().receivedFax("t1").record("t1", ReceiptOutbox.Event.VIEWED, true)
        assertEquals(listOf(ReceiptOutbox.Report("t1", ReceiptOutbox.Event.VIEWED)), o.pending)
        assertTrue(o.sendable.isEmpty())
        o = o.confirmed("t1")
        assertEquals(1, o.sendable.size)
        assertEquals(o, o.record("t1", ReceiptOutbox.Event.VIEWED, true))
        o = o.answered(ReceiptOutbox.Report("t1", ReceiptOutbox.Event.VIEWED))
        assertTrue(o.pending.isEmpty())
        assertEquals(o, o.record("t1", ReceiptOutbox.Event.VIEWED, true))
        o = o.record("t1", ReceiptOutbox.Event.PRINTED, true)
        assertEquals(listOf(ReceiptOutbox.Report("t1", ReceiptOutbox.Event.PRINTED)), o.sendable)
        assertEquals(o, ReceiptOutbox.decode(o.encode()))
        assertEquals(ReceiptOutbox(), ReceiptOutbox.decode(null))
        assertEquals(ReceiptOutbox(), ReceiptOutbox.decode("junk"))
    }

    @Test fun reportsNothingOffOrForAFaxNotReceived() {
        val o = ReceiptOutbox().receivedFax("t1").confirmed("t1")
        assertEquals(o, o.record("t1", ReceiptOutbox.Event.VIEWED, false))
        assertEquals(o, o.record("myself-1", ReceiptOutbox.Event.PRINTED, true))
        assertTrue(o.record("t1", ReceiptOutbox.Event.PRINTED, true).cleared().pending.isEmpty())
    }

    @Test fun forgetsAfterTheHold() {
        val then = 1_800_000_000_000L
        val o = ReceiptOutbox().receivedFax("old", then).receivedFax("new", then + 3_600_000)
            .record("old", ReceiptOutbox.Event.VIEWED, true).record("new", ReceiptOutbox.Event.VIEWED, true)
        val p = o.pruned(then + SentStatus.HOLD_MS + 1)
        assertEquals(setOf("new"), p.received.keys)
        assertEquals(listOf("new"), p.pending.map { it.transmission })
    }

    @Test fun unconfirmedIsNotReportedPrinted() {
        val before = PrintJobs().received("a").received("b").received("c")
            .claim("a", "P", "P1")!!.claim("b", "P", "P1")!!.claim("c", "P", "P1")!!
        val after = before
            .settle("a", PrintSent.ALL, null)
            .settle("b", PrintSent.ALL, "NO ANSWER")
            .settle("c", PrintSent.NOTHING, "OFF", permanent = true)
        assertEquals(PrintJob.State.PRINTED, after.jobs["a"]?.state)
        assertEquals(PrintJob.State.UNCONFIRMED, after.jobs["b"]?.state)
        assertEquals(PrintJob.State.FAILED, after.jobs["c"]?.state)
        assertEquals(listOf("a"), ReceiptOutbox.newlyPrinted(before, after))
        assertTrue(ReceiptOutbox.newlyPrinted(after, after).isEmpty())
    }
}
