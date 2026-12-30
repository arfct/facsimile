package com.artifact.facsimile

import java.io.ByteArrayOutputStream
import java.io.DataOutputStream
import java.util.zip.CRC32
import java.util.zip.Deflater
import java.util.zip.DeflaterOutputStream

/**
 * Makes a capture pure black and white, and writes it as an 8-bit greyscale
 * PNG holding only 0 and 255, as iOS does (ios/Facsimile/Threshold.swift).
 * The renderer's stylesheets already draw in black and white; this catches
 * the grey a capture adds at the edges of text.
 */
object Threshold {
    class Bitmap(val width: Int, val height: Int, val pixels: ByteArray) {
        init {
            require(pixels.size == width * height) { "pixels must be width * height" }
        }

        fun grey(x: Int, y: Int): Int = pixels[y * width + x].toInt() and 0xFF
    }

    /** Luma of an ARGB pixel on white (alpha is composited over white). */
    fun grey(argb: Int): Int {
        val a = argb ushr 24 and 0xFF
        val r = argb shr 16 and 0xFF
        val g = argb shr 8 and 0xFF
        val b = argb and 0xFF
        val y = (2126 * r + 7152 * g + 722 * b) / 10000
        return (y * a + 255 * (255 - a)) / 255
    }

    /** Each pixel at or above [cutoff] becomes white, the rest black. */
    fun apply(pixels: ByteArray, cutoff: Int = 128) {
        for (i in pixels.indices) {
            pixels[i] = if ((pixels[i].toInt() and 0xFF) >= cutoff) 255.toByte() else 0
        }
    }

    /** Thresholds ARGB pixels, one per dot, into a [Bitmap]. */
    fun bitmap(argb: IntArray, width: Int, height: Int, cutoff: Int = 128): Bitmap {
        require(argb.size == width * height)
        val out = ByteArray(width * height)
        for (i in argb.indices) out[i] = grey(argb[i]).toByte()
        apply(out, cutoff)
        return Bitmap(width, height, out)
    }

    /** An 8-bit greyscale, non-interlaced PNG of [bitmap]. */
    fun png(bitmap: Bitmap): ByteArray {
        val raw = ByteArrayOutputStream(bitmap.height * (bitmap.width + 1))
        for (y in 0 until bitmap.height) {
            raw.write(0) // filter: none
            raw.write(bitmap.pixels, y * bitmap.width, bitmap.width)
        }
        val compressed = ByteArrayOutputStream()
        DeflaterOutputStream(compressed, Deflater(Deflater.BEST_COMPRESSION)).use { it.write(raw.toByteArray()) }

        val out = ByteArrayOutputStream()
        out.write(PNG_SIGNATURE)
        val ihdr = ByteArrayOutputStream()
        DataOutputStream(ihdr).apply {
            writeInt(bitmap.width)
            writeInt(bitmap.height)
            writeByte(8) // bit depth
            writeByte(0) // colour type: greyscale
            writeByte(0) // compression
            writeByte(0) // filter
            writeByte(0) // interlace
        }
        chunk(out, "IHDR", ihdr.toByteArray())
        chunk(out, "IDAT", compressed.toByteArray())
        chunk(out, "IEND", ByteArray(0))
        return out.toByteArray()
    }

    val PNG_SIGNATURE = byteArrayOf(0x89.toByte(), 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A)

    fun chunk(out: ByteArrayOutputStream, type: String, data: ByteArray) {
        val d = DataOutputStream(out)
        d.writeInt(data.size)
        val typeBytes = type.toByteArray(Charsets.US_ASCII)
        d.write(typeBytes)
        d.write(data)
        val crc = CRC32()
        crc.update(typeBytes)
        crc.update(data)
        d.writeInt(crc.value.toInt())
    }
}
