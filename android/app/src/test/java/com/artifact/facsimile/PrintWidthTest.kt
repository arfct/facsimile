package com.artifact.facsimile

import kotlinx.coroutines.runBlocking
import org.json.JSONObject
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File
import java.nio.file.Files
import javax.imageio.ImageIO

/**
 * A fax prints from a drawing at the printer's own width ([PrintWidth]), never the machine's
 * 384-dot picture scaled up when its source was kept.
 *
 * The JVM has no WebView, so the renderer here is a stand-in that returns the fax as the app's
 * renderer drew it: the fixtures in `print-width/` are the renderer's output for the same two
 * transmissions (a standard cover sheet with a heading and message line, with and without a
 * halftone photo) at 384 and 576 dots, written by the iOS PrintWidthTests from the same
 * renderer (server/public/render) in a real WebView.
 */
class PrintWidthTest {
    private fun fixture(name: String): PrintWidth.Picture {
        val image = ImageIO.read(javaClass.getResourceAsStream("/print-width/$name")!!)
        val pixels = IntArray(image.width * image.height)
        image.getRGB(0, 0, image.width, image.height, pixels, 0, image.width)
        return PrintWidth.Picture(pixels, image.width, image.height)
    }

    /** A picture as the renderer's grey bitmap. */
    private fun grey(p: PrintWidth.Picture) =
        Threshold.Bitmap(p.width, p.height, ByteArray(p.pixels.size) { Threshold.grey(p.pixels[it]).toByte() })

    private class Case(val roll: PrintWidth.Picture, val wide: PrintWidth.Picture)

    private val photo by lazy { Case(fixture("photo-384.png"), fixture("photo-576.png")) }
    private val text by lazy { Case(fixture("text-384.png"), fixture("text-576.png")) }

    private val source = FaxSource(JSONObject().put("id", "x").put("html", "<p>hi</p>"), listOf(FaxSource.Photo(byteArrayOf(1, 2, 3), "image/jpeg")))

    /** A store with [id] saved as its 384 picture, its source kept when [keep]. */
    private fun store(case: Case, id: String, keep: Boolean = true): Pair<FaxStore, SavedFax> {
        val store = FaxStore(Files.createTempDirectory("print-width").toFile())
        val fax = store.saveFax(id, byteArrayOf(0), case.roll.width, case.roll.height, "FX-1", null, null, source = if (keep) source else null)
        return store to fax
    }

    private class Counting(val bitmap: Threshold.Bitmap?) : PrintWidth.Render {
        var draws = 0
        var dots = 0
        override suspend fun render(source: FaxSource, dots: Int): Threshold.Bitmap {
            draws++
            this.dots = dots
            return bitmap ?: throw IllegalStateException("broken")
        }
    }

    private fun rows(store: FaxStore, fax: SavedFax, dots: Int, render: PrintWidth.Render, picture: PrintWidth.Picture) =
        runBlocking { PrintWidth.rows(fax, dots, store, render) { picture } }

    /** The GS v 0 rows of an ESC/POS job, read back out of its bytes: rows, width, height. */
    private fun rasterRows(job: ByteArray): Triple<ByteArray, Int, Int>? {
        val out = java.io.ByteArrayOutputStream()
        var width = 0
        var height = 0
        var i = 0
        while (i + 8 <= job.size) {
            val b = { k: Int -> job[i + k].toInt() and 0xFF }
            if (b(0) == 0x1D && b(1) == 0x76 && b(2) == 0x30 && b(3) == 0x00) {
                val rowBytes = b(4) or (b(5) shl 8)
                val lines = b(6) or (b(7) shl 8)
                val end = i + 8 + rowBytes * lines
                if (end > job.size) return null
                out.write(job, i + 8, rowBytes * lines)
                width = rowBytes * 8
                height += lines
                i = end
            } else {
                i++
            }
        }
        return if (height > 0) Triple(out.toByteArray(), width, height) else null
    }

    private fun job(r: PrintWidth.Rows, profile: PrinterProfile, rotate: Boolean = false) =
        RasterJobs.buildJob(r.rows, r.height, profile, storeBands = false, rotate = rotate, cut = true, beep = false, fromDots = r.width)

    // Wider printers

    @Test fun photoFaxPrintsFromA576Drawing() {
        val (store, fax) = store(photo, "photo")
        val render = Counting(grey(photo.wide))
        val r = rows(store, fax, 576, render, photo.roll)
        val native = PrinterRaster.pack(grey(photo.wide))
        assertEquals(1, render.draws)
        assertEquals(576, render.dots)
        assertEquals(576, r.width)
        assertEquals(photo.wide.height, r.height)
        assertArrayEquals(native, r.rows)

        val old = PrintWidth.packed(photo.roll, 384)
        val (scaled, _) = RasterJobs.scale(old.rows, old.height, 576)
        for (profile in listOf(PrinterProfile.NT861, PrinterProfile.TM_M30III, PrinterProfile.ESCPOS80)) {
            val (printed, w, h) = rasterRows(job(r, profile))!!
            assertEquals(576, w)
            assertEquals(photo.wide.height, h)
            assertArrayEquals("$profile", native, printed)
            assertFalse(scaled.contentEquals(printed))
        }
        // Rotated: the native rows turned, not scaled ones.
        val (turned, _, _) = rasterRows(job(r, PrinterProfile.NT861, rotate = true))!!
        assertArrayEquals(RasterJobs.rotate180(native, 72, r.height, 576), turned)
    }

    /** Type, rules, bands and the QR code all come from the 576 drawing. */
    @Test fun textOnlyFaxPrintsFromA576Drawing() {
        val (store, fax) = store(text, "text")
        val r = rows(store, fax, 576, Counting(grey(text.wide)), text.roll)
        val native = PrinterRaster.pack(grey(text.wide))
        assertEquals(576, r.width)
        assertArrayEquals(native, r.rows)
        val nt861 = job(r, PrinterProfile.NT861)
        val (printed, w, _) = rasterRows(nt861)!!
        assertEquals(576, w)
        assertArrayEquals(native, printed)
        // The job is byte for byte the one built from the direct drawing.
        assertArrayEquals(RasterJobs.buildJob(native, text.wide.height, PrinterProfile.NT861, false, false, true, false, 576), nt861)
        val old = PrintWidth.packed(text.roll, 384)
        assertFalse(RasterJobs.scale(old.rows, old.height, 576).first.contentEquals(printed))
    }

    @Test fun aDrawingIsKeptAndUsedAgain() {
        val (store, fax) = store(text, "keep")
        val render = Counting(grey(text.wide))
        val first = rows(store, fax, 576, render, text.roll)
        assertTrue(store.printRowsFile(fax.id, 576).exists())
        val second = rows(store, fax, 576, render, text.roll)
        assertEquals(1, render.draws)
        assertArrayEquals(first.rows, second.rows)
        assertEquals(first.height, second.height)
        assertEquals(576, second.width)
        // Smaller than the raw rows.
        assertTrue(store.printRowsFile(fax.id, 576).length() < first.rows.size)
    }

    @Test fun deletingAFaxDeletesItsSourceAndDrawings() {
        val (store, fax) = store(photo, "gone")
        rows(store, fax, 576, Counting(grey(photo.wide)), photo.roll)
        val kept = store.source(fax.id)!!
        assertEquals(source.transmission.toString(), kept.transmission.toString())
        assertArrayEquals(source.photos[0].data, kept.photos[0].data)
        assertEquals("image/jpeg", kept.photos[0].type)
        assertTrue(store.sourceFolder(fax.id).exists())
        store.remove(fax.id)
        assertFalse(store.sourceFolder(fax.id).exists())
        assertNull(store.source(fax.id))
    }

    // As before

    @Test fun aFaxFromBeforeStillPrintsScaled() {
        val (store, fax) = store(photo, "old", keep = false)
        assertFalse(store.hasSource(fax.id))
        val render = Counting(grey(photo.wide))
        val r = rows(store, fax, 576, render, photo.roll)
        assertEquals(0, render.draws)
        assertEquals(384, r.width)
        val old = PrintWidth.packed(photo.roll, 384)
        assertArrayEquals(old.rows, r.rows)
        // The job is what it was: the 384 rows scaled 1.5 times.
        assertArrayEquals(RasterJobs.buildJob(old.rows, old.height, PrinterProfile.NT861), job(r, PrinterProfile.NT861))
        assertArrayEquals(RasterJobs.scale(old.rows, old.height, 576).first, rasterRows(job(r, PrinterProfile.NT861))!!.first)
    }

    @Test fun aDrawingThatFailsFallsBackToScaling() {
        val (store, fax) = store(text, "fail")
        val r = rows(store, fax, 576, Counting(null), text.roll)
        assertEquals(384, r.width)
        assertArrayEquals(PrintWidth.packed(text.roll, 384).rows, r.rows)
        assertFalse(store.printRowsFile(fax.id, 576).exists())
    }

    @Test fun aDrawingOfTheWrongWidthFallsBackToScaling() {
        val (store, fax) = store(text, "wrong")
        val r = rows(store, fax, 576, Counting(grey(text.roll)), text.roll)
        assertEquals(384, r.width)
        assertFalse(store.printRowsFile(fax.id, 576).exists())
    }

    @Test fun a384PrinterPrintsTheSavedPictureAsBefore() {
        val (store, fax) = store(photo, "narrow")
        val render = Counting(grey(photo.wide))
        val r = rows(store, fax, 384, render, photo.roll)
        assertEquals(0, render.draws)
        assertEquals(384, r.width)
        val pixels = photo.roll
        val before = PrinterRaster.pack(pixels.pixels, pixels.width, pixels.height)
        assertArrayEquals(before, r.rows)
        for (profile in listOf(PrinterProfile.CTP500, PrinterProfile.P1, PrinterProfile.M02)) {
            assertArrayEquals("$profile", RasterJobs.buildJob(before, r.height, profile), job(r, profile))
        }
    }

    @Test fun wideRowsPrintNarrowOnAnEscPosCtp500() {
        val wide = ByteArray(72 * 30) { 0xAA.toByte() }
        val (narrow, h) = RasterJobs.scale(wide, 30, 384, 576)
        assertArrayEquals(
            RasterJobs.buildJob(narrow, h, PrinterProfile.CTP500),
            RasterJobs.buildJob(wide, 30, PrinterProfile.CTP500, fromDots = 576),
        )
    }

    @Test fun printDotsFollowTheDialect() {
        fun p(name: String, profile: PrinterProfile, dialect: PrinterDialect?) =
            SavedPrinter("a", name, PrinterTransport.LE, dialect, profile = profile)
        assertEquals(576, p("NT-861", PrinterProfile.NT861, PrinterDialect.ESCPOS).printDots)
        assertEquals(576, p("NT-861", PrinterProfile.NT861, null).printDots)
        assertEquals(576, p("TM-m30III", PrinterProfile.TM_M30III, PrinterDialect.ESCPOS).printDots)
        assertEquals(512, p("M02S", PrinterProfile.M02S, PrinterDialect.ESCPOS).printDots)
        assertEquals(384, p("Stone Printer", PrinterProfile.CTP500, PrinterDialect.CAT).printDots)
        assertEquals(384, p("M02 Pro", PrinterProfile.M02_PRO, PrinterDialect.CAT).printDots)
    }

    // Kept drawings

    @Test fun keptDrawingsRoundTrip() {
        val raw = ByteArray(72 * 40) { (it % 251).toByte() }
        val back = PrintWidth.inflate(PrintWidth.deflate(raw), 576)
        assertNotNull(back)
        assertArrayEquals(raw, back!!.rows)
        assertEquals(40, back.height)
        assertNull(PrintWidth.inflate(byteArrayOf(1, 2, 3), 576))
        assertNull(PrintWidth.inflate(PrintWidth.deflate(ByteArray(10)), 576))
    }

    @Test fun nearestNeighbourMatchesTheOldScaling() {
        // A 2x2 checker scaled to 4 wide: each dot doubled, as createScaledBitmap without filtering.
        val b = 0xFF000000.toInt()
        val w = 0xFFFFFFFF.toInt()
        val r = PrintWidth.packed(PrintWidth.Picture(intArrayOf(b, w, w, b), 2, 2), 4)
        assertEquals(4, r.height)
        assertEquals(listOf(0xC0, 0xC0, 0x30, 0x30), r.rows.map { it.toInt() and 0xFF })
        assertTrue(File(javaClass.getResource("/print-width/text-576.png")!!.toURI()).exists())
    }
}
