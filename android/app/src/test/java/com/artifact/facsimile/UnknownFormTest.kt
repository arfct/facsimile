package com.artifact.facsimile

import java.util.concurrent.atomic.AtomicInteger
import kotlinx.coroutines.delay
import kotlinx.coroutines.runBlocking
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test

/** A received form the active package does not draw triggers one manifest check, inside a budget (plan 5, phase 3). */
class UnknownFormTest {
    private val manifest = BundledManifest.manifest

    @Before fun use() = RendererPackage.use(manifest)

    @After fun clear() = RendererPackage.use(null)

    private fun html(form: String) = """<div data-form="$form"><p>Hi</p></div>"""

    @Test fun unknownFormChecksOnce() = runBlocking {
        val checks = AtomicInteger()
        assertTrue(RendererPackage.prepare(html("test-unknown-form")) { checks.incrementAndGet() })
        assertEquals(1, checks.get())
    }

    @Test fun knownFormDoesNotCheck() = runBlocking {
        val checks = AtomicInteger()
        for (id in manifest.templates) assertFalse(id, RendererPackage.prepare(html(id)) { checks.incrementAndGet() })
        assertFalse(RendererPackage.prepare("<p>No form</p>") { checks.incrementAndGet() })
        assertFalse(RendererPackage.prepare(null) { checks.incrementAndGet() })
        assertEquals(0, checks.get())
    }

    @Test fun anAttachedFaxOfAnUnknownFormChecks() = runBlocking {
        val checks = AtomicInteger()
        assertTrue(RendererPackage.prepare(html(manifest.templates.first()) + html("test-unknown-form")) { checks.incrementAndGet() })
        assertEquals(1, checks.get())
    }

    @Test fun aSlowCheckEndsAtTheBudget() = runBlocking {
        val started = System.currentTimeMillis()
        assertTrue(RendererPackage.prepare(html("test-unknown-form"), budgetMs = 200) { delay(5_000) })
        assertTrue(System.currentTimeMillis() - started < 2_000)
    }

    @Test fun readsTheFormOfTheHtml() {
        assertEquals("gift", RendererPackage.formOf("""<div class="x" data-form="gift">"""))
        assertEquals(null, RendererPackage.formOf("<p>plain</p>"))
    }
}
