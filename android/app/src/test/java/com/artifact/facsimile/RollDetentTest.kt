package com.artifact.facsimile

import org.junit.Assert.assertEquals
import org.junit.Test

/** Where the roll comes to rest ([Roll.detent]), with a gap of 28 px: a detent sits 14 above a fax's top, plus the status bar. */
class RollDetentTest {
    private val tops = listOf(0f, 600f, 1400f)

    private fun rest(proposed: Float, tops: List<Float> = this.tops, inset: Float = 0f) =
        Roll.detent(proposed, tops, bottom = 2000f, capture = 200f, tearPx = 28f, insetPx = inset)

    @Test fun nearATopSettlesOnIt() {
        assertEquals(586f, rest(640f))
        assertEquals(586f, rest(450f))
    }

    @Test fun belowTheStatusBar() {
        assertEquals(526f, rest(560f, inset = 60f))
    }

    @Test fun farFromEveryDetentStays() {
        assertEquals(1000f, rest(1000f))
    }

    @Test fun theSlotIsADetent() {
        assertEquals(2000f, rest(1900f))
        assertEquals(2000f, rest(2000f, tops + 1990f))
    }

    @Test fun theFirstFaxStopsAtTheTopOfTheRoll() {
        assertEquals(0f, rest(50f))
    }
}
