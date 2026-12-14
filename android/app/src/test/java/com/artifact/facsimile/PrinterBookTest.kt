package com.artifact.facsimile

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** More than one printer: the list, its storage, the migration and the fan-out of each fax. */
class PrinterBookTest {
    private val netum = SavedPrinter("DC:0D:30:AA:01:02", "TM-m30III", PrinterTransport.LE, PrinterDialect.ESCPOS)
    private val stone = SavedPrinter("DC:0D:30:AA:01:03", "Stone Printer", PrinterTransport.CLASSIC, PrinterDialect.CAT, guessed = true)
    private val m02 = SavedPrinter("DC:0D:30:AA:01:04", "M02 Pro", PrinterTransport.LE, enabled = false)

    @Test fun theListRoundTrips() {
        val list = listOf(netum, stone, m02.copy(storeBands = true))
        assertEquals(list, PrinterBook.decode(PrinterBook.encode(list)))
        assertEquals(emptyList<SavedPrinter>(), PrinterBook.decode(null))
        assertEquals(emptyList<SavedPrinter>(), PrinterBook.decode("not json"))
    }

    @Test fun missingFieldsTakeDefaults() {
        val list = PrinterBook.decode("""[{"address":"aa:bb","name":"TM-m30III"},{"name":"no address"}]""")
        assertEquals(1, list.size)
        val p = list[0]
        assertEquals(PrinterProfile.NT861, p.profile)
        assertEquals(PrinterTransport.LE, p.transport)
        assertNull(p.dialect)
        assertTrue(p.enabled)
        assertTrue(p.storeBands)
    }

    @Test fun addingKeepsOrderAndReplacesTheSameAddress() {
        var list = PrinterBook.add(emptyList(), netum)
        list = PrinterBook.add(list, stone)
        assertEquals(listOf(netum, stone), list)
        // The same printer again (another case): replaced in place, its switch kept.
        list = PrinterBook.add(PrinterBook.add(list, m02).let { l -> l.map { if (it == netum) it.copy(enabled = false) else it } },
            netum.copy(address = netum.address.lowercase(), name = "NT-861"))
        assertEquals(3, list.size)
        assertEquals("NT-861", list[0].name)
        assertFalse(list[0].enabled)
        assertEquals(listOf(stone, m02), PrinterBook.remove(list, netum.address))
    }

    @Test fun theOnePrinterIsMigratedWithWhatWaitsForIt() {
        val (list, queues) = PrinterBook.migrate(stone, listOf("f1", "f2", "f1"))
        assertEquals(listOf(stone), list)
        assertEquals(listOf("f1", "f2"), queues.of(stone.address))
        assertTrue(list[0].enabled)
        val (none, empty) = PrinterBook.migrate(null, listOf("f1"))
        assertTrue(none.isEmpty())
        assertTrue(empty.waiting.isEmpty())
        assertTrue(PrinterBook.migrate(stone, emptyList()).second.waiting.isEmpty())
    }

    @Test fun aFaxFansOutToEveryPrinterThatIsOn() {
        val printers = listOf(netum, stone, m02)
        val q = PrintQueues().add("f1", printers).add("f2", printers)
        assertEquals(listOf("f1", "f2"), q.of(netum.address))
        assertEquals(listOf("f1", "f2"), q.of(stone.address.lowercase()))
        assertTrue(q.of(m02.address).isEmpty())
        assertEquals(4, q.count(printers))
        // Queued twice: once.
        assertEquals(q, q.add("f1", printers))
    }

    @Test fun onePrinterFailingLeavesTheOthers() {
        val printers = listOf(netum, stone)
        var q = PrintQueues().add("f1", printers)
        // The NT-861 printed; the CTP500 is out of range.
        q = q.done("f1", netum.address)
        assertTrue(q.of(netum.address).isEmpty())
        assertEquals(listOf("f1"), q.of(stone.address))
        assertTrue(q.waits("f1", printers))
        // The CTP500 turned off: nothing waits on a printer that is on.
        assertFalse(q.waits("f1", listOf(netum, stone.copy(enabled = false))))
        q = q.done("f1", stone.address)
        assertFalse(q.waits("f1", printers))
        assertTrue(q.waiting.isEmpty())
    }

    @Test fun droppingAPrinterDropsItsQueue() {
        val printers = listOf(netum, stone)
        val q = PrintQueues().add("f1", printers).drop(stone.address.lowercase())
        assertTrue(q.of(stone.address).isEmpty())
        assertEquals(listOf("f1"), q.of(netum.address))
    }

    @Test fun queuesRoundTrip() {
        val q = PrintQueues().add("f1", listOf(netum, stone)).add("f2", netum.address)
        assertEquals(q, PrintQueues.decode(q.encode()))
        assertEquals(PrintQueues(), PrintQueues.decode(null))
        assertEquals(PrintQueues(), PrintQueues.decode("[]"))
    }

    @Test fun theAppearingPrinterMustBeAddedAndOn() {
        val printers = listOf(netum, m02)
        assertEquals(netum, BackgroundPrinting.appeared(netum.address.lowercase(), printers))
        assertNull(BackgroundPrinting.appeared(m02.address, printers))
        assertNull(BackgroundPrinting.appeared("11:22:33:44:55:66", printers))
        assertNull(BackgroundPrinting.appeared(null, printers))
    }
}
