package com.artifact.facsimile

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class FinishCutShortTest {
    /** Enough zeros to fill out the largest GS 8 L block and the largest GS ( L band; all of them NUL. */
    @Test fun fillsTheLargestStoredBand() {
        assertEquals(147_466, RasterJobs.FINISH_CUT_SHORT.size)
        assertEquals(10 + RasterJobs.EPSON_STORED_ROWS * 72, RasterJobs.LARGEST_STORED_BLOCK)
        assertTrue(RasterJobs.LARGEST_STORED_BLOCK <= RasterJobs.FINISH_CUT_SHORT.size)
        assertTrue(0xFFFF <= RasterJobs.FINISH_CUT_SHORT.size)
        assertTrue(RasterJobs.FINISH_CUT_SHORT.all { it == 0.toByte() })
        assertTrue(10 + RasterJobs.bandRows(72) * 72 <= RasterJobs.FINISH_CUT_SHORT.size)
    }
}
