package com.artifact.facsimile

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** docs/plans/2026-12-21-print-and-delete.md: PRINT on a sent fax, DELETE on either roll, and the server deletes. */
class PrintAndDeleteTest {
    private val now = 1_800_000_000_000L
    private val hour = 3_600_000L
    private val from = Party("MARGOT", "+151****0142", null)

    private fun fax(statuses: List<DeliveryStatus>, hoursAgo: Double = 1.0) =
        SentFax("s1", "FX-000001", now - (hoursAgo * hour).toLong(), from, 0,
            statuses.mapIndexed { i, s -> SentRecipient("+141****01$i", null, s) })

    // Decision 5

    @Test fun asksTheServerWhileARecipientIsOpen() {
        assertTrue(SentDeletes.asksServer(fax(listOf(DeliveryStatus.WAITING)), now))
        assertTrue(SentDeletes.asksServer(fax(listOf(DeliveryStatus.OK, DeliveryStatus.SENDING)), now))
        assertTrue(SentDeletes.asksServer(fax(listOf(DeliveryStatus.WAITING), 99.5), now))
        assertFalse(SentDeletes.asksServer(fax(listOf(DeliveryStatus.WAITING), 100.0), now))
    }

    @Test fun asksTheServerForReceiptsWithinTheHold() {
        val final = DeliveryStatus.entries.filter { it.isFinal }
        assertTrue(SentDeletes.asksServer(fax(final), now))
        assertTrue(SentDeletes.asksServer(fax(final, 98.9), now))
        assertFalse(SentDeletes.asksServer(fax(final, 99.0), now))
        assertFalse(SentDeletes.asksServer(fax(listOf(DeliveryStatus.UNCLAIMED), 120.0), now))
    }

    // Decision 7

    @Test fun keepsADeleteUntilAnsweredOrPastTheHold() {
        var d = SentDeletes().deleting(fax(listOf(DeliveryStatus.WAITING)), now)
        assertEquals(listOf("s1"), d.pending.map { it.id })
        assertEquals(d, d.deleting(fax(listOf(DeliveryStatus.WAITING)), now))
        assertTrue(SentDeletes().deleting(fax(listOf(DeliveryStatus.OK), 120.0), now).pending.isEmpty())
        assertEquals(d, d.pruned(now))
        assertTrue(d.pruned(now + 100 * hour).pending.isEmpty())
        assertEquals(d, SentDeletes.decode(d.encode()))
        assertEquals(SentDeletes(), SentDeletes.decode(null))
        assertEquals(SentDeletes(), SentDeletes.decode("not json"))
        d = d.answered("s1")
        assertTrue(d.pending.isEmpty())
    }

    // Decisions 3 and 4

    @Test fun dropsAWaitingJobButNotOnePrinting() {
        val jobs = PrintJobs().received("a").again("s1")
        assertNull(jobs.deleted("s1")["s1"])
        assertNotNull(jobs.deleted("s1")["a"])
        val printing = jobs.claim("s1", "DC:0D:30:AA:01:04", "M02 Pro")!!
        assertTrue(printing.isPrinting("s1"))
        assertEquals(printing, printing.deleted("s1"))
        assertEquals(PrintJobs(), PrintJobs().deleted("x"))
    }

    @Test fun dropsAReceiptWaitingForADeletedFax() {
        val o = ReceiptOutbox().receivedFax("t1", now).confirmed("t1")
            .record("t1", ReceiptOutbox.Event.VIEWED, enabled = true)
            .record("t1", ReceiptOutbox.Event.PRINTED, enabled = true)
            .receivedFax("t2", now).record("t2", ReceiptOutbox.Event.VIEWED, enabled = true)
        assertEquals(3, o.pending.size)
        val after = o.deleted("t1")
        assertEquals(listOf(ReceiptOutbox.Report("t2", ReceiptOutbox.Event.VIEWED)), after.pending)
        assertEquals(after, after.deleted("t1"))
    }
}
