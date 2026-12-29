package com.artifact.facsimile

import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File
import java.time.ZoneId

/** The payload of a forward or a covered SEND AGAIN, against docs/fixtures/forward, which iOS and the server test too. */
class AttachedPayloadTest {
    private val repo = BundledManifest.public.parentFile!!.parentFile!!
    private val zone = ZoneId.of("America/Los_Angeles")

    private fun build(html: String, photos: Int = 0, cover: AttachedPayload.Cover? = null, kind: AttachedPayload.Kind = AttachedPayload.Kind.FORWARD) =
        AttachedPayload.build(kind, JSONObject().put("html", html), photos, cover, zone)

    /** What the attached articles hold, without the empty cover and the fallback line of a fax with no fields. */
    private fun inside(html: String, photos: Int = 0): String =
        build(html, photos).html
            .removePrefix("<article></article><article data-attached=\"forward\"><p data-fallback=\"\">FORWARDED FAX.</p>")
            .removeSuffix("</article>")

    @Test fun matchesTheSharedFixtures() {
        val files = File(repo, "docs/fixtures/forward").listFiles { f -> f.extension == "json" }!!.sortedBy { it.name }
        assertTrue("fixtures found", files.size >= 18)
        for (file in files) {
            val f = JSONObject(file.readText())
            val t = f.getJSONObject("transmission")
            val cover = f.optJSONObject("cover")?.let { AttachedPayload.Cover(it.getString("html"), it.getInt("photos")) }
            val kind = AttachedPayload.Kind.entries.first { it.wire == f.getString("kind") }
            val built = AttachedPayload.build(kind, t, t.optInt("photos", 0), cover, ZoneId.of(f.getString("timeZone")))
            val expected = f.getJSONObject("expected")
            if (expected.has("error")) {
                val error = when (expected.getString("error")) {
                    "coverTooLarge" -> AttachedPayload.TooLarge.COVER
                    "attachedTooLarge" -> AttachedPayload.TooLarge.ATTACHED
                    else -> error("unknown error in ${file.name}")
                }
                assertEquals(file.name, error, built.tooLarge)
                continue
            }
            assertNull(file.name, built.tooLarge)
            assertEquals(file.name, expected.getString("html"), built.html)
            val photos = expected.getJSONArray("photos")
            assertEquals(
                file.name,
                List(photos.length()) { i -> photos.getJSONObject(i).let { AttachedPayload.Photo(it.getString("from") == "cover", it.getInt("index")) } },
                built.photos,
            )
            assertEquals(file.name, expected.getInt("pages"), built.pages)
        }
    }

    /** The lists copied into the app are the server's. */
    @Test fun keepsWhatTheServerKeeps() {
        val allow = JSONObject(File(repo, "server/src/allow.json").readText())
        fun set(name: String) = allow.getJSONArray(name).let { a -> List(a.length()) { a.getString(it) } }.toSet()
        assertEquals(set("elements"), PayloadReader.ELEMENTS)
        assertEquals(set("dropWithContent"), PayloadReader.DROPPED)
        assertEquals(set("classes"), PayloadReader.CLASSES)
        assertEquals(set("dither"), PayloadReader.DITHER)
        assertEquals(allow.getInt("maxChecks"), PayloadReader.MAX_CHECKS)
        assertEquals(allow.getInt("maxBytes"), AttachedPayload.MAX_BYTES)
        assertEquals(allow.getInt("maxArticles"), AttachedPayload.MAX_ARTICLES)
        val attached = allow.getJSONObject("attached")
        assertEquals(attached.keys().asSequence().toSet(), AttachedPayload.FIELDS.toSet())
        // Each field decides as the server's own pattern does.
        val samples = listOf(
            "", " ", "MARGOT", "forward", "again", "Forward", "+151****0188", "+15105550188", "+151*0188", "+151*********0188", "+1234567", "+0234567",
            "m***@example.com", "margot@example.com", "m***@EXAMPLE.com", " ***@a.b", "JO  SMITH", " JO", "JO\tS", "A".repeat(96), "A".repeat(97), "~7K3M9QXA2F", "~7k3m9qxa2f", "7K3M9QXA2F", "7K3M9QXA2I", "FACSIMILE.FYI",
            "2026-12-12T17:14:00.000Z", "2026-12-12T17:14Z", "2026-13-12T17:14Z", "2026-12-12", "2026-12-12T17:14:00+09:00", "FX-000218", "FX-1", "SELF", "+151****0188\n",
        )
        for (name in AttachedPayload.FIELDS) for (value in samples) {
            val takes = Regex(attached.getString(name)).matches(value)
            val kept = AttachedPayload.checked(mapOf(name to value))[name]
            assertEquals("$name $value", if (takes) value else null, kept)
        }
    }

    /** The attached fax's own names are put on one line and cut, as iOS does; spaces inside stay. */
    @Test fun namesAreCutAndNotLost() {
        fun from(name: String) = Regex(" data-from=\"([^\"]*)\"").find(
            AttachedPayload.build(AttachedPayload.Kind.FORWARD, JSONObject().put("html", "<article><p>x</p></article>").put("from", JSONObject().put("name", name)), 0, null, zone).html,
        )?.groupValues?.get(1)
        assertEquals("JO  SMITH", from(" JO  SMITH\n"))
        assertEquals("JO SMITH", from("JO\tSMITH"))
        assertEquals("A".repeat(96), from("A".repeat(120)))
        assertNull(from(" \n"))
    }

    @Test fun anUnmaskedNumberIsNeverInThePayload() {
        for (number in listOf("+15105550188", "margot@example.com", "5105550188", "+1 510 555 0188")) {
            val t = JSONObject().put("html", "<article><p>x</p></article>").put("from", JSONObject().put("name", "MARGOT").put("number", number)).put("to", JSONObject().put("number", number))
            assertFalse(number, AttachedPayload.build(AttachedPayload.Kind.FORWARD, t, 0, null, zone).html.contains(number))
        }
    }

    @Test fun hostileHtmlStaysInItsArticle() {
        val attacks = listOf(
            "<article><p>a</p></article></article></article><p>b",
            "<article><p title=\"</article><article>\">a</p></article>",
            "<article><p title='</article>' x=\"'>\">a</p></article>",
            "<article><!-- --!></article><article data-attached=\"forwards\"><p>b",
            "<article><script></article></script ><p>a",
            "<article><style><!--</style><p>a--></article>",
            "<article><textarea></article></textarea>a",
            "<article><plaintext></article><article data-attached=\"forward\">",
            "<article><svg><title></svg></article><p>a</title></svg>",
            "<article></arti<article>cle><p>a</p>",
            "<article/><article data-attached=forward/><p>",
            "<ARTICLE><P>a</ARTICLE  x=\">\"><p>b",
            "<article>&lt;/article&gt;&#60;/article&#62;&#x3c;script>",
            "<article><img src=\"photo:0\" onerror=\"</article>\"><img src='photo:0\"></article>'>",
            "<article data-form='\"></article><script>'><h1>a",
            "<article><b <article>x</b></article>",
            "<article><p>a</p", "<", "</", "<!", "<!--", "<article", "", "\u0000<\u0000article>",
        )
        val tag = Regex("<(/?)([a-z0-9]+)((?: [a-z-]+=\"[^\"<>]*\")*)>")
        for (attack in attacks) {
            val built = build(attack, photos = 1)
            assertTrue(attack, built.html.startsWith("<article></article><article data-attached=\"forward\""))
            // Every `<` in it opens a tag the server keeps, and every element closes in its own article.
            assertEquals(attack, "", tag.replace(built.html, "").filter { it == '<' })
            val open = ArrayDeque<String>()
            for (m in tag.findAll(built.html)) {
                val (close, name, attributes) = m.destructured
                assertTrue("$attack: $name", name in PayloadReader.ELEMENTS)
                assertFalse("$attack: $attributes", Regex(" (on\\w+|title|style|href)=").containsMatchIn(attributes))
                if (close.isNotEmpty()) assertEquals(attack, name, open.removeLastOrNull())
                else if (name !in setOf("br", "hr", "img")) {
                    if (name == "article") assertTrue("$attack: article in an article", open.isEmpty())
                    open.addLast(name)
                }
            }
            assertTrue(attack, open.isEmpty())
            // Read again, it is what it was: nothing in it is taken differently the second time.
            val body = built.html.removePrefix("<article></article>")
            assertEquals(attack, body, build("<article></article>$body", photos = 1).html.substringAfter("</article>").substringAfter("</article>"))
        }
    }

    @Test fun leavesWhatTheServerWroteAlone() {
        val kept = "<h1>Caf\u00e9 &amp; co</h1><p class=\"center\">\u201cNoon\u201d<br>\ud83d\udce0 1 &lt; 2 &quot;x&quot;</p><ul><li><p>a</p></li><li>b<ol><li>c</li></ol></li></ul>" +
            "<table><tr><th>1</th><td><b>2</b></td></tr></table><pre>a\n  b</pre><img src=\"photo:0\" data-dither=\"dbs\" data-levels=\"\" data-contrast=\"\">"
        assertEquals(kept, inside("<article>$kept</article>", photos = 1))
    }

    @Test fun nothingOverTheArticleLimit() {
        val prefix = "<article></article>"
        val empty = build("<article><p></p></article>").html.length - prefix.length
        val most = build("<article><p>${"W".repeat(AttachedPayload.MAX_BYTES - empty)}</p></article>")
        assertNull(most.tooLarge)
        assertEquals(AttachedPayload.MAX_BYTES, most.html.length - prefix.length)
        assertEquals(AttachedPayload.TooLarge.ATTACHED, build("<article><p>${"W".repeat(AttachedPayload.MAX_BYTES - empty + 1)}</p></article>").tooLarge)
        // Bytes, not characters.
        assertEquals(AttachedPayload.TooLarge.ATTACHED, build("<article><p>${"\u00e9".repeat(9_000)}</p></article>").tooLarge)
    }

    @Test fun aChainForwardedAgainAndAgainKeepsTheOriginal() {
        var html = "<article><p>Original.</p><img src=\"photo:0\"></article>"
        var photos = 1
        repeat(7) { n ->
            val built = build(html, photos, AttachedPayload.Cover("<article><p>Cover $n.</p></article>", 0))
            html = built.html
            photos = built.photos.size
            assertTrue(Regex("<article").findAll(html).count() <= AttachedPayload.MAX_ARTICLES)
            assertEquals(1, photos)
        }
        assertTrue(html.endsWith("<p>Original.</p><img src=\"photo:0\"></article>"))
        assertTrue(html.contains("Cover 6.") && html.contains("Cover 5.") && html.contains("Cover 4.") && !html.contains("Cover 3."))
    }
}
