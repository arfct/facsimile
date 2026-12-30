package com.artifact.facsimile

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test

class SheetFieldsTest {
    @Before fun useBundledManifest() = BundledManifest.use()

    /** The bundled manifest's checks and RE line for each form say what its template has. */
    @Test fun manifestNamesEachTemplatesSlots() {
        val forms = BundledManifest.manifest.faxForms
        assertTrue(forms.isNotEmpty())
        for (form in forms) {
            val html = BundledManifest.template(form.id)
            val found = Regex("""data-check="([a-z-]+)"""").findAll(html).map { it.groupValues[1] }.toList()
            assertEquals(form.id, found, form.checks)
            assertEquals(form.id, html.contains("data-slot=\"re\""), form.printsRe)
        }
    }

    @Test fun pagesNearTheOneShown() {
        val list = listOf("a", "b", "c", "d").map { FaxForm(it, it) }
        val (a, b, c, d) = list
        assertEquals(listOf(a, b), CoverPreviews.near(a, list))
        assertEquals(listOf(b, c, a), CoverPreviews.near(b, list))
        assertEquals(listOf(d, c), CoverPreviews.near(d, list))
    }

    private val json = """
        {"width":384,"height":600,"slack":40,
         "message":{"box":{"x":16,"y":300,"w":352,"h":0},"style":{"size":13,"line":20,"weight":400,"mono":false,"pixel":13,"white":false,"align":"left","upper":false}},
         "re":{"box":{"x":60,"y":200,"w":300,"h":18},"style":{"size":15,"line":18,"weight":700,"mono":false,"white":true,"align":"right","upper":true}},
         "checks":[{"name":"reply","label":"PLEASE REPLY","box":{"x":8,"y":240,"w":180,"h":20},"on":true},
                   {"name":"urgent","label":"URGENT","box":{"x":8,"y":420,"w":180,"h":20},"on":false}],
         "to":[{"x":8,"y":100,"w":368,"h":24}]}
    """.trimIndent()

    @Test fun decodesWhatThePageReports() {
        val f = SheetFields.decode(json)!!
        assertEquals(384.0, f.width, 0.0)
        assertEquals(600.0, f.height, 0.0)
        assertEquals(40.0, f.slack, 0.0)
        assertEquals(SheetFields.Box(16.0, 300.0, 352.0, 0.0), f.message!!.box)
        assertEquals(SheetFields.messageStyle, f.message!!.style)
        val re = f.re!!
        assertEquals("right", re.style.align)
        assertTrue(re.style.white)
        assertTrue(re.style.upper)
        assertFalse(re.style.mono)
        assertEquals(700, re.style.weight)
        assertEquals(listOf("reply", "urgent"), f.checks.map { it.name })
        assertEquals("PLEASE REPLY", f.checks[0].label)
        assertTrue(f.checks[0].on)
        assertEquals(listOf(SheetFields.Box(8.0, 100.0, 368.0, 24.0)), f.to)
    }

    @Test fun whatIsNotASheetIsNoFields() {
        assertNull(SheetFields.decode(null))
        assertNull(SheetFields.decode("null"))
        assertNull(SheetFields.decode("{\"width\":384}"))
    }

    @Test fun aSheetWithNoSlotsDecodes() {
        val f = SheetFields.decode("{\"width\":384,\"height\":90}")!!
        assertNull(f.message)
        assertNull(f.re)
        assertTrue(f.checks.isEmpty())
        // With no message the whole sheet stays above the content.
        assertEquals(90.0, f.cut, 0.0)
        assertEquals(90.0, f.resume(50.0), 0.0)
        assertEquals(140.0, f.height(50.0), 0.0)
    }

    @Test fun theContentFillsTheSlackBeforeTheSheetGrows() {
        val f = SheetFields.decode(json)!!
        assertEquals(300.0, f.cut, 0.0)
        assertEquals(300.0, f.resume(0.0), 0.0)
        assertEquals(320.0, f.resume(20.0), 0.0)
        assertEquals(340.0, f.resume(40.0), 0.0)
        assertEquals(340.0, f.resume(500.0), 0.0)
        assertEquals(600.0, f.height(0.0), 0.0)
        assertEquals(600.0, f.height(40.0), 0.0)
        assertEquals(660.0, f.height(100.0), 0.0)
        // A negative height is no content.
        assertEquals(600.0, f.height(-5.0), 0.0)
        // The line drawn in the box is not slack: the content takes its place first.
        val m = f.message!!
        val lined = f.copy(message = m.copy(box = m.box.copy(h = 20.0)), slack = 20.0)
        assertEquals(320.0, lined.resume(20.0), 0.0)
        assertEquals(600.0, lined.height(20.0), 0.0)
        assertEquals(600.0, lined.height(40.0), 0.0)
        assertEquals(660.0, lined.height(100.0), 0.0)
    }

    @Test fun aBoxUnderTheMessageMovesWithTheContent() {
        val f = SheetFields.decode(json)!!
        assertEquals(SheetFields.Part.TOP to 240.0, f.place(f.checks[0].box))
        assertEquals(SheetFields.Part.BOTTOM to 120.0, f.place(f.checks[1].box))
        assertEquals(SheetFields.Part.TOP to 200.0, f.place(f.re!!.box))
    }

    @Test fun theBareSheetIsTheContentInsideThePadding() {
        val f = SheetFields.bare()
        assertEquals(SheetFields.Box(8.0, 12.0, 368.0, 0.0), f.message!!.box)
        assertEquals(32.0, f.height, 0.0)
        assertEquals(12.0, f.cut, 0.0)
        assertEquals(132.0, f.height(100.0), 0.0)
        assertEquals(SheetFields.messageStyle, f.message!!.style)
        val wide = SheetFields.bare(576)
        assertEquals(SheetFields.Box(12.0, 18.0, 552.0, 0.0), wide.message!!.box)
        assertEquals(20.0, wide.message!!.style.size, 0.0)
        assertEquals(20, wide.message!!.style.pixel)
        assertEquals(30.0, wide.message!!.style.line, 0.0)
    }

    @Test fun aFormIsDrawnWithABlankRELineAndMessage() {
        val input = CoverInput("MARGOT", null, null, null, null, checks = setOf("reply", "shred", "urgent"))
        assertEquals(
            "<article data-form=\"stamp\" data-checks=\"reply shred\">\n<h1>\u2060</h1>\n<p>\u2060</p>\n</article>",
            input.html(FaxForm.form("stamp")),
        )
        // A form with no RE line gets none, and the sheet with no form gets neither.
        assertEquals("<article data-form=\"routing\">\n<p>\u2060</p>\n</article>", input.html(FaxForm.form("routing")))
        assertEquals("<article>\n</article>", input.html(FaxForm.NONE))
    }

    @Test fun checksGoInTheFormsOrderAndOnlyItsOwn() {
        val html = Payload.html(FaxForm.form("standard"), null, "Hi", emptyList(), setOf("no-reply", "urgent", "shred"))
        assertTrue(html.startsWith("<article data-form=\"standard\" data-checks=\"urgent no-reply\">"))
        assertEquals("<article>\n<p>Hi</p>\n</article>", Payload.html(FaxForm.NONE, null, "Hi", emptyList(), setOf("urgent")))
        for (form in FaxForm.all) assertEquals(form.checks, form.checks.distinct())
        assertFalse(FaxForm.form("phone").printsRe)
        assertFalse(FaxForm.form("routing").printsRe)
        assertTrue(FaxForm.form("standard").printsRe)
    }
}
