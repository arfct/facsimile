package com.artifact.facsimile

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

/** The fax progress notification's states, same as iOS's LiveActivityTests (live-activities plan). */
class FaxProgressTest {
    private fun job(s: PrintJob.State, reason: String? = null, held: Boolean = false, tries: Int = 0) =
        PrintJob(state = s, printerName = "Kitchen", reason = reason, held = held, tries = tries, at = 1_700_000_000_000)

    @Test fun printJobStates() {
        assertEquals(FaxProgress.State(FaxProgress.Phase.WAITING, "WAITING FOR PRINTER", 1), FaxProgress.state(job(PrintJob.State.WAITING)))
        assertEquals("NOT PRINTED: NO ANSWER. WILL RETRY", FaxProgress.state(job(PrintJob.State.WAITING, "NO ANSWER")).status)
        assertEquals("CUT SHORT ON KITCHEN. WILL RETRY", FaxProgress.state(job(PrintJob.State.WAITING, held = true)).status)
        assertEquals(FaxProgress.State(FaxProgress.Phase.PRINTING, "PRINTING ON KITCHEN", 2), FaxProgress.state(job(PrintJob.State.PRINTING)))
        assertEquals(FaxProgress.State(FaxProgress.Phase.PRINTED, "PRINTED ON KITCHEN", 3), FaxProgress.state(job(PrintJob.State.PRINTED)))
        assertEquals("SENT TO KITCHEN. NOT CONFIRMED", FaxProgress.state(job(PrintJob.State.UNCONFIRMED)).status)
        assertEquals(FaxProgress.State(FaxProgress.Phase.FAILED, "NOT PRINTED: FAX UNREADABLE", 1), FaxProgress.state(job(PrintJob.State.FAILED, "FAX UNREADABLE")))
        assertEquals(FaxProgress.State(FaxProgress.Phase.FAILED, "NOT PRINTED: PRINTER ERROR", 2), FaxProgress.state(job(PrintJob.State.FAILED, tries = 3)))
    }

    @Test fun sendStatesAndLabels() {
        assertEquals(FaxProgress.State(FaxProgress.Phase.DIALING, "TRANSMITTING", 1), FaxProgress.dialing())
        assertEquals(FaxProgress.State(FaxProgress.Phase.SENT, "SENT. REF FX-000025", 2), FaxProgress.sent("FX-000025"))
        assertEquals("SENT", FaxProgress.sent("").status)
        assertEquals("TRANSMITTING FAX", FaxProgress.label(FaxProgress.Kind.SEND, FaxProgress.Phase.DIALING))
        assertEquals("FAX NOT SENT", FaxProgress.label(FaxProgress.Kind.SEND, FaxProgress.Phase.FAILED))
        assertEquals("INCOMING FAX", FaxProgress.label(FaxProgress.Kind.PRINT, FaxProgress.Phase.WAITING))
        assertEquals("PRINTING FAX", FaxProgress.label(FaxProgress.Kind.PRINT, FaxProgress.Phase.PRINTING))
        assertEquals("FAX PRINTED", FaxProgress.label(FaxProgress.Kind.PRINT, FaxProgress.Phase.PRINTED))
        assertEquals("TO MARGOT", FaxProgress.to("Margot"))
        assertEquals("FROM MARGOT", FaxProgress.from("Margot", "+151****0142"))
        assertEquals("FROM +151****0142", FaxProgress.from(" ", "+151****0142"))
        assertEquals("", FaxProgress.from("", null))
    }

    @Test fun shownAndStale() {
        assertNull(FaxProgress.shownFor(FaxProgress.Phase.PRINTING))
        assertEquals(60_000L, FaxProgress.shownFor(FaxProgress.Phase.PRINTED))
        assertEquals(15 * 60_000L, FaxProgress.shownFor(FaxProgress.Phase.FAILED))
        val printing = FaxProgress.State(FaxProgress.Phase.PRINTING, "PRINTING ON KITCHEN", 2)
        assertEquals("NOT HEARD FROM. PRINTING ON KITCHEN", FaxProgress.shownStatus(printing, stale = true))
        assertEquals("PRINTED", FaxProgress.shownStatus(FaxProgress.State(FaxProgress.Phase.PRINTED, "PRINTED", 3), stale = true))
    }

    @Test fun whereTheSheetIs() {
        assertEquals(FaxProgress.Sheet.FROM, FaxProgress.sheet(FaxProgress.Phase.WAITING))
        assertEquals(FaxProgress.Sheet.FROM, FaxProgress.sheet(FaxProgress.Phase.FAILED))
        assertEquals(FaxProgress.Sheet.BETWEEN, FaxProgress.sheet(FaxProgress.Phase.DIALING))
        assertEquals(FaxProgress.Sheet.BETWEEN, FaxProgress.sheet(FaxProgress.Phase.PRINTING))
        assertEquals(FaxProgress.Sheet.BETWEEN, FaxProgress.sheet(FaxProgress.Phase.UNCONFIRMED))
        assertEquals(FaxProgress.Sheet.TO, FaxProgress.sheet(FaxProgress.Phase.SENT))
        assertEquals(FaxProgress.Sheet.TO, FaxProgress.sheet(FaxProgress.Phase.PRINTED))
    }

    @Test fun changes() {
        val waiting = FaxProgress.state(job(PrintJob.State.WAITING))
        val printing = FaxProgress.state(job(PrintJob.State.PRINTING))
        assertEquals(FaxProgress.Change.None, FaxProgress.change(job(PrintJob.State.WAITING), null))
        assertEquals(FaxProgress.Change.Start(printing), FaxProgress.change(job(PrintJob.State.PRINTING), null))
        assertEquals(FaxProgress.Change.Update(printing), FaxProgress.change(job(PrintJob.State.PRINTING), waiting))
        assertEquals(FaxProgress.Change.None, FaxProgress.change(job(PrintJob.State.PRINTING), printing))
        assertEquals(FaxProgress.Change.End(FaxProgress.state(job(PrintJob.State.PRINTED))), FaxProgress.change(job(PrintJob.State.PRINTED), printing))
        assertEquals(FaxProgress.Change.None, FaxProgress.change(job(PrintJob.State.PRINTED), null))
        assertEquals(FaxProgress.Change.EndNow, FaxProgress.change(null, printing))
    }
}
