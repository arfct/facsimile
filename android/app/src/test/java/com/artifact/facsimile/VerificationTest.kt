package com.artifact.facsimile

import java.net.ConnectException
import java.net.UnknownHostException
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertSame
import org.junit.Assert.assertTrue
import org.junit.Test

/** Claiming with a code, typed addresses and the widget's teeth. 555 numbers and example.com only. */
class AddressTest {
    @Test fun numbersAsBefore() {
        assertEquals("+15105550142", PhoneNumber.address("+1 510 555 0142", null))
        assertEquals("+15105550142", PhoneNumber.address("(510) 555-0142", "1"))
        assertNull(PhoneNumber.address("555 0142", null))
    }

    @Test fun anAddressIsLowerCased() {
        assertEquals("pat@example.com", PhoneNumber.address("  Pat@Example.COM ", "1"))
        assertEquals("a.b+fax@mail.example.com", PhoneNumber.address("A.B+fax@mail.example.com", null))
        assertTrue(PhoneNumber.isEmail("pat@example.com"))
        assertFalse(PhoneNumber.isEmail("+15105550142"))
    }

    @Test fun notAnAddress() {
        assertNull(PhoneNumber.address("pat@", null))
        assertNull(PhoneNumber.address("@example.com", null))
        assertNull(PhoneNumber.address("pat@example", null))
        assertNull(PhoneNumber.address("pat smith@example.com", null))
        assertNull(PhoneNumber.address("pat@-example.com", null))
    }

    @Test fun anAddressIsShownAsIs() {
        assertEquals("pat@example.com", PhoneNumber.display("pat@example.com"))
    }
}

class ClaimTest {
    @Test fun serverAnswers() {
        assertSame(ClaimFailure.CodeRejected, ClaimFailure.from(ApiError(403, "code-rejected")))
        assertSame(ClaimFailure.CodeRejected, ClaimFailure.from(ApiError(400, "bad-code")))
        assertSame(ClaimFailure.BadNumber, ClaimFailure.from(ApiError(400, "bad-number")))
        assertSame(ClaimFailure.PhoneDisabled, ClaimFailure.from(ApiError(403, "phone-disabled")))
        assertSame(ClaimFailure.UnsupportedDestination, ClaimFailure.from(ApiError(400, "unsupported-destination")))
        assertSame(ClaimFailure.TooManyTries, ClaimFailure.from(ApiError(429, "too-many-requests")))
        assertSame(ClaimFailure.Unavailable, ClaimFailure.from(ApiError(503, "verification-unavailable")))
        assertSame(ClaimFailure.Offline, ClaimFailure.from(UnknownHostException("x")))
        assertSame(ClaimFailure.Offline, ClaimFailure.from(ConnectException("x")))
        assertEquals("NOT REGISTERED. VERIFICATION-REQUIRED", ClaimFailure.from(ApiError(401, "verification-required")).message)
    }

    @Test fun messagesAsOnIos() {
        assertEquals("WRONG OR EXPIRED CODE. CHECK THE TEXT, OR SEND AGAIN.", ClaimFailure.CodeRejected.message)
        assertEquals("TOO MANY CODES ASKED FOR THIS FAX NO. TRY AGAIN IN AN HOUR.", ClaimFailure.TooManyTries.message)
        assertEquals("CODES CANNOT BE SENT NOW. TRY AGAIN LATER.", ClaimFailure.Unavailable.message)
        assertEquals("CODES CANNOT BE TEXTED TO THAT FAX NO. WRITE AN EMAIL ADDRESS.", ClaimFailure.UnsupportedDestination.message)
        assertEquals("NO CONNECTION. TRY AGAIN WHEN THERE IS ONE.", ClaimFailure.Offline.message)
        assertEquals("NOT A FAX NO. WRITE IT WITH ITS COUNTRY CODE, E.G. +1 510 555 0142.", ClaimFailure.BadNumber.message)
    }

    @Test fun codeField() {
        assertEquals("123456", CodeEntry.clean("12 34-56 7"))
        assertTrue(CodeEntry.isComplete("000000"))
        assertFalse(CodeEntry.isComplete("00000"))
        assertEquals("SIX DIGITS, SENT BY TEXT MESSAGE TO +1 510 555 0142.", CodeEntry.sentNote("+15105550142"))
        assertEquals("SIX DIGITS, SENT TO PAT@EXAMPLE.COM.", CodeEntry.sentNote("pat@example.com"))
    }

    @Test fun sendAgainWaitsThirtySeconds() {
        val clock = ResendClock(sentAt = 1_000)
        assertEquals("SEND AGAIN IN 30", clock.label(1_000))
        assertEquals("SEND AGAIN IN 27", clock.label(4_000))
        assertFalse(clock.canResend(30_999))
        assertEquals("SEND AGAIN IN 1", clock.label(30_999))
        assertTrue(clock.canResend(31_000))
        assertEquals("SEND AGAIN", clock.label(31_000))
        assertTrue(ResendClock().canResend(0))
    }

    @Test fun unverifiedSend() {
        val r = Recipient("PEER", "+15105550199")
        assertEquals(
            "NOT SENT. THIS MACHINE'S FAX NO. IS NOT VERIFIED. CLAIM IT AGAIN WITH A CODE TO SEND.",
            sendFailure(ApiError(403, "unverified"), r),
        )
    }

    @Test fun debugCodeOnlyOnAnEmulator() {
        assertEquals("000000", DebugHooks.code(null, emulator = true))
        assertNull(DebugHooks.code(null, emulator = false))
        assertEquals("123456", DebugHooks.code("123456", emulator = false))
    }
}

class WidgetTeethTest {
    // The emulator's 2 x 2 widget: 471 x 535 px at 2.625, 37 px inset, 21 px head:
    // 397 px inside, so a source that wide is one pixel a row.
    @Test fun longSheetRunsOffWithoutTeeth() {
        val fit = WidgetFit.of(471, 535, 397, 956, inset = 37, head = 21)
        assertFalse(fit.fits)
        assertEquals(535 - 37, fit.pieceHeight)
        assertEquals(535 - 37 - 21, fit.sourceRows)
    }

    @Test fun teethExactlyWhenTheWholeSheetFits() {
        // Inside is 535 - 74 = 461 px; the sheet is its rows plus a 21 px head above and below.
        val fits = WidgetFit.of(471, 535, 397, 461 - 42, inset = 37, head = 21)
        assertTrue(fits.fits)
        assertEquals(461, fits.pieceHeight)
        assertEquals(461 - 42, fits.sourceRows)
        val over = WidgetFit.of(471, 535, 397, 461 - 41, inset = 37, head = 21)
        assertFalse(over.fits)
        assertEquals(535 - 37, over.pieceHeight)
    }
}
