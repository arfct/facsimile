package com.artifact.facsimile

import org.json.JSONObject
import java.time.OffsetDateTime
import java.time.ZoneId
import java.time.format.DateTimeFormatter
import java.util.Locale

/**
 * The payload of a fax that is forwarded, or sent again under a cover
 * (docs/plans/2026-12-29-forward-and-resend.md, "The payload, exactly"): the cover's `article`, or
 * an empty one, then the attached fax as an `article` with its own fields in attributes, then
 * whatever was attached to it. docs/fixtures/forward has what it gives, which iOS matches too.
 *
 * The attached HTML came from another phone. It is read into the few elements a payload may hold
 * and written again from those, each closed inside its own article, so nothing in it can end an
 * article or add one.
 */
object AttachedPayload {
    enum class Kind(val wire: String, val fallback: String) {
        FORWARD("forward", "FORWARDED FAX."),
        AGAIN("again", "FAX SENT AGAIN."),
    }

    /** The sender's own `article` over the attached fax, numbering its [photos] photos from 0. */
    class Cover(val html: String, val photos: Int)

    /** A photo to upload: the cover's, or the attached fax's, by its [index] there. */
    data class Photo(val fromCover: Boolean, val index: Int)

    /** Why the server would refuse a payload: an `article` over [MAX_BYTES]. */
    enum class TooLarge(val message: String) {
        COVER("COVER OVER 16 KB"),
        ATTACHED("ATTACHED FAX OVER 16 KB"),
    }

    /**
     * [photos] are what to upload, `photo:0` first. [pages] counts the attached faxes that print;
     * a cover that is not empty is one more.
     */
    class Built(val html: String, val photos: List<Photo>, val pages: Int, val tooLarge: TooLarge?)

    /** The most one `article` may take in UTF-8, and the most articles, cover included. As server/src/allow.json. */
    const val MAX_BYTES = 16_384
    const val MAX_ARTICLES = 4

    /**
     * Attaches the fax [transmission] describes, which has [photos] photos, as [kind], under
     * [cover] or none. [zone] is this phone's, for the date in the line an old renderer prints.
     */
    fun build(kind: Kind, transmission: JSONObject, photos: Int, cover: Cover?, zone: ZoneId): Built {
        val read = PayloadReader(transmission.optString("html"), photos).read()
        val own = read.first()
        own.fields = fields(kind, transmission)
        // Over the limit, the ones just before the oldest go, and the oldest stays.
        val attached = read.toMutableList()
        while (attached.size + 1 > MAX_ARTICLES) attached.removeAt(attached.size - 2)

        val list = MutableList(cover?.photos ?: 0) { Photo(true, it) }
        val numbers = HashMap<Int, Int>()
        val articles = attached.map { article ->
            article.write(zone) { n -> numbers.getOrPut(n) { list.add(Photo(false, n)); list.size - 1 } }
        }
        val first = cover?.html ?: "<article></article>"
        fun over(html: String) = html.toByteArray().size > MAX_BYTES
        return Built(
            html = first + articles.joinToString(""),
            photos = list,
            pages = attached.count { !it.isEmpty },
            tooLarge = if (over(first)) TooLarge.COVER else if (articles.any(::over)) TooLarge.ATTACHED else null,
        )
    }

    /** The attached fax's own fields, as the kept transmission has them. */
    private fun fields(kind: Kind, t: JSONObject): Map<String, String> {
        val from = t.optJSONObject("from")
        val to = t.optJSONObject("to")
        return checked(
            mapOf(
                "data-attached" to kind.wire,
                "data-from" to from?.optStringOrNull("name")?.let(::oneLine),
                "data-from-number" to from?.optStringOrNull("number"),
                "data-from-handle" to from?.optStringOrNull("handle"),
                "data-to" to to?.optStringOrNull("name")?.let(::oneLine),
                "data-to-number" to to?.optStringOrNull("number"),
                "data-to-handle" to to?.optStringOrNull("handle"),
                "data-date" to t.optStringOrNull("date"),
                "data-ref" to t.optStringOrNull("ref"),
                "data-self" to if (t.optBoolean("self", false)) "" else null,
            ),
        )
    }

    // An address is only ever sent masked, as the server masks it: anything else is left out here,
    // as the server leaves it out.
    private const val HANDLE = "[0-9A-HJKMNP-TV-Z]{10}"
    private val NUMBER = Regex(
        """\+[1-9][0-9]{2}\*{1,8}[0-9]{4}|\+[1-9][0-9]{6}|[^@\p{Z}\u0000-\u0020\uFEFF]\*{3}@[a-z0-9.-]{1,253}|~$HANDLE|FACSIMILE\.FYI""",
    )
    private val PATTERNS = mapOf(
        "data-attached" to Regex("forward|again"),
        "data-from-number" to NUMBER,
        "data-from-handle" to Regex(HANDLE),
        "data-to-number" to NUMBER,
        "data-to-handle" to Regex(HANDLE),
        "data-date" to Regex(
            "[0-9]{4}-(?:0[1-9]|1[0-2])-(?:0[1-9]|[12][0-9]|3[01])T(?:[01][0-9]|2[0-3]):[0-5][0-9](?::[0-5][0-9](?:\\.[0-9]{1,9})?)?(?:Z|[+-][0-9]{2}:[0-9]{2})",
        ),
        "data-ref" to Regex("FX-[0-9]{6,12}"),
        "data-self" to Regex(""),
    )
    private const val NAME_MAX = 96

    /** The attributes of an attached `article`, in the order they are written. */
    internal val FIELDS = listOf(
        "data-attached", "data-from", "data-from-number", "data-from-handle",
        "data-to", "data-to-number", "data-to-handle", "data-date", "data-ref", "data-self",
    )

    /** [values] less the ones the server would drop, each alone. */
    internal fun checked(values: Map<String, String?>): Map<String, String> = buildMap {
        for (name in FIELDS) {
            val value = values[name] ?: continue
            val pattern = PATTERNS[name]
            if (if (pattern == null) isName(value) else pattern.matches(value)) put(name, value)
        }
    }

    private fun isControl(c: Char) = c < ' ' || c == '\u007f'

    /** `data-from` and `data-to`: 1 to 96 characters on one line, with no space around them. */
    private fun isName(value: String) = value.isNotEmpty() && !isBlank(value.first()) && !isBlank(value.last()) &&
        value.none(::isControl) && value.codePointCount(0, value.length) <= NAME_MAX

    /** A name on one line, 96 characters at most, so a long contact's name is cut and not lost. */
    private fun oneLine(name: String): String {
        val line = name.map { if (isControl(it)) ' ' else it }.joinToString("").trim(::isBlank)
        val end = if (line.codePointCount(0, line.length) > NAME_MAX) line.offsetByCodePoints(0, NAME_MAX) else line.length
        return line.substring(0, end).trimEnd(::isBlank)
    }

    /** White space as JavaScript's `trim` takes it. */
    internal fun isBlank(c: Char) = c.isWhitespace() || Character.isSpaceChar(c) || c == '\uFEFF'

    private val DATE = DateTimeFormatter.ofPattern("dd MMM yyyy HH:mm", Locale.US)

    /** What a renderer that does not know attached faxes prints over one, so its words are not taken for the forwarder's. */
    internal fun fallback(fields: Map<String, String>, zone: ZoneId): String {
        val kind = Kind.entries.first { it.wire == fields["data-attached"] }
        val from = fields["data-from"]?.uppercase(Locale.ROOT) ?: fields["data-from-number"]
        val date = fields["data-date"]?.let { runCatching { OffsetDateTime.parse(it).atZoneSameInstant(zone).format(DATE) }.getOrNull() }
        val known = listOfNotNull(from?.let { "FROM $it" }, date?.uppercase(Locale.ROOT), fields["data-ref"])
        return if (known.isEmpty()) kind.fallback else "${kind.fallback} ${known.joinToString(", ")}."
    }

    /** Encodes text or an attribute's value as the server writes one. */
    internal fun encode(s: String): String = s.replace("&", "&amp;").replace("<", "&lt;").replace(">", "&gt;").replace("\"", "&quot;")
}

/** One `article` read from a payload: its form, its check boxes, its fields and what is in it. */
internal class ReadArticle(var fields: Map<String, String> = emptyMap()) {
    /** Markup and text ready to write, or a photo's number with the rest of its tag. */
    private sealed interface Piece
    private class Html(val html: String) : Piece
    private class Image(val number: Int, val options: String) : Piece

    var form: String? = null
    var checks: List<String> = emptyList()
    private val pieces = mutableListOf<Piece>()
    private var hasInk = false

    /** With no form and no text or image, it is not drawn and is not a page. */
    val isEmpty: Boolean get() = form == null && !hasInk

    fun tag(html: String) {
        pieces += Html(html)
    }

    /** [raw] is text as it was written, its character references kept. */
    fun text(raw: String) {
        if (raw.isEmpty()) return
        pieces += Html(raw.replace("<", "&lt;"))
        if (PayloadReader.decode(raw).any { !AttachedPayload.isBlank(it) }) hasInk = true
    }

    fun image(number: Int, options: String) {
        pieces += Image(number, options)
        hasInk = true
    }

    /** The attached `article`; [number] gives a photo its number in the whole payload. */
    fun write(zone: ZoneId, number: (Int) -> Int): String = buildString {
        fun attribute(name: String, value: String) = append(' ').append(name).append("=\"").append(AttachedPayload.encode(value)).append('"')
        append("<article")
        fields["data-attached"]?.let { attribute("data-attached", it) }
        form?.let { attribute("data-form", it) }
        if (checks.isNotEmpty()) attribute("data-checks", checks.joinToString(" "))
        for (name in AttachedPayload.FIELDS.drop(1)) fields[name]?.let { attribute(name, it) }
        append("><p data-fallback=\"\">").append(AttachedPayload.encode(AttachedPayload.fallback(fields, zone))).append("</p>")
        for (piece in pieces) when (piece) {
            is Html -> append(piece.html)
            is Image -> append("<img src=\"photo:").append(number(piece.number)).append('"').append(piece.options).append('>')
        }
        append("</article>")
    }
}

/**
 * Reads a payload's HTML as a browser would, as far as a payload goes: the first `article` with
 * everything outside the attached ones, then each attached one. Only the elements and attributes
 * of server/src/allow.json are kept; an unknown element keeps its text, and every element is
 * closed in the article it is in. A photo the fax does not have, of [photos], is left out.
 */
internal class PayloadReader(private val html: String, private val photos: Int) {
    /** An open element. A [silent] one writes no tag; what is in a [skipped] one is left out. */
    private class Open(val name: String, val silent: Boolean = false, val skipped: Boolean = false)

    private val first = ReadArticle()
    private val attached = mutableListOf<ReadArticle>()
    private var into = first
    private var articles = 0
    private val open = ArrayList<Open>()
    private var skipping = 0
    private var at = 0

    /** The articles, the first one first. */
    fun read(): List<ReadArticle> {
        while (at < html.length) {
            val lt = html.indexOf('<', at).let { if (it < 0) html.length else it }
            text(html.substring(at, lt))
            at = lt
            if (at < html.length) markup()
        }
        while (open.isNotEmpty()) pop()
        return listOf(first) + attached
    }

    private fun text(raw: String) {
        if (skipping == 0) into.text(raw.replace("\u0000", ""))
    }

    /** From a `<`: a tag, a comment, or the character itself. */
    private fun markup() {
        val next = html.getOrNull(at + 1)
        when {
            html.startsWith("<!--", at) -> {
                // `<!-->` and `<!--->` are whole comments, and `--!>` ends one too.
                val end = Regex("--!?>").find(html, at + 2)
                at = if (end == null) html.length else end.range.last + 1
            }
            next == '!' || next == '?' -> at = after('>', at)
            next == '/' && html.getOrNull(at + 2)?.let(::isLetter) == true -> {
                at += 2
                val name = name()
                if (attributes() != null) end(name)
            }
            next == '/' && at + 2 < html.length -> at = after('>', at)
            next != null && isLetter(next) -> {
                at += 1
                val name = name()
                attributes()?.let { start(name, it) }
            }
            else -> {
                text("<")
                at += 1
            }
        }
    }

    private fun isLetter(c: Char) = c in 'a'..'z' || c in 'A'..'Z'
    private fun isSpace(c: Char) = c == ' ' || c == '\t' || c == '\n' || c == '\r' || c == '\u000c'
    private fun after(c: Char, from: Int) = html.indexOf(c, from).let { if (it < 0) html.length else it + 1 }

    private fun name(): String {
        val from = at
        while (at < html.length && !isSpace(html[at]) && html[at] != '/' && html[at] != '>') at++
        return html.substring(from, at).lowercase(Locale.ROOT)
    }

    /** A tag's attributes, the first of each name, up to and past its `>`. Null when the tag never ends: it is no tag. */
    private fun attributes(): Map<String, String>? {
        val found = LinkedHashMap<String, String>()
        while (true) {
            while (at < html.length && (isSpace(html[at]) || html[at] == '/')) at++
            if (at >= html.length) return null
            if (html[at] == '>') {
                at++
                return found
            }
            val from = at++
            while (at < html.length && !isSpace(html[at]) && html[at] !in "/>=") at++
            val name = html.substring(from, at).lowercase(Locale.ROOT)
            while (at < html.length && isSpace(html[at])) at++
            var value = ""
            if (at < html.length && html[at] == '=') {
                at++
                while (at < html.length && isSpace(html[at])) at++
                val quote = html.getOrNull(at) ?: return null
                val start: Int
                if (quote == '"' || quote == '\'') {
                    start = at + 1
                    at = html.indexOf(quote, start)
                    if (at < 0) {
                        at = html.length
                        return null
                    }
                    value = html.substring(start, at++)
                } else {
                    start = at
                    while (at < html.length && !isSpace(html[at]) && html[at] != '>') at++
                    value = html.substring(start, at)
                }
            }
            if (name !in found) found[name] = decode(value)
        }
    }

    private fun start(name: String, attributes: Map<String, String>) {
        if (name in DROPPED) return drop(name)
        if (name !in ELEMENTS) return
        // What an open element is closed by, as a browser closes it.
        when (name) {
            "li" -> closeWithin(setOf("li"), BLOCKS - "p" - "li")
            "tr" -> closeWithin(setOf("tr"), setOf("table"))
            "td", "th" -> closeWithin(setOf("td", "th"), setOf("table"))
        }
        if (name in CLOSES_P) closeWithin(setOf("p"), CELLS)
        if (name in HEADINGS && open.lastOrNull()?.name in HEADINGS) pop()

        when (name) {
            "article" -> article(attributes)
            "img" -> image(attributes)
            "br", "hr" -> if (skipping == 0) into.tag("<$name>")
            else -> {
                // The line for an old renderer is written again from the fields.
                val inArticle = into !== first && open.lastOrNull()?.name == "article"
                val fallback = name == "p" && inArticle && "data-fallback" in attributes
                if (fallback) skipping++
                val classes = attributes["class"].orEmpty().split(SPACES).filter { it in CLASSES }.distinct()
                if (skipping == 0) into.tag(if (classes.isEmpty()) "<$name>" else "<$name class=\"${classes.joinToString(" ")}\">")
                open += Open(name, skipped = fallback)
            }
        }
    }

    /**
     * The first `article` is the sheet's own. A later one that is in no other element and says it
     * is attached is an attached fax, up to the limit. Any other is taken off and what is in it kept.
     */
    private fun article(attributes: Map<String, String>) {
        val fields = AttachedPayload.checked(attributes)
        val apart = open.isEmpty()
        if (apart && articles == 0) {
            articles++
            readForm(attributes, first)
        } else if (apart && articles < AttachedPayload.MAX_ARTICLES && "data-attached" in fields) {
            articles++
            into = ReadArticle(fields).also { readForm(attributes, it) }
            attached += into
        }
        open += Open("article", silent = true)
    }

    private fun readForm(attributes: Map<String, String>, article: ReadArticle) {
        article.form = attributes["data-form"]?.takeIf { NAME.matches(it) }
        article.checks = attributes["data-checks"].orEmpty().split(SPACES).filter { NAME.matches(it) }.take(MAX_CHECKS)
    }

    private fun image(attributes: Map<String, String>) {
        val number = PHOTO.matchEntire(attributes["src"].orEmpty())?.groupValues?.get(1)?.toInt() ?: return
        if (number >= photos || skipping > 0) return
        into.image(number, buildString {
            attributes["data-dither"]?.takeIf { it in DITHER }?.let { append(" data-dither=\"").append(it).append('"') }
            for (flag in FLAGS) if (flag in attributes) append(' ').append(flag).append("=\"\"")
        })
    }

    private fun end(name: String) {
        when (name) {
            in HEADINGS -> closeWithin(HEADINGS, CELLS)
            "table" -> closeWithin(setOf(name), emptySet())
            "tr", "td", "th" -> closeWithin(setOf(name), setOf("table"))
            "li" -> closeWithin(setOf(name), CELLS + "ul" + "ol")
            in ELEMENTS -> closeWithin(setOf(name), CELLS)
        }
    }

    /** Closes the nearest open element of [names] and all in it, unless one of [bounds], or the article around it, comes first. */
    private fun closeWithin(names: Set<String>, bounds: Set<String>) {
        for (i in open.indices.reversed()) {
            val name = open[i].name
            if (name in names) {
                while (open.size > i) pop()
                return
            }
            if (name in bounds || name == "article") return
        }
    }

    private fun pop() {
        val last = open.removeAt(open.size - 1)
        if (last.skipped) skipping-- else if (!last.silent && skipping == 0) into.tag("</${last.name}>")
        // An attached fax stands in no other element, so its end is the last article's.
        if (last.name == "article" && open.isEmpty()) into = first
    }

    /** An element left out with all that is in it. */
    private fun drop(name: String) {
        if (name in DROPPED_VOID) return
        if (name in RAW_TEXT) {
            // Its content is no markup: only its own end tag ends it.
            val end = if (name == "plaintext") null else Regex("</$name(?=[\\s/>])", RegexOption.IGNORE_CASE).find(html, at)
            at = if (end == null) html.length else after('>', end.range.last + 1)
            return
        }
        val tag = Regex("<(/?)$name(?=[\\s/>])", RegexOption.IGNORE_CASE)
        var depth = 1
        while (depth > 0) {
            val found = tag.find(html, at)
            if (found == null) {
                at = html.length
                return
            }
            depth += if (found.groupValues[1].isEmpty()) 1 else -1
            at = after('>', found.range.last + 1)
        }
    }

    companion object {
        // As server/src/allow.json has them; AttachedPayloadTest compares the two.
        val ELEMENTS = setOf(
            "article", "h1", "h2", "h3", "p", "br", "hr", "b", "strong", "i", "em", "u", "s", "small", "ul", "ol", "li",
            "blockquote", "pre", "code", "table", "tr", "th", "td", "img",
        )
        val DROPPED = setOf(
            "script", "style", "template", "svg", "math", "iframe", "frame", "frameset", "object", "embed", "applet", "noscript",
            "noembed", "noframes", "xmp", "plaintext", "textarea", "title", "head", "select", "option", "video", "audio", "canvas",
            "map", "button", "input", "form", "link", "meta", "base",
        )
        val CLASSES = setOf("center", "right")
        val DITHER = setOf("atkinson", "dbs", "floyd-steinberg", "bayer", "halftone", "threshold", "von-b")
        const val MAX_CHECKS = 16
        private val NAME = Regex("[a-z0-9][a-z0-9-]{0,31}")
        private val PHOTO = Regex("photo:([0-9]{1,2})")
        private val FLAGS = listOf("data-levels", "data-contrast", "data-layer")
        private val SPACES = Regex("\\s+")

        private val DROPPED_VOID = setOf("frame", "embed", "input", "link", "meta", "base")
        private val RAW_TEXT = setOf("script", "style", "iframe", "noscript", "noembed", "noframes", "xmp", "plaintext", "textarea", "title")
        private val HEADINGS = setOf("h1", "h2", "h3")
        private val CELLS = setOf("table", "td", "th")
        private val BLOCKS = HEADINGS + CELLS + setOf("p", "ul", "ol", "li", "blockquote", "pre", "tr")
        /** Not `table`: with no doctype a browser leaves a paragraph open around one. */
        private val CLOSES_P = HEADINGS + setOf("article", "p", "hr", "ul", "ol", "li", "blockquote", "pre")

        private val REFERENCE = Regex("&(?:#([0-9]{1,7})|#[xX]([0-9a-fA-F]{1,6})|([a-zA-Z]+));")
        private val NAMED = mapOf("amp" to "&", "lt" to "<", "gt" to ">", "quot" to "\"", "apos" to "'", "nbsp" to "\u00a0")

        /** Character references as server/src/sanitize.ts decodes them; one it does not know stays as written. */
        fun decode(value: String): String = REFERENCE.replace(value) { m ->
            val (dec, hex, name) = m.destructured
            if (name.isNotEmpty()) return@replace NAMED[name] ?: m.value
            val n = if (dec.isNotEmpty()) dec.toInt() else hex.toInt(16)
            if (n == 0 || n > 0x10ffff || n in 0xd800..0xdfff) "\ufffd" else String(Character.toChars(n))
        }
    }
}
