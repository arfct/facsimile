package com.artifact.facsimile

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder

/** The picker's search over numbers and email addresses. */
class ContactsFilterTest {
    private val list = listOf(
        Recipient("Margot", "+15105550142", "Mobile"),
        Recipient("Dan", "dan@example.com", "Work"),
        Recipient(null, "fax@example.org"),
    )

    @Test fun matchesNameNumberAndAddress() {
        assertEquals(list, ContactsSource.filter(list, " "))
        assertEquals(listOf(list[1]), ContactsSource.filter(list, "dan"))
        assertEquals(listOf(list[0]), ContactsSource.filter(list, "555 0142"))
        assertEquals(listOf(list[2]), ContactsSource.filter(list, "FAX@EX"))
        assertEquals(listOf(list[1], list[2]), ContactsSource.filter(list, "example"))
    }

    @Test fun contactAddressesAreLowerCasedAndChecked() {
        assertEquals("dan@example.com", PhoneNumber.address(" Dan@Example.com ", "1"))
        assertNull(PhoneNumber.address("dan@", "1"))
    }

    @Test fun pickedNumberBecomesARecipient() {
        assertEquals(
            ContactsSource.Picked.Number(Recipient("Margot", "+15555550142", "Mobile")),
            ContactsSource.picked("Margot", "(555) 555-0142", "1", "Mobile"),
        )
        assertEquals(
            ContactsSource.Picked.Number(Recipient(null, "+15555550142")),
            ContactsSource.picked("  ", "+1 555 555 0142", null),
        )
        assertEquals(ContactsSource.Picked.NotAFaxNumber("Dan", "0142"), ContactsSource.picked("Dan", "0142", "1"))
    }
}

/** The same cases as ios/FacsimileTests. Numbers are 555 numbers. */
class PayloadTest {
    @Before fun useBundledManifest() = BundledManifest.use()

    /** The pickers offer no form, then the bundled manifest's forms in its order (forms.json's), with its labels. */
    @Test fun formsInManifestOrder() {
        val manifest = BundledManifest.manifest
        assertEquals(RendererPackage.SUPPORTED_API, manifest.api)
        assertEquals(listOf("none") + manifest.forms.map { it.id }, FaxForm.all.map { it.id })
        assertEquals(listOf("NONE") + manifest.forms.map { it.label }, FaxForm.all.map { it.label })
        assertEquals(null, FaxForm.NONE.dataForm)
        assertEquals("phone", FaxForm.of("phone")?.id)
        assertEquals(null, FaxForm.of("telegram"))
        assertEquals(FaxForm("gift", "GIFT"), FaxForm.form("gift"))
        for (form in manifest.forms) assertTrue(form.id, form.id in manifest.templates)
    }

    @Test fun everyFormNamesItsSheet() {
        for (form in FaxForm.all.filter { it != FaxForm.NONE }) {
            val html = Payload.html(form, "Re", "Hi", 0)
            assertTrue(form.id, html.startsWith("<article data-form=\"${form.id}\">"))
        }
    }

    @Test fun escapesText() {
        val html = Payload.html(FaxForm.form("stamp"), "Fish & <chips>", "\"Hi\" it's\n<b>me</b>", 0)
        assertTrue(html.contains("<article data-form=\"stamp\">"))
        assertTrue(html.contains("<h1>Fish &amp; &lt;chips&gt;</h1>"))
        assertTrue(html.contains("<p>&quot;Hi&quot; it&#39;s<br>&lt;b&gt;me&lt;/b&gt;</p>"))
        assertFalse(html.contains("<b>"))
    }

    @Test fun noFormNoREAndPhotos() {
        val html = Payload.html(FaxForm.NONE, "  ", "one\n\n\ntwo", 2)
        assertTrue(html.startsWith("<article>\n"))
        assertFalse(html.contains("<h1>"))
        assertTrue(html.contains("<p>one</p>\n<p>two</p>"))
        assertTrue(html.contains("<img src=\"photo:0\" data-dither=\"von-b\">\n<img src=\"photo:1\" data-dither=\"von-b\">"))
        assertTrue(html.endsWith("</article>"))
    }

    @Test fun photosNameTheirDitherAndLevels() {
        val html = Payload.html(
            FaxForm.NONE, null, null,
            listOf(
                Dither.Choice(),
                Dither.Choice(Dither.Method.FLOYD_STEINBERG, levels = true),
                Dither.Choice(Dither.Method.HALFTONE),
                Dither.Choice(Dither.Method.BAYER, contrast = true),
                Dither.Choice(Dither.Method.ATKINSON),
                Dither.Choice(Dither.Method.DBS, levels = true, contrast = true),
            ),
        )
        assertEquals(
            "<article>\n<img src=\"photo:0\" data-dither=\"von-b\">\n" +
                "<img src=\"photo:1\" data-dither=\"floyd-steinberg\" data-levels>\n" +
                "<img src=\"photo:2\" data-dither=\"halftone\">\n" +
                "<img src=\"photo:3\" data-dither=\"bayer\" data-contrast>\n" +
                "<img src=\"photo:4\" data-dither=\"atkinson\">\n" +
                "<img src=\"photo:5\" data-dither=\"dbs\" data-levels data-contrast>\n</article>",
            html,
        )
    }

    @Test fun urlGoesInAsText() {
        val message = Payload.message("Look", "https://example.com/?a=1&b=2")
        val html = Payload.html(FaxForm.form("standard"), null, message, 0)
        assertTrue(html.contains("<p>https://example.com/?a=1&amp;b=2</p>"))
        assertFalse(html.contains("href"))
    }
}

class PhoneNumberTest {
    private val us = "+1" + "510" + "555" + "0142"
    private val uk = "+44" + "20" + "7946" + "0958"

    @Test fun converts() {
        for (raw in listOf("(510) 555-0142", "510-555-0142", "1 510 555 0142", "+1 510 555 0142")) {
            assertEquals(raw, us, PhoneNumber.e164(raw, "1"))
        }
        for (raw in listOf("+44 20 7946 0958", "0044 20 7946 0958")) {
            assertEquals(raw, uk, PhoneNumber.e164(raw, "1"))
        }
    }

    @Test fun rejectsJunk() {
        for (raw in listOf("", "hello", "555-0142", "12345", "+0 123 456 789", "510-555-014a", "+1234567890123456", "(010) 555-0142")) {
            assertNull(raw, PhoneNumber.e164(raw, "1"))
        }
    }

    @Test fun nationalNumberNeedsARegion() {
        assertNull(PhoneNumber.e164("(510) 555-0142", null))
        assertEquals(uk, PhoneNumber.e164("+44 20 7946 0958", null))
    }

    @Test fun regionAndDisplay() {
        assertEquals("1", PhoneNumber.regionOfE164(us))
        assertNull(PhoneNumber.regionOfE164(uk))
        assertEquals("+1 510 555 0142", PhoneNumber.display(us))
    }
}

class ThresholdTest {
    @Test fun cutsAtMidGrey() {
        val pixels = byteArrayOf(0, 1, 127, 128.toByte(), 200.toByte(), 255.toByte())
        Threshold.apply(pixels)
        assertEquals(listOf(0, 0, 0, 255, 255, 255), pixels.map { it.toInt() and 0xFF })
    }

    @Test fun bitmapIsOnlyBlackAndWhite() {
        val w = 4
        val h = 3
        val argb = IntArray(w * h) { i ->
            val y = i / w
            val x = i % w
            val g = if (y < 1) 20 else x * 80
            (0xFF shl 24) or (g shl 16) or (g shl 8) or g
        }
        val bitmap = Threshold.bitmap(argb, w, h)
        val values = bitmap.pixels.map { it.toInt() and 0xFF }.toSet()
        assertTrue(values.all { it == 0 || it == 255 })
        assertTrue((0 until w).all { bitmap.grey(it, 0) == 0 })
        val png = Threshold.png(bitmap)
        assertEquals(listOf(0x89, 0x50, 0x4E, 0x47), png.take(4).map { it.toInt() and 0xFF })
    }

    @Test fun transparentIsWhite() {
        assertEquals(255, Threshold.grey(0x00000000))
    }
}

class StoreTest {
    @get:Rule val tmp = TemporaryFolder()

    @Test fun savesAndListsOldestFirst() {
        val store = FaxStore(tmp.newFolder())
        val t = 1_000_000_000L
        store.saveFax("b/../2", byteArrayOf(1), 384, 10, "FX-2", null, null, t + 5_000)
        store.saveFax("a1", byteArrayOf(1), 384, 20, "FX-1", Party("M", null), null, t)
        val list = store.listFaxes()
        assertEquals(listOf("FX-1", "FX-2"), list.map { it.ref })
        assertEquals("b____2.png", list[1].file)
        assertEquals("FX-2", store.latest()?.ref)
        assertTrue(store.contains("a1"))
        assertTrue(store.imageFile(list[1]).exists())
        store.removeAllFaxes()
        assertTrue(store.listFaxes().isEmpty())
    }

    @Test fun recentsNewestFirstNoDuplicates() {
        val store = FaxStore(tmp.newFolder())
        val a = "+1" + "510555" + "0001"
        val b = "+1" + "510555" + "0002"
        store.rememberRecipient(Recipient("A", a))
        store.rememberRecipient(Recipient("B", b))
        store.rememberRecipient(Recipient("A", a))
        assertEquals(listOf(a, b), store.recentRecipients().map { it.number })
    }
}

class DotScaleTest {
    @Test fun wholePixelsPerDot() {
        assertEquals(2, DotScale.pixelsPerDot(1014f, 384))
        assertEquals(1, DotScale.pixelsPerDot(384f, 384))
        assertNull(DotScale.pixelsPerDot(300f, 384))
    }

    @Test fun fitTakesWholePixelsPerDotCentredOnAWholePixel() {
        // The FAX sheet on a 1080 px phone at 2.625: 1080 - 2 x 42 px padding = 996 px.
        assertEquals(DotFit(576, 1, 576, 210), DotScale.fit(996, 576))
        assertEquals(DotFit(512, 1, 512, 242), DotScale.fit(996, 512))
        assertEquals(DotFit(384, 2, 768, 114), DotScale.fit(996, 384))
        // The large photo, the full 1080 px.
        assertEquals(DotFit(576, 1, 576, 252), DotScale.fit(1080, 576))
        assertEquals(DotFit(384, 2, 768, 156), DotScale.fit(1080, 384))
        // Exactly a multiple: no margin. An odd margin rounds the origin down to a whole pixel.
        assertEquals(DotFit(384, 3, 1152, 0), DotScale.fit(1152, 384))
        assertEquals(DotFit(384, 1, 384, 0), DotScale.fit(385, 384))
    }

    @Test fun fitRowsAreWholeMultiples() {
        val fit = DotScale.fit(1080, 384)
        assertEquals(2f, fit.scale, 0f)
        assertEquals(0, fit.px(0))
        assertEquals(1202, fit.px(601))
    }

    @Test fun fitNarrowerThanTheDotsFillsTheBoxScaledDown() {
        val fit = DotScale.fit(500, 576)
        assertNull(fit.pixelsPerDot)
        assertEquals(500, fit.widthPx)
        assertEquals(0, fit.offsetPx)
        assertEquals(500f / 576, fit.scale, 0f)
        assertEquals(434, fit.px(500))
        // No room at all.
        assertEquals(DotFit(576, null, 0, 0), DotScale.fit(0, 576))
    }

    @Test fun widgetWideEnoughIsWholeMultipleCentred() {
        // 340 x 170 dp at 2.625: 893 px wide, 37 px inset, 819 px inside: 2 px a dot.
        val fit = WidgetFit.of(893, 446, 384, 1200, inset = 37, head = 21)
        assertEquals(2, fit.pixelsPerDot)
        assertEquals(768, fit.pieceWidth)
        assertEquals((893 - 768) / 2, fit.pieceX)
        assertFalse(fit.smooth)
        assertFalse(fit.fits)
        // Runs off the bottom: the piece reaches the widget's bottom edge.
        assertEquals(446 - 37, fit.pieceHeight)
        assertEquals(37, fit.pieceY)
        // Only the visible rows of the source are drawn.
        assertEquals((446 - 37 - 21 + 1) / 2, fit.sourceRows)
    }

    @Test fun widgetNarrowerScalesDownSmoothed() {
        val fit = WidgetFit.of(394, 446, 384, 1200, inset = 37, head = 21)
        assertNull(fit.pixelsPerDot)
        assertTrue(fit.smooth)
        assertEquals(394 - 74, fit.pieceWidth)
    }

    @Test fun shortSheetFitsWithBottomTeeth() {
        val fit = WidgetFit.of(893, 446, 384, 100, inset = 37, head = 21)
        assertTrue(fit.fits)
        assertEquals(200 + 42, fit.pieceHeight)
        // Centred vertically in the widget.
        assertEquals((446 - 242) / 2, fit.pieceY)
        assertEquals(100, fit.sourceRows)
    }

    @Test fun tornOutlineHasEvenTeeth() {
        val pts = TornPaper.outline(20f, 50f, top = true, bottom = true, tooth = 5f, depth = 3f)
        val top = pts.filter { it.second <= 3f }
        assertTrue(top.any { it.second == 0f } && top.any { it.second == 3f })
        assertEquals(4, top.count { it.second == 0f })
        assertTrue(pts.any { it.second == 50f })
    }
}
