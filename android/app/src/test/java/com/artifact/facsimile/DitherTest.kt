package com.artifact.facsimile

import org.junit.Assert.assertTrue
import org.junit.Test

class DitherTest {
    private fun flat(grey: Int, n: Int) = IntArray(n) { (0xFF shl 24) or (grey shl 16) or (grey shl 8) or grey }

    @Test
    fun whiteStaysWhiteAndBlackStaysBlack() {
        assertTrue(Dither.atkinson(flat(255, 256), 16, 16).all { it == 255.toByte() })
        assertTrue(Dither.atkinson(flat(0, 256), 16, 16).all { it == 0.toByte() })
    }

    /** Atkinson drops a quarter of the error, so mid-grey comes out near half black but not exactly. */
    @Test
    fun midGreyIsAboutHalfBlack() {
        val out = Dither.atkinson(flat(128, 64 * 64), 64, 64)
        assertTrue(out.all { it == 0.toByte() || it == 255.toByte() })
        val black = out.count { it == 0.toByte() }.toDouble() / out.size
        assertTrue("black $black", black > 0.3 && black < 0.7)
    }
}
