package com.artifact.facsimile

import org.junit.After
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assume.assumeTrue
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import org.json.JSONObject
import java.awt.image.BufferedImage
import java.io.File
import java.util.Random
import javax.imageio.ImageIO
import kotlinx.coroutines.runBlocking

/** The marks on a fax (docs/plans/2026-12-30-draw-and-stickers.md): the model, the layer drawn from it, and how it is sent. */
class MarksTest {
    @get:Rule val tmp = TemporaryFolder()

    private val fake = FakeFaxServer()
    @Before fun use() = BundledManifest.use()
    @After fun stop() {
        fake.server.stop(0)
        RendererPackage.use(null)
    }

    /** Black over white: four dots by two, its top right dot clear. */
    private val art = StickerArt(4, 2, byteArrayOf(1, 1, 1, 0, 2, 2, 2, 2))
    private val flag = Sticker("flag", "FLAG", 0.25f, art)

    private fun stroke(vararg p: Float) = Stroke(p)

    private fun MarksBoard.stroke(vararg p: Float) {
        begin()
        for (i in p.indices step 2) pen(p[i], p[i + 1])
        showPen()
        commit()
    }

    // MARK: The model

    @Test fun emptyUntilMarked() {
        val board = MarksBoard()
        assertTrue(board.marks.isEmpty)
        assertEquals(0f, board.bottom)
        assertFalse(board.canUndo)
        board.stroke(0.1f, 0.2f, 0.5f, 0.4f)
        assertFalse(board.marks.isEmpty)
        assertEquals(0.4f + Nib.THIN.reach, board.bottom, 1e-6f)
        assertNull(board.live)
    }

    @Test fun aLineOffThePaperIsNoMark() {
        val board = MarksBoard()
        board.stroke(-0.2f, 0.1f, -0.1f, 0.3f)
        board.stroke(0.5f, -0.3f, 0.6f, -0.1f)
        board.stroke(0.5f, 20.5f, 0.6f, 21f)
        assertTrue(board.marks.isEmpty)
        assertFalse(board.canUndo)
    }

    @Test fun theLineUnderThePenLengthensTheSheet() {
        val board = MarksBoard()
        board.begin()
        board.pen(0.5f, 1.5f)
        board.showPen()
        assertTrue(board.bottom > 1.5f)
        assertTrue(board.marks.isEmpty)
        board.cancel()
        assertEquals(0f, board.bottom)
        assertTrue(board.marks.isEmpty)
    }

    @Test fun nothingIsLongerThanTwentyWidths() {
        val board = MarksBoard()
        board.stroke(0.5f, 19.9f, 0.5f, 25f)
        assertEquals(Marks.MAX_LENGTH, board.bottom)
        board.place(flag, 400f)
        assertTrue(board.marks.stickers.single().bottom <= Marks.MAX_LENGTH)
    }

    @Test fun theEraserTakesTheStrokesItTouchesAndNoSticker() {
        val board = MarksBoard()
        board.stroke(0.1f, 0.1f, 0.9f, 0.1f)
        board.stroke(0.1f, 0.3f, 0.9f, 0.3f)
        board.place(flag, 0.1f)
        board.begin()
        // Crosses the first between two samples, and stops short of the second.
        board.erase(0.5f, 0.0f, 0.5f, 0.25f)
        board.commit()
        assertEquals(0.3f, board.marks.strokes.single().y(0))
        assertEquals(1, board.marks.stickers.size)
        board.begin()
        board.erase(0.5f, 0.3f + ERASER_REACH, 0.5f, 0.3f + ERASER_REACH)
        board.commit()
        assertTrue(board.marks.strokes.isEmpty())
    }

    @Test fun anEraserThatTouchesNothingIsNoStep() {
        val board = MarksBoard()
        board.begin()
        board.erase(0.5f, 0.5f, 0.6f, 0.5f)
        board.commit()
        assertFalse(board.canUndo)
    }

    @Test fun undoTakesBackTheLastChange() {
        val board = MarksBoard()
        board.stroke(0.1f, 0.1f, 0.9f, 0.1f)
        board.stroke(0.1f, 0.11f, 0.9f, 0.11f)
        board.place(flag, 0.5f)
        val key = board.marks.stickers.single().key
        board.begin()
        board.change(key) { it.moved(0.1f, 0.2f) }
        board.change(key) { it.moved(0.1f, 0.2f) }
        board.commit()
        assertEquals(0.7f, board.marks.stickers.single().x, 1e-5f)
        board.begin()
        board.erase(0.5f, 0f, 0.5f, 0.2f)
        board.commit()
        assertEquals(0, board.marks.strokes.size)

        board.undo()
        assertEquals("both strokes in one step", 2, board.marks.strokes.size)
        board.undo()
        assertEquals("the whole move in one step", 0.5f, board.marks.stickers.single().x, 1e-5f)
        assertEquals(key, board.selected)
        board.undo()
        assertTrue(board.marks.stickers.isEmpty())
        assertNull("the sticker selected is gone", board.selected)
        board.undo()
        board.undo()
        assertTrue(board.marks.isEmpty)
        assertFalse(board.canUndo)
        board.undo()
    }

    @Test fun removeCanBeUndone() {
        val board = MarksBoard()
        board.place(flag, 0.5f)
        val key = board.selected!!
        board.remove(key)
        assertTrue(board.marks.isEmpty)
        assertNull(board.selected)
        board.undo()
        assertEquals(key, board.marks.stickers.single().key)
    }

    @Test fun aStickerGoesOnWholeAndBesideTheLast() {
        val board = MarksBoard()
        board.place(flag, 0f)
        board.place(flag, 0f)
        val (a, b) = board.marks.stickers
        assertEquals(0f, a.top, 1e-6f)
        assertEquals(0.25f, a.width)
        assertEquals("twice as wide as tall", 0.125f, a.height)
        assertTrue(b.x > a.x && b.y > a.y)
        assertEquals(b.key, board.selected)
    }

    @Test fun theStickerTouchedLastIsOnTop() {
        val board = MarksBoard()
        board.place(flag, 0.5f)
        board.place(flag, 0.5f)
        val (a, b) = board.marks.stickers
        assertEquals(b.key, board.marks.stickerAt(0.52f, 0.52f)!!.key)
        board.raise(a.key)
        assertEquals(a.key, board.marks.stickerAt(0.52f, 0.52f)!!.key)
        assertNull(board.marks.stickerAt(0.1f, 0.1f))
    }

    @Test fun aStickerTurnsAndGrowsAboutTheFingers() {
        val s = PlacedSticker(1, flag, 0.5f, 0.5f, 0.2f)
        val turned = s.moved(0f, 0f, scale = 2f, turned = 90f, cx = 0.4f, cy = 0.5f)
        assertEquals(0.4f, turned.x, 1e-5f)
        assertEquals(0.7f, turned.y, 1e-5f)
        assertEquals(0.4f, turned.width, 1e-5f)
        assertEquals(90f, turned.turn)
        // On its side it reaches as far down as it was wide.
        assertEquals(0.2f, turned.reachY, 1e-5f)
        assertTrue(turned.contains(0.4f, 0.89f))
        assertFalse(turned.contains(0.59f, 0.7f))
        assertEquals(PlacedSticker.MIN_WIDTH, s.moved(0f, 0f, scale = 0.01f).width)
        assertEquals(PlacedSticker.MAX_WIDTH, s.moved(0f, 0f, scale = 100f).width)
        // Its middle stays on the paper, so it can be taken hold of again.
        assertEquals(1f, s.moved(5f, -5f).x)
        assertEquals(0f, s.moved(5f, -5f).y)
    }

    // MARK: The layer

    @Test fun noMarksNoLayer() = assertNull(MarksLayer.of(Marks()))

    private fun decode(png: ByteArray): BufferedImage = ImageIO.read(png.inputStream())

    @Test fun theLayerIsBlackOnAClearGround() {
        val marks = Marks(listOf(stroke(0.25f, 0.1f, 0.75f, 0.1f)))
        val layer = MarksLayer.of(marks)!!
        val image = decode(layer.png())
        assertEquals(1152, image.width)
        // Just under the line: 0.1 x 1152 and half the pen's 6 pixels, to a multiple of 6.
        assertEquals(120, image.height)
        assertEquals(layer.height, image.height)
        assertEquals(0xFF000000.toInt(), image.getRGB(576, 115))
        assertEquals(0, image.getRGB(576, 60) ushr 24)
        assertEquals(0, image.getRGB(200, 115) ushr 24)
        assertEquals("six pixels thick", 6, (0 until image.height).count { image.getRGB(576, it) ushr 24 != 0 })
        for (y in 0 until image.height) for (x in 0 until image.width) {
            val p = image.getRGB(x, y)
            assertTrue("$x,$y", p ushr 24 == 0 || p == 0xFF000000.toInt())
        }
    }

    @Test fun aTapIsOneUnit() {
        val layer = MarksLayer.of(Marks(listOf(stroke(0.5f, 0.5f))))!!
        val ink = layer.pixels.count { it == StickerArt.BLACK }
        assertEquals(36, ink)
        for ((dots, thick) in listOf(384 to 2, 576 to 3)) for (i in 0 until 24) {
            val at = 0.5f + i / 4f / 1152
            assertEquals(thick * thick, MarksDots.strokes(listOf(stroke(at, at)), dots)!!.dots.count { it == StickerArt.BLACK })
        }
    }

    @Test fun aStickerKeepsItsWhiteAndItsClear() {
        // 0.25 widths is 288 pixels, 72 a dot; its corner at 432, 432.
        val s = PlacedSticker(1, flag, 0.5f, 0.375f + 0.0625f, 0.25f)
        val under = stroke(0.3f, 0.4f, 0.7f, 0.4f)
        val image = decode(MarksLayer.of(Marks(listOf(under), listOf(s)))!!.png())
        assertEquals(576, image.height)
        assertEquals("black", 0xFF000000.toInt(), image.getRGB(440, 440))
        assertEquals("white", 0xFFFFFFFF.toInt(), image.getRGB(440, 510))
        assertEquals("clear", 0, image.getRGB(700, 440) ushr 24)
        assertEquals("the line shows through the clear part", 0xFF000000.toInt(), image.getRGB(700, 461))
        // The edge between two dots is on one pixel.
        assertEquals(0xFF000000.toInt(), image.getRGB(440, 503))
        assertEquals(0xFFFFFFFF.toInt(), image.getRGB(440, 504))
    }

    @Test fun aTurnedStickerIsStillBlackWhiteOrClear() {
        val s = PlacedSticker(1, flag, 0.5f, 0.5f, 0.3f, turn = 90f)
        val layer = MarksLayer.of(Marks(stickers = listOf(s)))!!
        // Clockwise: its top is at the right.
        assertEquals(StickerArt.BLACK, layer.pixel(576 + 40, 576 - 100))
        assertEquals(StickerArt.WHITE, layer.pixel(576 - 40, 576 - 100))
        assertEquals(StickerArt.CLEAR, layer.pixel(576 + 40, 576 + 150))
        val tilted = decode(MarksLayer.of(Marks(stickers = listOf(s.copy(turn = 33f))))!!.png())
        val colours = HashSet<Int>()
        for (y in 0 until tilted.height) for (x in 0 until tilted.width) tilted.getRGB(x, y).let { colours += if (it ushr 24 == 0) 0 else it }
        assertEquals(setOf(0, 0xFF000000.toInt(), 0xFFFFFFFF.toInt()), colours)
    }

    @Test fun aStickerKeepsItsGrays() {
        val argb = intArrayOf(0xFF000000.toInt(), 0xFF555555.toInt(), 0xFFAAAAAA.toInt(), 0xFFFFFFFF.toInt())
        val grays = Sticker("grays", "GRAYS", 0.5f, StickerArt.of(argb, 4, 1))
        val image = decode(MarksLayer.of(Marks(stickers = listOf(PlacedSticker(1, grays, 0.5f, 0.25f, 0.5f))))!!.png())
        // 576 pixels wide from 288, 144 a dot.
        for (i in argb.indices) assertEquals("gray $i", argb[i], image.getRGB(288 + 144 * i + 72, 288))
        assertEquals(0, image.getRGB(200, 288) ushr 24)
    }

    @Test fun previewsGraysAsTheRendererDithersThem() {
        val grays = Sticker("grays", "GRAYS", 0.5f, StickerArt(2, 1, byteArrayOf(StickerArt.DARK, StickerArt.LIGHT)))
        for (dots in listOf(384, 576)) {
            val p = MarksDots.sticker(PlacedSticker(1, grays, 0.5f, 0.25f, 0.5f), dots)
            assertEquals(dots / 4, p.left)
            assertEquals(dots / 2, p.width)
            fun black(from: Int) = (0 until 48).sumOf { y -> (0 until 48).count { x -> p.dots[y * p.width + from + x] == StickerArt.BLACK } }
            assertEquals(48, black(0) * 64 / (48 * 48))
            assertEquals(16, black(p.width / 2) * 64 / (48 * 48))
            assertFalse(p.dots.any { it != StickerArt.BLACK && it != StickerArt.WHITE })
        }
    }

    /** The pattern is the sheet's, so it does not move with a sticker. */
    @Test fun aMovedStickerKeepsTheSheetsPattern() {
        val gray = Sticker("gray", "GRAY", 0.5f, StickerArt(1, 1, byteArrayOf(StickerArt.DARK)))
        val a = MarksDots.sticker(PlacedSticker(1, gray, 0.5f, 0.5f, 0.5f), 384)
        val b = MarksDots.sticker(PlacedSticker(1, gray, 0.5f + 3f / 384, 0.5f + 5f / 384, 0.5f), 384)
        fun DotPicture.at(x: Int, y: Int) = dots[(y - top) * width + x - left]
        for (y in 150 until 200) for (x in 150 until 200) assertEquals(a.at(x, y), b.at(x, y))
    }

    /** One unit of the 192-unit sheet, wherever the line is. */
    @Test fun aLineIsOneUnitThick() {
        assertNull(MarksDots.strokes(emptyList(), 384))
        for ((dots, thick) in listOf(384 to 2, 576 to 3)) for (i in 0 until 24) {
            val at = 0.5f + i / 4f / 1152
            val across = MarksDots.strokes(listOf(stroke(0.25f, at, 0.75f, at)), dots)!!
            assertEquals("$dots across at $at", thick, (0 until across.height).count { across.dots[it * across.width + across.width / 2] == StickerArt.BLACK })
            val down = MarksDots.strokes(listOf(stroke(at, 0.25f, at, 0.75f)), dots)!!
            assertEquals("$dots down at $at", thick, (0 until down.width).count { down.dots[down.height / 2 * down.width + it] == StickerArt.BLACK })
            assertFalse(across.dots.any { it != StickerArt.BLACK && it != StickerArt.CLEAR })
        }
    }

    @Test fun theWiderNibsAreTwoAndFourUnitsThick() {
        for ((nib, units) in listOf(Nib.THICK to 2, Nib.WHITEOUT to 4)) for (unit in 2..3) for (i in 0 until 24) {
            val dots = 192 * unit
            val ink = if (nib.isWhite) StickerArt.WHITE else StickerArt.BLACK
            val at = 0.5f + i / 4f / 1152
            val across = MarksDots.strokes(listOf(Stroke(floatArrayOf(0.25f, at, 0.75f, at), nib)), dots)!!
            assertEquals("$nib $dots across at $at", units * unit, (0 until across.height).count { across.dots[it * across.width + across.width / 2] == ink })
            val down = MarksDots.strokes(listOf(Stroke(floatArrayOf(at, 0.25f, at, 0.75f), nib)), dots)!!
            assertEquals("$nib $dots down at $at", units * unit, (0 until down.width).count { down.dots[down.height / 2 * down.width + it] == ink })
            assertTrue(across.dots.all { it == ink || it == StickerArt.CLEAR })
        }
    }

    @Test fun whiteoutCoversWhatIsBeforeItAndNotWhatIsAfter() {
        val before = stroke(0.3f, 0.5f, 0.7f, 0.5f)
        val whiteout = Stroke(floatArrayOf(0.5f, 0.4f, 0.5f, 0.6f), Nib.WHITEOUT)
        val after = stroke(0.3f, 0.55f, 0.7f, 0.55f)
        val marks = Marks(listOf(before, whiteout, after))
        val layer = MarksLayer.of(marks)!!
        assertEquals(StickerArt.BLACK, layer.pixel(400, 576))
        assertEquals(StickerArt.WHITE, layer.pixel(576, 576))
        assertEquals(StickerArt.BLACK, layer.pixel(576, 634))
        // White is ink in the picture sent, as clear would leave what is under it on the sheet.
        assertEquals(0xFFFFFFFF.toInt(), decode(layer.png()).getRGB(576, 576))
        for (dots in listOf(384, 576)) {
            val p = MarksDots.strokes(marks.strokes, dots)!!
            fun at(x: Float, y: Float) = p.dots[((y * dots).toInt() - p.top) * p.width + (x * dots).toInt() - p.left]
            assertEquals(StickerArt.BLACK, at(0.35f, 0.5f))
            assertEquals(StickerArt.WHITE, at(0.5f, 0.5f))
            assertEquals(StickerArt.BLACK, at(0.5f, 0.55f))
        }
    }

    @Test fun aStrokeKeepsTheToolItBeganWith() {
        val board = MarksBoard()
        board.draw(true)
        assertEquals(MarksBoard.Tool.THIN, board.tool)
        board.choose(MarksBoard.Tool.THICK)
        board.begin()
        board.pen(0.2f, 0.2f)
        board.choose(MarksBoard.Tool.WHITEOUT)
        board.pen(0.4f, 0.2f)
        board.commit()
        board.stroke(0.2f, 0.4f, 0.4f, 0.4f)
        assertEquals(listOf(Nib.THICK, Nib.WHITEOUT), board.marks.strokes.map { it.nib })
        // A stylus goes back to the pen last chosen, and so does DRAW.
        board.draw(false)
        board.stroke(0.2f, 0.6f, 0.4f, 0.6f)
        assertEquals(Nib.THICK, board.marks.strokes.last().nib)
        board.draw(true)
        assertEquals(MarksBoard.Tool.THICK, board.tool)
        // The eraser takes whiteout off as it does ink, and what was under it is back.
        board.begin()
        board.erase(0.3f, 0.35f, 0.3f, 0.45f)
        board.commit()
        assertEquals(listOf(Nib.THICK, Nib.THICK), board.marks.strokes.map { it.nib })
        board.undo()
        assertEquals(3, board.marks.strokes.size)
    }

    @Test fun theLongestDrawingIsUnderTwoMegabytes() {
        val random = Random(4)
        val strokes = List(400) {
            Stroke(FloatArray(200).also { p ->
                var x = random.nextFloat()
                var y = random.nextFloat() * 20
                for (i in 0 until 100) {
                    p[2 * i] = x
                    p[2 * i + 1] = y
                    x = (x + (random.nextFloat() - 0.5f) * 0.1f).coerceIn(0f, 1f)
                    y = (y + (random.nextFloat() - 0.5f) * 0.1f).coerceAtLeast(0f)
                }
            })
        } + stroke(0.5f, 19f, 0.5f, 22f)
        val layer = MarksLayer.of(Marks(strokes))!!
        assertEquals(20 * 1152, layer.height)
        val png = layer.png()
        assertTrue("${png.size}", png.size < ImageScaler.MAX_BYTES)
        assertEquals(20 * 1152, decode(png).height)
    }

    // MARK: Sending it

    @Test fun theLayerIsLastInTheArticle() {
        val html = Payload.html(FaxForm.form("stamp"), "Re", "Hi", listOf(Dither.Choice(), Dither.Choice()), emptySet(), layer = true)
        assertTrue(html, html.endsWith("\n<img src=\"photo:2\" data-layer=\"\">\n</article>"))
        assertEquals("<article>\n<h1>\u2060</h1>\n<p>\u2060</p>\n<img src=\"photo:0\" data-layer=\"\">\n</article>", Payload.html(FaxForm.NONE, null, null, emptyList(), emptySet(), layer = true))
        // With none, what it was before.
        val before = Payload.html(FaxForm.form("stamp"), "Re", "Hi", listOf(Dither.Choice()), emptySet())
        assertEquals(before, Outgoing.sheet(FaxForm.form("stamp"), "Re", "Hi", listOf(ByteArray(1)), listOf(Dither.Choice()), emptySet()).html)
        assertFalse(before.contains("data-layer"))
    }

    /** The RE row and the message line are there while it is written, so they are in what is sent. */
    @Test fun emptyLinesKeepTheirPlaceUnderMarks() {
        val stamp = FaxForm.form("stamp")
        fun html(form: FaxForm, re: String?, message: String?, layer: Boolean) = Payload.html(form, re, message, emptyList(), emptySet(), layer)
        assertTrue(html(stamp, " ", "Hi", true).contains("<h1>${Payload.BLANK}</h1>\n<p>Hi</p>"))
        assertTrue(html(stamp, "Re", " \n", true).contains("<h1>Re</h1>\n<p>${Payload.BLANK}</p>"))
        // A form with no RE line gets none.
        assertFalse(html(FaxForm.form("routing"), null, null, true).contains("<h1>"))
        assertTrue(html(FaxForm.form("routing"), null, null, true).contains("<p>${Payload.BLANK}</p>"))
        assertFalse(html(stamp, null, null, false).contains(Payload.BLANK))
    }

    @Test fun marksAloneAreACover() {
        val out = Outgoing.of(FaxForm.NONE, null, null, emptyList(), emptyList(), emptySet(), layer = byteArrayOf(9))
        assertNotNull(out)
        assertEquals("image/png", out!!.photos.single().mime)
        assertNull(Outgoing.of(FaxForm.NONE, null, null, emptyList(), emptyList(), emptySet(), layer = null))
    }

    @Test fun anAttachedFaxKeepsItsOwnLayer() {
        val html = "<article><p>Hi</p><img src=\"photo:0\" data-layer data-contrast data-levels data-dither=\"dbs\"><img src=\"photo:1\" data-layer=\"\"></article>"
        val built = AttachedPayload.build(AttachedPayload.Kind.FORWARD, JSONObject().put("html", html), 2, AttachedPayload.Cover("<article><img src=\"photo:0\" data-layer=\"\"></article>", 1), java.time.ZoneId.of("UTC"))
        assertTrue(built.html, built.html.startsWith("<article><img src=\"photo:0\" data-layer=\"\"></article>"))
        assertTrue(built.html, built.html.contains("<img src=\"photo:1\" data-dither=\"dbs\" data-levels=\"\" data-contrast=\"\" data-layer=\"\"><img src=\"photo:2\" data-layer=\"\"></article>"))
        assertEquals(listOf(true, false, false), built.photos.map { it.fromCover })
    }

    @Test fun marksTakeAPlaceTheAttachedFaxLeaves() {
        fun attached(n: Int) = AttachedFax.again(keep(n), sent)!!
        assertEquals(listOf(4, 4, 3, 2, 1, 0, 0), listOf(0, 3, 4, 5, 6, 7, 8).map { attached(it).photosLeft(marked = true) })
        assertTrue(attached(4).takesMarks(3))
        assertFalse(attached(4).takesMarks(4))
        assertFalse(attached(8).takesMarks(0))
    }

    private val config by lazy { MachineConfig(fake.url, "Margot", "+15105550142", "m1", "t1", handle = "4M8RZT2KQB") }
    private val sent by lazy { SentStore(tmp.root) }

    private fun keep(n: Int): SentFax {
        val fax = SentFax("old-$n", "FX-000001", 1_700_000_000_000L, Party("MARGOT", null), n, listOf(SentRecipient("~7K3M9QXA2F", "Dan", DeliveryStatus.OK)))
        return sent.save(fax, "<article><p>Hi</p></article>", List(n) { byteArrayOf(1) })
    }

    /** The PNG goes up as one, is kept as one, and goes out as one again: SEND AGAIN, then FORWARD of the fax received. */
    @Test fun theLayerStaysAPngWhenSentAgainAndForwarded() {
        val png = MarksLayer.of(Marks(listOf(stroke(0.1f, 0.1f, 0.5f, 0.2f))))!!.png()
        val jpeg = byteArrayOf(-1, -40, 1)
        val sheet = Outgoing.sheet(FaxForm.NONE, null, "Hi", listOf(jpeg), listOf(Dither.Choice()), emptySet(), png)
        val to = listOf("~7K3M9QXA2F")
        val sender = Sender(config, sent)
        val answer = runBlocking { sender.send(sheet, to) }
        fun ids(n: Int) = fake.faxes[n].getJSONArray("photos").let { a -> List(a.length()) { a.getString(it) } }
        assertEquals(listOf("image/jpeg", "image/png"), ids(0).map { fake.types[it] })
        assertArrayEquals(png, fake.photos[ids(0)[1]])
        assertEquals(fake.faxes[0].getString("id"), answer.id)

        val record = sent.list().single { it.id == answer.id }
        assertEquals("image/png", record.photoType(1))
        runBlocking { sender.sendAttached(AttachedFax.again(record, sent)!!, to) }
        assertEquals(sheet.html, fake.faxes[1].getString("html"))
        assertEquals(listOf("image/jpeg", "image/png"), ids(1).map { fake.types[it] })
        assertArrayEquals(png, fake.photos[ids(1)[1]])

        val received = FaxStore(tmp.root)
        val from = Party("DAN", null, "7K3M9QXA2F")
        val t = JSONObject().put("id", "r1").put("from", from.toJson()).put("date", "2026-12-30T10:00:00Z").put("html", sheet.html).put("photos", 2)
        val fax = received.saveFax("r1", ByteArray(0), 384, 100, "FX-000002", from, "2026-12-30T10:00:00Z", source = FaxSource(t, sheet.photos))
        val cover = Outgoing.of(FaxForm.NONE, null, null, emptyList(), emptyList(), emptySet(), png)
        runBlocking { sender.sendAttached(AttachedFax.forward(fax, received)!!, to, cover = cover) }
        val posted = fake.faxes[2].getString("html")
        assertTrue(posted, posted.startsWith("<article>\n<h1>\u2060</h1>\n<p>\u2060</p>\n<img src=\"photo:0\" data-layer=\"\">\n</article>"))
        assertTrue(posted, posted.endsWith("<img src=\"photo:2\" data-layer=\"\">\n</article>"))
        assertEquals(listOf("image/png", "image/jpeg", "image/png"), ids(2).map { fake.types[it] })
    }

    // MARK: The stickers

    private val stickers = File(BundledManifest.public.parentFile!!.parentFile!!, "stickers")

    @Test fun readsTheBundledPack() = checkPack(File(stickers, "facsimile.stickerpack"))

    /** The private one, when scripts/fetch-stickers.sh has been run. */
    @Test fun readsTheFetchedPack() {
        val fetched = File(stickers, "magiccap.stickerpack")
        assumeTrue(fetched.exists())
        checkPack(fetched)
    }

    private fun checkPack(folder: File) {
        val entries = Stickers.parse { File(folder, it).readText() }
        assertEquals(folder.list()!!.count { it.endsWith(".sticker") }, entries.size)
        assertEquals(entries.size, entries.map { it.id }.toSet().size)
        for (e in entries) {
            val image = ImageIO.read(File(folder, e.file))
            val art = StickerArt.reduced(image.getRGB(0, 0, image.width, image.height, null, 0, image.width), image.width, image.height)
            assertTrue("${e.id} has ink", art.dots.any { it != StickerArt.CLEAR && it != StickerArt.WHITE })
            assertEquals("${e.id} is at a pixel a dot", 0, image.width % art.width)
            assertTrue("${e.id} is ${art.width} dots wide", art.width in 2..192)
            assertEquals("${e.id} is put on at its size", image.width / Stickers.SHEET_PIXELS, Stickers.width(image.width))
        }
    }

    @Test fun readsAPackForMessages() {
        val files = mapOf(
            "Contents.json" to """{"stickers":[{"filename":"b.sticker"},{"filename":"gone.sticker"},{"filename":"empty.sticker"},{"filename":"a.sticker"}]}""",
            "b.sticker/Contents.json" to """{"properties":{"accessibility-label":"Bee","facsimile-width":0.4,"filename":"b.png"}}""",
            "empty.sticker/Contents.json" to """{"properties":{}}""",
            "a.sticker/Contents.json" to """{"properties":{"filename":"a.gif"}}""",
        )
        assertEquals(listOf(Stickers.Entry("b", "BEE", "b.sticker/b.png", 0.4f), Stickers.Entry("a", "A", "a.sticker/a.gif")), Stickers.parse(files::getValue))
        assertTrue(Stickers.parse { """{"stickers":[]}""" }.isEmpty())
        assertTrue(Stickers.parse { "{}" }.isEmpty())
        assertEquals(0.4f, Stickers.width(768, 0.4f))
        assertEquals(0.25f, Stickers.width(768))
        assertEquals(PlacedSticker.MAX_WIDTH, Stickers.width(768, 9f))
        assertEquals("magiccap.stickerpack", Stickers.pack(listOf("facsimile.stickerpack", "magiccap.stickerpack")))
        assertEquals("facsimile.stickerpack", Stickers.pack(listOf("facsimile.stickerpack")))
    }

    @Test fun reducesPixelArtBlownUp() {
        val black = 0xFF000000.toInt()
        // Three by two, each pixel four by four.
        val small = intArrayOf(black, 0, -1, 0, black, black)
        val art = StickerArt.reduced(IntArray(12 * 8) { small[it / 12 / 4 * 3 + it % 12 / 4] }, 12, 8)
        assertEquals(3 to 2, art.width to art.height)
        assertEquals(listOf<Byte>(1, 0, 2, 0, 1, 1), art.dots.toList())
        // One pixel out of place, and it is left as it is.
        val odd = IntArray(12 * 8) { small[it / 12 / 4 * 3 + it % 12 / 4] }.also { it[1] = -1 }
        assertEquals(12, StickerArt.reduced(odd, 12, 8).width)
    }

    @Test fun aCarriedStickerGoesOnWhereItIsLetGo() {
        val board = MarksBoard()
        board.drop(flag, 0.2f, 0.9f)
        val put = board.marks.stickers.single()
        assertEquals(0.2f to 0.9f, put.x to put.y)
        assertEquals(put.key, board.selected)
        board.undo()
        assertTrue(board.marks.isEmpty)
    }

    @Test fun stickersAreNotShownWithNone() {
        val none = Stickers.parse { """{"stickers":[]}""" }
        assertEquals(listOf(BarItem.PHOTOS, BarItem.DRAW), BarItem.shown(drawing = false, hasStickers = none.isNotEmpty(), canUndo = false))
        assertEquals(listOf(BarItem.PHOTOS, BarItem.DRAW, BarItem.STICKERS), BarItem.shown(drawing = false, hasStickers = true, canUndo = false))
        assertEquals(BarItem.UNDO, BarItem.shown(drawing = false, hasStickers = true, canUndo = true).last())
        for (has in listOf(false, true)) {
            assertEquals(listOf(BarItem.THIN, BarItem.THICK, BarItem.WHITEOUT, BarItem.UNDO, BarItem.DONE), BarItem.shown(drawing = true, hasStickers = has, canUndo = true))
        }
    }
}
