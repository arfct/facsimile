package com.artifact.facsimile

import android.content.Context
import android.graphics.BitmapFactory
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import java.io.ByteArrayOutputStream
import java.util.zip.Deflater
import java.util.zip.Inflater

/**
 * The dots a fax prints from on a printer [dots] wide: drawn at that width, never a narrower
 * drawing scaled up, whenever the fax's source was kept. A fax on the roll is drawn at the
 * machine's width (384); a 576-dot printer scaling that 1.5 times doubles every other dot, which
 * spoils dithered photos and coarsens type. The iOS app's `PrintWidth` is the same rule.
 *
 * In order:
 * 1. the printer is as wide as the saved picture: the picture itself;
 * 2. drawn at this width before: that drawing, kept next to the source;
 * 3. the source kept: drawn now by the renderer at [dots], and kept;
 * 4. otherwise (a fax saved before sources were kept, or a drawing that failed): the saved
 *    picture at 384 dots, which the job scales to the printer's width as before.
 */
object PrintWidth {
    /** Packed rows: [width] dots a row, [height] rows. */
    class Rows(val rows: ByteArray, val height: Int, val width: Int) {
        operator fun component1() = rows
        operator fun component2() = height
        operator fun component3() = width
    }

    /** Draws a transmission [dots] wide: [FaxRenderer] in the app, a stand-in in tests. */
    fun interface Render {
        suspend fun render(source: FaxSource, dots: Int): Threshold.Bitmap
    }

    /** A decoded picture: ARGB pixels. */
    class Picture(val pixels: IntArray, val width: Int, val height: Int)

    /** The app's renderer, the one that drew the fax when it came (same WebView, same main thread). */
    fun renderer(context: Context) = Render { source, dots ->
        FaxRenderer.render(context, source.transmission, source.dataUrls, dots).bitmap
    }

    /** The rows to print [fax] on a printer [dots] wide. Throws when its picture cannot be read. */
    suspend fun rows(context: Context, fax: SavedFax, dots: Int, store: FaxStore): Rows =
        rows(fax, dots, store, renderer(context), ::decode)

    /** [decode] reads the saved picture from its path. */
    suspend fun rows(fax: SavedFax, dots: Int, store: FaxStore, render: Render, decode: (String) -> Picture): Rows =
        rows(fax.id, store.imageFile(fax).path, fax.width, dots, store.printRowsFile(fax.id, dots), { store.source(fax.id) }, store, render, decode)

    /**
     * The rows to print a sent fax: drawn again at [dots] from its kept HTML and JPEGs, as a
     * received fax is (docs/plans/2026-12-21-print-and-delete.md, decision 1). Throws when it
     * has not been drawn.
     */
    suspend fun rows(context: Context, fax: SentFax, dots: Int, sent: SentStore, store: FaxStore): Rows =
        rows(fax, dots, sent, store, renderer(context), ::decode)

    suspend fun rows(fax: SentFax, dots: Int, sent: SentStore, store: FaxStore, render: Render, decode: (String) -> Picture): Rows {
        val width = fax.width ?: throw PrinterException("the fax is not drawn yet")
        return rows(fax.id, sent.imageFile(fax).path, width, dots, sent.printRowsFile(fax, dots), { sent.source(fax) }, store, render, decode)
    }

    private suspend fun rows(
        id: String, png: String, width: Int, dots: Int, cache: java.io.File, readSource: () -> FaxSource?,
        store: FaxStore, render: Render, decode: (String) -> Picture,
    ): Rows {
        if (dots == width) return withContext(Dispatchers.Default) { packed(decode(png), dots) }
        withContext(Dispatchers.IO) { runCatching { inflate(cache.readBytes(), dots) }.getOrNull() }?.let { return it }
        val source = withContext(Dispatchers.IO) { readSource() }
        if (source != null) {
            try {
                val bitmap = render.render(source, dots)
                if (bitmap.width == dots && bitmap.height > 0) {
                    val rows = withContext(Dispatchers.Default) { Rows(PrinterRaster.pack(bitmap), bitmap.height, dots) }
                    withContext(Dispatchers.IO) { runCatching { store.writeWhole(cache, deflate(rows.rows)) } }
                    logInfo(Tag.PRINTER, "Drew $id $dots dots wide to print, ${rows.height} rows")
                    return rows
                }
                logError(Tag.PRINTER, "Drawing $id for $dots dots came out ${bitmap.width} wide; scaling")
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                logError(Tag.PRINTER, "Could not draw $id $dots dots wide: ${e.message}; scaling")
            }
        }
        return withContext(Dispatchers.Default) { packed(decode(png), PrinterRaster.WIDTH) }
    }

    private fun decode(path: String): Picture {
        val bitmap = BitmapFactory.decodeFile(path) ?: throw PrinterException("the fax's picture is missing")
        val pixels = IntArray(bitmap.width * bitmap.height)
        bitmap.getPixels(pixels, 0, bitmap.width, 0, 0, bitmap.width, bitmap.height)
        return Picture(pixels, bitmap.width, bitmap.height)
    }

    /**
     * [picture] as rows [dots] wide: as it is when that wide, else scaled nearest neighbour, as
     * `Bitmap.createScaledBitmap` without filtering did before.
     */
    fun packed(picture: Picture, dots: Int): Rows {
        if (picture.width == dots) return Rows(PrinterRaster.pack(picture.pixels, picture.width, picture.height, dots = dots), picture.height, dots)
        val h = maxOf(1, picture.height * dots / picture.width)
        val out = IntArray(dots * h)
        for (y in 0 until h) {
            val sy = minOf(picture.height - 1, y * picture.height / h)
            for (x in 0 until dots) out[y * dots + x] = picture.pixels[sy * picture.width + x * picture.width / dots]
        }
        return Rows(PrinterRaster.pack(out, dots, h, dots = dots), h, dots)
    }

    // Kept drawings: the packed rows, deflated. The width is in the file name; the height is what the rows come to.

    fun deflate(rows: ByteArray): ByteArray {
        val d = Deflater(Deflater.BEST_COMPRESSION)
        d.setInput(rows)
        d.finish()
        val out = ByteArrayOutputStream()
        val buf = ByteArray(8192)
        while (!d.finished()) out.write(buf, 0, d.deflate(buf))
        d.end()
        return out.toByteArray()
    }

    fun inflate(data: ByteArray, width: Int): Rows? {
        val i = Inflater()
        i.setInput(data)
        val out = ByteArrayOutputStream()
        val buf = ByteArray(8192)
        try {
            while (!i.finished()) {
                val n = i.inflate(buf)
                if (n == 0 && (i.needsInput() || i.needsDictionary())) break
                out.write(buf, 0, n)
            }
            if (!i.finished()) return null
        } catch (e: java.util.zip.DataFormatException) {
            return null
        } finally {
            i.end()
        }
        val raw = out.toByteArray()
        val rowBytes = (width + 7) / 8
        if (rowBytes == 0 || raw.isEmpty() || raw.size % rowBytes != 0) return null
        return Rows(raw, raw.size / rowBytes, width)
    }
}
