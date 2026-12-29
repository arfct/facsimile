package com.artifact.facsimile

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.util.Calendar
import java.util.TimeZone

/** docs/plans/2026-12-19-print-once-nearest.md. The same cases as ios/FacsimileTests/PrintOnceTests.swift. */
class PrintOnceTest {
    private val a = "AA:AA:AA:AA:AA:AA"
    private val b = "BB:BB:BB:BB:BB:BB"
    private val c = "192.168.1.50:9100"

    private fun claimed() = PrintJobs().received("f1").claim("f1", a, "A")!!

    // Once

    @Test fun aFaxIsQueuedOnceHoweverOftenItIsReceived() {
        val once = PrintJobs().received("f1")
        assertEquals(PrintJob(), once["f1"])
        assertEquals(once, once.received("f1"))
        // Printed already: a second delivery does not queue it again.
        val printed = claimed().settle("f1", PrintSent.ALL, null)
        assertEquals(printed, printed.received("f1"))
        assertTrue(printed.open.isEmpty())
    }

    @Test fun onlyOnePrinterCanClaimAFax() {
        val jobs = PrintJobs().received("f1")
        val claimed = jobs.claim("f1", a, "A")!!
        assertEquals(PrintJob.State.PRINTING, claimed["f1"]?.state)
        assertEquals(a, claimed["f1"]?.printer)
        // A push, a poll, the worker or another printer looking meanwhile gets nothing.
        assertNull(claimed.claim("f1", b, "B"))
        assertNull(claimed.claim("f1", a, "A"))
        assertNull(jobs.claim("f2", a, "A"))
        // Nor once it has printed.
        assertNull(claimed.settle("f1", PrintSent.ALL, null).claim("f1", b, "B"))
    }

    @Test fun printedIsMarkedOnlyWhenTheJobWasSent() {
        val done = claimed().settle("f1", PrintSent.ALL, null, now = 1_800_000_000_000)
        assertEquals(PrintJob(PrintJob.State.PRINTED, a, "A", at = 1_800_000_000_000, tries = 1), done["f1"])
        // Settling twice, or a fax that was never claimed, changes nothing.
        assertEquals(done, done.settle("f1", PrintSent.NOTHING, "X"))
        val waiting = PrintJobs().received("f1")
        assertEquals(waiting, waiting.settle("f1", PrintSent.ALL, null))
    }

    @Test fun whatAFailureDoesDependsOnHowMuchWasSent() {
        assertEquals(PrintOnce.Outcome.PRINTED, PrintOnce.outcome(PrintSent.ALL, failed = false, permanent = false))
        assertEquals(PrintOnce.Outcome.RETRY_ANYWHERE, PrintOnce.outcome(PrintSent.NOTHING, failed = true, permanent = false))
        assertEquals(PrintOnce.Outcome.RETRY_HERE, PrintOnce.outcome(PrintSent.PART, failed = true, permanent = false))
        assertEquals(PrintOnce.Outcome.UNCONFIRMED, PrintOnce.outcome(PrintSent.ALL, failed = true, permanent = false))
        assertEquals(PrintOnce.Outcome.GAVE_UP, PrintOnce.outcome(PrintSent.NOTHING, failed = true, permanent = true))
        assertEquals(PrintOnce.Outcome.RETRY_HERE, PrintOnce.outcome(PrintSent.PART, failed = true, permanent = true))
    }

    @Test fun nothingSentGoesToAnotherPrinterAndPartSentStaysWithItsOwn() {
        // Nothing reached A: B may take it.
        val free = claimed().settle("f1", PrintSent.NOTHING, "NOT CONNECTED")
        assertEquals(PrintJob.State.WAITING, free["f1"]?.state)
        assertFalse(free["f1"]!!.held)
        assertEquals(b, free.claim("f1", b, "B")?.get("f1")?.printer)
        // Part of it is on A's paper: only A may finish it, whatever the case of its address.
        val held = claimed().settle("f1", PrintSent.PART, "DISCONNECTED")
        assertTrue(held["f1"]!!.held)
        assertNull(held.claim("f1", b, "B"))
        assertEquals(PrintJob.State.PRINTING, held.claim("f1", a.lowercase(), "A")?.get("f1")?.state)
        // All of it went and the printer did not confirm: not sent again.
        val sent = claimed().settle("f1", PrintSent.ALL, "NO ANSWER")
        assertEquals(PrintJob.State.UNCONFIRMED, sent["f1"]?.state)
        assertNull(sent.claim("f1", a, "A"))
        assertTrue(sent.open.isEmpty())
        // An unreadable fax is given up on.
        val bad = claimed().settle("f1", PrintSent.NOTHING, "FAX UNREADABLE", permanent = true)
        assertEquals(PrintJob.State.FAILED, bad["f1"]?.state)
        assertNull(bad.claim("f1", a, "A"))
    }

    @Test fun aJobCutOffByTheAppClosingWaitsForItsPrinter() {
        val back = PrintJobs().received("f1").received("f2").claim("f1", a, "A")!!.recovered()
        assertEquals(PrintJob(PrintJob.State.WAITING, a, "A", held = true, reason = "CUT SHORT"), back["f1"])
        assertEquals(PrintJob(), back["f2"])
        assertNull(back.claim("f1", b, "B"))
    }

    @Test fun printFromTheMenuStartsAgainButNotWhilePrinting() {
        assertEquals(claimed(), claimed().again("f1"))
        assertEquals(PrintJob(), claimed().settle("f1", PrintSent.ALL, null).again("f1")["f1"])
        assertEquals(PrintJob(), PrintJobs().again("f9")["f9"])
    }

    @Test fun turningAPrinterOffFreesWhatItHeldAndTheLastOneDropsWhatWaits() {
        val held = PrintJobs().received("f1").received("f2").claim("f1", a, "A")!!.settle("f1", PrintSent.PART, "DISCONNECTED")
        val freed = held.released(listOf(b))
        assertFalse(freed["f1"]!!.held)
        assertNotNull(freed.claim("f1", b, "B"))
        assertEquals(held, held.released(listOf(a, b)))
        // No printer left: nothing waits; what printed keeps its record.
        val none = held.claim("f2", b, "B")!!.settle("f2", PrintSent.ALL, null).released(emptyList())
        assertNull(none["f1"])
        assertEquals(PrintJob.State.PRINTED, none["f2"]?.state)
    }

    // MYSELF

    @Test fun aMyselfPrintClaimsItsOnePrinterDirectly() {
        // A fax with no job, one waiting for the nearest, or one printed: claimed for A, held.
        val mine = PrintJob(PrintJob.State.PRINTING, a, "A", held = true, chosen = true)
        assertEquals(mine, PrintJobs().claimOnly("f1", a, "A")?.get("f1"))
        assertEquals(mine, PrintJobs().received("f1").claimOnly("f1", a, "A")?.get("f1"))
        val printed = PrintJobs().received("f1").claim("f1", b, "B")!!.settle("f1", PrintSent.ALL, null)
        assertEquals(mine, printed.claimOnly("f1", a, "A")?.get("f1"))
        // Printing now, here or anywhere: not claimed again.
        val claimed = PrintJobs().claimOnly("f1", a, "A")!!
        assertNull(claimed.claimOnly("f1", a, "A"))
        assertNull(claimed.claim("f1", b, "B"))
        assertEquals(PrintJob.State.PRINTED, claimed.settleOnly("f1", PrintSent.ALL, null, keep = true)["f1"]?.state)
    }

    @Test fun aMyselfPrintThatFailsWaitsForItsPrinterOnlyWhileThatPrinterIsOn() {
        val claimed = PrintJobs().claimOnly("f1", a, "A")!!
        // On: nothing sent still waits for A alone, never the nearest.
        val kept = claimed.settleOnly("f1", PrintSent.NOTHING, "NOT CONNECTED", keep = true)
        assertEquals(PrintJob.State.WAITING, kept["f1"]?.state)
        assertTrue(kept["f1"]!!.held)
        assertNull(kept.claim("f1", b, "B"))
        assertEquals(a, PrintOnce.printerFor(kept["f1"]!!, listOf(b, a)))
        assertNull(PrintOnce.printerFor(kept["f1"]!!, listOf(b)))
        assertEquals(PrintJob.State.PRINTING, kept.claim("f1", a, "A")?.get("f1")?.state)
        // Off: nothing waits, whatever was sent.
        for (sent in listOf(PrintSent.NOTHING, PrintSent.PART)) {
            val off = claimed.settleOnly("f1", sent, "NOT CONNECTED", keep = false)
            assertEquals(PrintJob.State.FAILED, off["f1"]?.state)
            assertTrue(off.open.isEmpty())
        }
        // Sent whole: not sent again, on or off.
        assertEquals(PrintJob.State.UNCONFIRMED, claimed.settleOnly("f1", PrintSent.ALL, "NO ANSWER", keep = false)["f1"]?.state)
    }

    // PRINT TO (docs/plans/2026-12-29-print-to-menu.md)

    @Test fun aChosenPrinterKeepsTheFaxThroughEveryFailure() {
        var jobs = PrintJobs().claimOnly("f1", a, "A")!!.settleOnly("f1", PrintSent.NOTHING, "NOT CONNECTED", keep = true)
        // Claimed again by the queue, and failed again with nothing sent: still A's.
        repeat(3) {
            jobs = jobs.claim("f1", a, "A")!!.settle("f1", PrintSent.NOTHING, "NO PAPER OR LID OPEN")
            assertTrue(jobs["f1"]!!.held)
            assertNull(jobs.claim("f1", b, "B"))
        }
        assertEquals("NOT PRINTED ON A: NO PAPER OR LID OPEN. WILL RETRY", PrintOnce.line(jobs["f1"]))
        assertEquals(jobs, PrintJobs.decode(jobs.encode()))
        // One no person chose is still freed for the nearest.
        val free = PrintJobs().received("f2").claim("f2", a, "A")!!.settle("f2", PrintSent.NOTHING, "NOT CONNECTED")
        assertEquals(false, free["f2"]?.held)
        // PRINT after it: any printer.
        assertEquals(PrintJob(), jobs.again("f1")["f1"])
    }

    @Test fun aChosenPrinterTurnedOffFailsTheFaxAndNoOtherTakesIt() {
        val kept = PrintJobs().claimOnly("f1", a, "A")!!.settleOnly("f1", PrintSent.NOTHING, "NOT CONNECTED", keep = true)
        assertEquals(kept, kept.released(listOf(a, b)))
        for (left in listOf(listOf(b), emptyList())) {
            val off = kept.released(left)
            assertEquals(PrintJob.State.FAILED, off["f1"]?.state)
            assertNull(off.claim("f1", b, "B"))
        }
    }

    @Test fun printNamesTheNearestAvailableOrTheOnlyPrinter() {
        assertEquals(b, PrintOnce.target(listOf(b, a), listOf(a, b)))
        assertEquals(a, PrintOnce.target(emptyList(), listOf(a)))
        assertNull(PrintOnce.target(emptyList(), listOf(a, b)))
    }

    @Test fun printToIsOfferedWhenThereIsAChoice() {
        assertEquals(false, PrintOnce.offersChoice(0, 0))
        assertEquals(false, PrintOnce.offersChoice(1, 1))
        assertEquals(true, PrintOnce.offersChoice(1, 0))
        assertEquals(true, PrintOnce.offersChoice(2, 1))
    }

    @Test fun theOldQueuesBecomeOneJobAFax() {
        val printers = listOf(
            SavedPrinter(a, "A", PrinterTransport.LE),
            SavedPrinter(b, "B", PrinterTransport.LE),
            SavedPrinter(c, "C", PrinterTransport.NETWORK, enabled = false),
        )
        val queues = PrintQueues().add("f1", a).add("f1", b).add("f2", b).add("f3", c)
        val jobs = PrintJobs.migrate(queues, printers)
        assertEquals(mapOf("f1" to PrintJob(), "f2" to PrintJob()), jobs.jobs)
        assertEquals(mapOf("f2" to PrintJob()), jobs.kept(setOf("f2")).jobs)
    }

    @Test fun jobsRoundTripAndCount() {
        val jobs = PrintJobs().received("f1").received("f2").received("f3")
            .claim("f1", a, "A")!!.settle("f1", PrintSent.PART, "DISCONNECTED")
            .claim("f3", b, "B")!!.settle("f3", PrintSent.ALL, null, now = 42)
        assertEquals(jobs, PrintJobs.decode(jobs.encode()))
        assertEquals(PrintJobs(), PrintJobs.decode(null))
        assertEquals(PrintJobs(), PrintJobs.decode("not json"))
        assertEquals(2, jobs.waitingCount)
        assertEquals(2, jobs.count(a))
        assertEquals(1, jobs.count(b))
        assertEquals(mapOf(b to 42L), jobs.lastPrinted)
        assertEquals("10.0.0.9:9100", jobs.readdress(b, "10.0.0.9:9100")["f3"]?.printer)
    }

    // Nearest

    private fun bt(address: String, rssi: Int?, connected: Boolean = true, isDefault: Boolean = false, last: Long? = null) =
        PrintOnce.Candidate(address, bluetooth = true, connected = connected, rssi = rssi, isDefault = isDefault, lastPrinted = last)

    @Test fun theStrongestSignalIsNearest() {
        assertEquals(listOf(b, c, a), PrintOnce.nearest(listOf(bt(a, -80), bt(b, -50), bt(c, -65))))
        assertEquals(emptyList<String>(), PrintOnce.nearest(emptyList()))
    }

    @Test fun within10dBTheDefaultThenTheLastToPrintThenTheFirstAdded() {
        // B is 6 dB stronger than the default A: as near, so the default has it.
        assertEquals(listOf(a, b), PrintOnce.nearest(listOf(bt(b, -50), bt(a, -56, isDefault = true))))
        // 11 dB apart is nearer, default or not.
        assertEquals(listOf(b, a), PrintOnce.nearest(listOf(bt(a, -61, isDefault = true), bt(b, -50))))
        assertEquals(listOf(b, a), PrintOnce.nearest(listOf(bt(a, -50, last = 100), bt(b, -52, last = 200))))
        assertEquals(listOf(a, b), PrintOnce.nearest(listOf(bt(a, -50), bt(b, -50))))
    }

    @Test fun bluetoothInRangeComesBeforeTheNetworkAndBothBeforeOneNotConnected() {
        val net = PrintOnce.Candidate(c, bluetooth = false, connected = true, isDefault = true)
        assertEquals(listOf(b, a, c), PrintOnce.nearest(listOf(net, bt(a, null), bt(b, -90))))
        assertEquals(listOf(b, c, a), PrintOnce.nearest(listOf(bt(a, -40, connected = false), net, bt(b, -90))))
        // None connected yet (Android connects when there is something to print): the default first.
        assertEquals(listOf(b, a), PrintOnce.nearest(listOf(bt(a, null, connected = false), bt(b, null, connected = false, isDefault = true))))
    }

    @Test fun aFreeFaxGoesToTheNearestAndAHeldOneOnlyToItsOwn() {
        assertEquals(b, PrintOnce.printerFor(PrintJob(), listOf(b, a)))
        assertNull(PrintOnce.printerFor(PrintJob(), emptyList()))
        val held = PrintJob(PrintJob.State.WAITING, a, "A", held = true)
        assertEquals(a, PrintOnce.printerFor(held, listOf(b, a)))
        assertNull(PrintOnce.printerFor(held, listOf(b)))
        assertNull(PrintOnce.printerFor(PrintJob(PrintJob.State.PRINTING, a), listOf(a)))
        assertNull(PrintOnce.printerFor(PrintJob(PrintJob.State.PRINTED, a), listOf(a)))
    }

    @Test fun eachPrinterTakesTheOldestFaxThatGoesToIt() {
        val jobs = PrintJobs().received("f1").received("f2").received("f3")
            .claim("f1", a, "A")!!.settle("f1", PrintSent.PART, "DISCONNECTED")
        val roll = listOf("f0", "f1", "f2", "f3")
        assertEquals("f2", PrintOnce.next(b, roll, jobs, listOf(b, a)))
        assertEquals("f1", PrintOnce.next(a, roll, jobs, listOf(b, a)))
        assertEquals("f1", PrintOnce.next(a, roll, jobs, listOf(a)))
        assertNull(PrintOnce.next(b, roll, jobs, emptyList()))
        // One fax, two printers looking: only the nearest gets it.
        val one = PrintJobs().received("f1")
        assertNull(PrintOnce.next(a, listOf("f1"), one, listOf(b, a)))
        assertEquals("f1", PrintOnce.next(b, listOf("f1"), one, listOf(b, a)))
    }

    /** A whole pass as Printer.drain runs it: claim, print, settle, pass over a printer that failed. */
    @Test fun aPassPrintsEachFaxOnceAndFallsBackOnlyWhenNothingWasSent() {
        val roll = listOf("f1", "f2", "f3")
        fun pass(start: PrintJobs, result: (String, String) -> Pair<PrintSent, String?>): Pair<PrintJobs, List<String>> {
            var jobs = start
            val printed = mutableListOf<String>()
            val skip = mutableSetOf<String>()
            while (true) {
                val available = listOf(a, b).filter { it !in skip }
                val pick = roll.firstNotNullOfOrNull { id -> jobs[id]?.let { PrintOnce.printerFor(it, available) }?.let { id to it } } ?: break
                jobs = jobs.claim(pick.first, pick.second, pick.second) ?: break
                val (sent, error) = result(pick.first, pick.second)
                if (sent != PrintSent.NOTHING) printed += "${pick.first}@${pick.second}"
                jobs = jobs.settle(pick.first, sent, error)
                if (error != null) skip += pick.second
            }
            return jobs to printed
        }
        val start = roll.fold(PrintJobs()) { j, id -> j.received(id) }
        // Both work: everything on the nearest, once.
        val (all, onA) = pass(start) { _, _ -> PrintSent.ALL to null }
        assertEquals(listOf("f1@$a", "f2@$a", "f3@$a"), onA)
        assertTrue(all.open.isEmpty())
        // A second pass (a push and a poll both asking) prints nothing more.
        assertEquals(emptyList<String>(), pass(all) { _, _ -> PrintSent.ALL to null }.second)
        // A is out of paper: nothing sent, so all three go to B, once each.
        val (viaB, onB) = pass(start) { _, p -> if (p == a) PrintSent.NOTHING to "NO PAPER OR LID OPEN" else PrintSent.ALL to null }
        assertEquals(listOf("f1@$b", "f2@$b", "f3@$b"), onB)
        assertTrue(viaB.open.isEmpty())
        // A drops in the middle of f1: f1 stays A's; the rest go to B.
        val (cut, mixed) = pass(start) { _, p -> if (p == a) PrintSent.PART to "DISCONNECTED" else PrintSent.ALL to null }
        assertEquals(listOf("f1@$a", "f2@$b", "f3@$b"), mixed)
        assertEquals(setOf("f1"), cut.open)
        assertTrue(cut["f1"]!!.held)
    }

    // The status line

    @Test fun theStatusLineSaysWhereTheFaxStands() {
        val zone = TimeZone.getTimeZone("America/Los_Angeles")
        fun at(day: Int, hour: Int, minute: Int) = Calendar.getInstance(zone).apply { clear(); set(2026, Calendar.DECEMBER, day, hour, minute) }.timeInMillis
        val now = at(19, 16, 0)
        fun line(job: PrintJob?, hours24: Boolean = false) = PrintOnce.line(job, now, zone, hours24)
        assertNull(line(null))
        assertEquals("WAITING FOR PRINTER", line(PrintJob()))
        assertEquals("PRINTING ON M02 PRO", line(PrintJob(PrintJob.State.PRINTING, a, "M02 Pro")))
        assertEquals("PRINTED ON M02 PRO 3:42 PM", line(PrintJob(PrintJob.State.PRINTED, a, "M02 Pro", at = at(19, 15, 42))))
        assertEquals("PRINTED ON M02 PRO 15:42", line(PrintJob(PrintJob.State.PRINTED, a, "M02 Pro", at = at(19, 15, 42)), hours24 = true))
        assertEquals("PRINTED ON M02 PRO DEC 18 9:05 AM", line(PrintJob(PrintJob.State.PRINTED, a, "M02 Pro", at = at(18, 9, 5))))
        assertEquals("NOT PRINTED: NO PAPER OR LID OPEN. WILL RETRY", line(PrintJob(PrintJob.State.WAITING, a, "M02 Pro", reason = "NO PAPER OR LID OPEN")))
        assertEquals("CUT SHORT ON M02 PRO. WILL RETRY", line(PrintJob(PrintJob.State.WAITING, a, "M02 Pro", held = true, reason = "DISCONNECTED")))
        assertEquals("SENT TO STONE 3:42 PM. NOT CONFIRMED", line(PrintJob(PrintJob.State.UNCONFIRMED, a, "Stone", at = at(19, 15, 42))))
        assertEquals("NOT PRINTED: FAX UNREADABLE", line(PrintJob(PrintJob.State.FAILED, reason = "FAX UNREADABLE")))
    }

    @Test fun reasonsAreShort() {
        assertEquals("NO PAPER OR LID OPEN", PrintOnce.reason("out of paper or the lid is open"))
        assertEquals("NO PAPER OR LID OPEN", PrintOnce.reason("the printer is offline (out of paper or the lid is open?)"))
        assertEquals("BLUETOOTH OFF", PrintOnce.reason("Bluetooth is off"))
        assertEquals("BLUETOOTH NOT ALLOWED", PrintOnce.reason("Bluetooth is not allowed"))
        assertEquals("NOT CONNECTED", PrintOnce.reason("could not connect"))
        assertEquals("DISCONNECTED", PrintOnce.reason("lost the printer while sending"))
        assertEquals("NO ANSWER", PrintOnce.reason("the printer did not say it had printed"))
        assertEquals("NOT ON NETWORK", PrintOnce.reason("no printer at 192.168.1.50:9100"))
        assertEquals("PRINTER ERROR", PrintOnce.reason(null))
    }
}
