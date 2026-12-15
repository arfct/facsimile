package com.artifact.facsimile

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class FinishCutShortTest {
    /** Enough zeros to fill out the largest GS ( L, whose p is 16 bits; all of them NUL. */
    @Test fun fillsTheLargestStoredBand() {
        assertEquals(0xFFFF, RasterJobs.FINISH_CUT_SHORT.size)
        assertTrue(RasterJobs.FINISH_CUT_SHORT.all { it == 0.toByte() })
        assertTrue(10 + RasterJobs.bandRows(72) * 72 <= RasterJobs.FINISH_CUT_SHORT.size)
    }
}
