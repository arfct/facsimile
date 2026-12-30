package com.artifact.facsimile

/**
 * Builds the HTML fragment a fax carries (plan, "The payload"):
 *
 *     <article data-form="stamp" data-checks="reply">
 *       <h1>Noodles</h1>
 *       <p>Thursday at 12:30?</p>
 *       <img src="photo:0" data-dither="atkinson" data-levels data-contrast>
 *     </article>
 *
 * Text is escaped. Blank lines split paragraphs; a single line break is a
 * `<br>`. A link goes in as text, since a payload may hold no URL attribute.
 * Each photo names its dither method, then `data-levels` and `data-contrast`
 * for the options that are on, in that order
 * (docs/plans/2026-12-13-photo-dithering.md, "Options" and "The payload").
 * The drawing and the stickers are the last photo, `data-layer`, with no dither
 * (docs/plans/2026-12-30-draw-and-stickers.md). With them, the RE line and the message take
 * their place even with nothing typed, as they do where the fax is written: without them what
 * is under the marks would move up.
 * The check boxes ticked go in `data-checks`, in the form's order; one the
 * form does not have is left out. The same as ios/Shared/Payload.swift.
 */
object Payload {
    /**
     * Stands for a line with nothing typed on it, so it still takes its place on the sheet: a
     * word joiner, which has no width and is not trimmed as a space.
     */
    const val BLANK = "\u2060"

    /** [photoCount] photos, each with the default choice (Atkinson, no options). */
    fun html(form: FaxForm, re: String?, message: String?, photoCount: Int): String =
        html(form, re, message, List(maxOf(0, photoCount)) { Dither.Choice() })

    fun html(form: FaxForm, re: String?, message: String?, photos: List<Dither.Choice>, checks: Set<String> = emptySet(), layer: Boolean = false): String {
        val parts = mutableListOf<String>()
        val dataForm = form.dataForm
        val on = form.checks.filter { it in checks }
        val ticked = if (on.isEmpty()) "" else " data-checks=\"${escape(on.joinToString(" "))}\""
        parts += if (dataForm != null) "<article data-form=\"${escape(dataForm)}\"$ticked>" else "<article>"
        val heading = re?.trim().orEmpty()
        if (heading.isNotEmpty()) parts += "<h1>${escape(heading)}</h1>"
        else if (layer && (form == FaxForm.NONE || form.printsRe)) parts += "<h1>$BLANK</h1>"
        val typed = paragraphs(message.orEmpty())
        for (paragraph in if (typed.isEmpty() && layer) listOf(BLANK) else typed) {
            parts += "<p>" + paragraph.split("\n").joinToString("<br>") { escape(it) } + "</p>"
        }
        photos.forEachIndexed { n, choice ->
            val flags = buildString {
                if (choice.levels) append(" data-levels")
                if (choice.contrast) append(" data-contrast")
            }
            parts += "<img src=\"photo:$n\" data-dither=\"${choice.method.wire}\"$flags>"
        }
        if (layer) parts += "<img src=\"photo:${photos.size}\" data-layer=\"\">"
        parts += "</article>"
        return parts.joinToString("\n")
    }

    fun paragraphs(text: String): List<String> {
        val normalized = text.replace("\r\n", "\n").replace("\r", "\n")
        val result = mutableListOf<String>()
        val current = mutableListOf<String>()
        for (line in normalized.split("\n")) {
            if (line.isBlank()) {
                if (current.isNotEmpty()) result += current.joinToString("\n")
                current.clear()
            } else {
                current += line
            }
        }
        if (current.isNotEmpty()) result += current.joinToString("\n")
        return result
    }

    /** Escapes text for an HTML element's content or a quoted attribute. */
    fun escape(s: String): String = buildString(s.length) {
        for (ch in s) {
            when (ch) {
                '&' -> append("&amp;")
                '<' -> append("&lt;")
                '>' -> append("&gt;")
                '"' -> append("&quot;")
                '\'' -> append("&#39;")
                else -> append(ch)
            }
        }
    }

    /** Joins shared text and a shared link into one message. */
    fun message(text: String?, url: String?): String {
        val pieces = mutableListOf<String>()
        if (text != null && text.isNotBlank()) pieces += text
        if (!url.isNullOrBlank() && pieces.none { it.contains(url) }) pieces += url
        return pieces.joinToString("\n\n")
    }
}
