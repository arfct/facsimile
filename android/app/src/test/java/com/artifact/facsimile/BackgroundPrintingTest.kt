package com.artifact.facsimile

import com.artifact.facsimile.BackgroundPrinting.Association
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** The decisions behind printing with the app closed (issue #42). */
class BackgroundPrintingTest {
    private val stone = "DC:0D:30:AA:01:02"

    @Test fun addressesCompareWithoutCase() {
        assertTrue(BackgroundPrinting.sameAddress(stone, "dc:0d:30:aa:01:02"))
        assertTrue(BackgroundPrinting.sameAddress(" $stone ", stone))
        assertFalse(BackgroundPrinting.sameAddress(stone, "DC:0D:30:AA:01:03"))
        assertFalse(BackgroundPrinting.sameAddress(null, null))
        assertFalse(BackgroundPrinting.sameAddress("", ""))
        assertFalse(BackgroundPrinting.sameAddress(stone, null))
    }

    @Test fun theSavedPrintersAssociationIsFoundByAddress() {
        val list = listOf(Association(3, "aa:bb:cc:dd:ee:ff"), Association(7, stone.lowercase()), Association(9, null))
        assertEquals(7, BackgroundPrinting.associationFor(stone, list)?.id)
        assertNull(BackgroundPrinting.associationFor("11:22:33:44:55:66", list))
        assertNull(BackgroundPrinting.associationFor(null, list))
        // Before Android 13 there are no ids: the address alone.
        assertEquals(-1, BackgroundPrinting.associationFor(stone, listOf(Association(-1, stone)))?.id)
    }

    @Test fun associationsLeftFromAnotherPrinterAreStale() {
        val list = listOf(Association(3, "aa:bb:cc:dd:ee:ff"), Association(7, stone.lowercase()))
        assertEquals(listOf(3), BackgroundPrinting.stale(stone, list).map { it.id })
        assertEquals(listOf(3, 7), BackgroundPrinting.stale(null, list).map { it.id })
        assertTrue(BackgroundPrinting.stale(stone, emptyList()).isEmpty())
    }

    @Test fun aPollWakesThePrinterOnlyForWhatItBrought() {
        assertTrue(BackgroundPrinting.shouldPrintAfterPoll(received = 1, hasPrinter = true, waiting = 1))
        assertTrue(BackgroundPrinting.shouldPrintAfterPoll(received = 2, hasPrinter = true, waiting = 3))
        // Nothing new: the old ones wait for the printer to appear.
        assertFalse(BackgroundPrinting.shouldPrintAfterPoll(received = 0, hasPrinter = true, waiting = 3))
        assertFalse(BackgroundPrinting.shouldPrintAfterPoll(received = 1, hasPrinter = false, waiting = 0))
        assertFalse(BackgroundPrinting.shouldPrintAfterPoll(received = 1, hasPrinter = true, waiting = 0))
    }

    @Test fun theSavedPrinterAppearingPrintsWhatWaits() {
        assertTrue(BackgroundPrinting.shouldPrintOnAppear(stone.lowercase(), stone, waiting = 2))
        assertFalse(BackgroundPrinting.shouldPrintOnAppear(stone, stone, waiting = 0))
        assertFalse(BackgroundPrinting.shouldPrintOnAppear("aa:bb:cc:dd:ee:ff", stone, waiting = 2))
        assertFalse(BackgroundPrinting.shouldPrintOnAppear(stone, null, waiting = 2))
        assertFalse(BackgroundPrinting.shouldPrintOnAppear(null, stone, waiting = 2))
    }

    @Test fun theSavedPrinterAppearingWakesToPollFirstWithNothingWaiting() {
        assertTrue(BackgroundPrinting.shouldPrintOnAppear(stone, stone, waiting = 0, pollFirst = true))
        assertTrue(BackgroundPrinting.shouldPrintOnAppear(stone, stone, waiting = 2, pollFirst = true))
        // Polling first does not wake the app for a printer that is not added.
        assertFalse(BackgroundPrinting.shouldPrintOnAppear("aa:bb:cc:dd:ee:ff", stone, waiting = 0, pollFirst = true))
        assertFalse(BackgroundPrinting.shouldPrintOnAppear(stone, null, waiting = 0, pollFirst = true))
    }

    @Test fun aPrinterConnectingPollsFirstOnlyOutsideTheLongPoll() {
        assertTrue(BackgroundPrinting.shouldPollBeforePrint(claimed = true, longPolling = false))
        // In the foreground the long poll brings each fax as it comes.
        assertFalse(BackgroundPrinting.shouldPollBeforePrint(claimed = true, longPolling = true))
        assertFalse(BackgroundPrinting.shouldPollBeforePrint(claimed = false, longPolling = false))
        assertFalse(BackgroundPrinting.shouldPollBeforePrint(claimed = false, longPolling = true))
    }

    @Test fun onlyAFaxPushIsTaken() {
        assertTrue(BackgroundPrinting.isFaxPush(mapOf("kind" to "fax")))
        assertFalse(BackgroundPrinting.isFaxPush(mapOf("kind" to "other")))
        assertFalse(BackgroundPrinting.isFaxPush(emptyMap()))
    }

    @Test fun theNotificationIsPostedOnlyForFaxesWithTheAppClosed() {
        assertTrue(BackgroundPrinting.shouldNotify(received = 1, foreground = false))
        assertFalse(BackgroundPrinting.shouldNotify(received = 1, foreground = true))
        assertFalse(BackgroundPrinting.shouldNotify(received = 0, foreground = false))
    }

    @Test fun theNotificationNamesTheNewestSenderOrCounts() {
        val margot = Party("Margot", "+15550100", "7K3M9QXA2F")
        assertEquals("FROM ~7K3M9QXA2F", BackgroundPrinting.notificationBody(listOf(margot)))
        assertEquals("FROM MARGOT", BackgroundPrinting.notificationBody(listOf(Party("Margot", "+15550100"))))
        assertEquals("FROM +15550100", BackgroundPrinting.notificationBody(listOf(Party(null, "+15550100"))))
        assertEquals("1 FAX", BackgroundPrinting.notificationBody(listOf(null)))
        assertEquals("3 FAXES", BackgroundPrinting.notificationBody(listOf(null, margot, margot)))
        assertNull(BackgroundPrinting.notificationBody(emptyList()))
    }

    @Test fun theNotificationNamesOnlyUnprintedFaxes() {
        assertEquals(listOf("b"), BackgroundPrinting.unprinted(listOf("a", "b"), setOf("b", "z"), hasPrinter = true))
        assertEquals(emptyList<String>(), BackgroundPrinting.unprinted(listOf("a", "b"), emptySet(), hasPrinter = true))
        // No printer on: nothing printed, all are named.
        assertEquals(listOf("a", "b"), BackgroundPrinting.unprinted(listOf("a", "b"), emptySet(), hasPrinter = false))
    }

    @Test fun theNotificationGoesWhenEveryFaxItNamedPrinted() {
        assertTrue(BackgroundPrinting.stillUnprinted(setOf("a", "b"), setOf("b"), hasPrinter = true))
        assertFalse(BackgroundPrinting.stillUnprinted(setOf("a", "b"), setOf("z"), hasPrinter = true))
        assertFalse(BackgroundPrinting.stillUnprinted(setOf("a"), emptySet(), hasPrinter = true))
        assertTrue(BackgroundPrinting.stillUnprinted(setOf("a"), emptySet(), hasPrinter = false))
        assertFalse(BackgroundPrinting.stillUnprinted(emptySet(), setOf("a"), hasPrinter = true))
    }

    @Test fun thePrinterPageLabel() {
        assertEquals("ON", BackgroundPrinting.label(supported = true, associated = true))
        assertEquals("OFF", BackgroundPrinting.label(supported = true, associated = false))
        assertEquals("NOT ON THIS PHONE", BackgroundPrinting.label(supported = false, associated = false))
    }

    @Test fun theGateLetsOneAppearanceThroughAMinute() {
        val gate = AppearGate(60_000)
        assertTrue(gate.admit(1_000))
        assertFalse(gate.admit(1_500))
        assertFalse(gate.admit(60_999))
        assertTrue(gate.admit(61_000))
        assertFalse(gate.admit(100_000))
        // A clock that went backwards (a reboot) does not lock it.
        assertTrue(gate.admit(5))
    }

    @Test
    fun turningNotificationsOnAsksThenOpensSettings() {
        assertEquals(BackgroundPrinting.Step.NONE, BackgroundPrinting.turningOn(on = true, allowed = true, canAsk = false))
        assertEquals(BackgroundPrinting.Step.ASK, BackgroundPrinting.turningOn(on = true, allowed = false, canAsk = true))
        assertEquals(BackgroundPrinting.Step.OPEN_SETTINGS, BackgroundPrinting.turningOn(on = true, allowed = false, canAsk = false))
        assertEquals(BackgroundPrinting.Step.NONE, BackgroundPrinting.turningOn(on = false, allowed = false, canAsk = true))
    }
}
