package com.artifact.facsimile

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File

/** FaxDial against dialTones in tools/fax-line/fax.js: the values tools/fax-line/bake.mjs prints. */
class FaxDialTest {
    @Test
    fun matchesTheSynth() {
        val cases = listOf(
            Triple("+1 415 555 0100", 36000 to 433.3119, floatArrayOf(-0.005029f, -0.118777f, 0.187847f)),
            Triple("(415) 555-0100", 31680 to 394.1415, floatArrayOf(0.000797f, -0.000030f, -0.222954f)),
        )
        for ((number, size, at) in cases) {
            val d = FaxDial.tones(number)
            assertEquals(number, size.first, d.size)
            assertEquals(number, size.second, d.sumOf { it.toDouble() * it }, 0.001)
            intArrayOf(2400, 9000, 21000).forEachIndexed { j, i -> assertEquals(number, at[j], d[i], 0.00001f) }
        }
    }

    @Test
    fun noDigitsNoTones() {
        assertEquals(0, FaxDial.tones("").size)
        assertEquals(0, FaxDial.tones("+ -").size)
    }

    @Test
    fun bakedSoundsAreStereo48k() {
        var d: File? = File(System.getProperty("user.dir") ?: ".").absoluteFile
        var dir: File? = null
        while (d != null && dir == null) {
            File(d, "ios/Facsimile/Sounds").takeIf { it.isDirectory }?.let { dir = it }
            d = d.parentFile
        }
        for (name in listOf("fax-send", "fax-receive", "fax_notify")) {
            val bytes = File(dir!!, "$name.wav").readBytes()
            assertEquals(2770L, WavInfo.durationMs(bytes))
            assertTrue(WavInfo.pcm(bytes)!!.size == 2770 * 48 * 2)
        }
    }
}
