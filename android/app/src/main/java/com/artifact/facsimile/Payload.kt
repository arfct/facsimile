package com.artifact.facsimile

/**
 * Builds the HTML fragment a fax carries (plan, "The payload"):
 *
 *     <article data-form="stamp">
 *       <h1>Noodles</h1>
 *       <p>Thursday at 12:30?</p>
 *       <img src="photo:0">
 *     </article>
 *
 * Text is escaped. Blank lines split paragraphs; a single line break is a
 * `<br>`. A link goes in as text, since a payload may hold no URL attribute.
 * The same as ios/Shared/Payload.swift.
 */
object Payload {
    fun html(form: FaxForm, re: String?, message: String?, photoCount: Int): String {
        val parts = mutableListOf<String>()
        val dataForm = form.dataForm
        parts += if (dataForm != null) "<article data-form=\"${escape(dataForm)}\">" else "<article>"
        val heading = re?.trim().orEmpty()
        if (heading.isNotEmpty()) parts += "<h1>${escape(heading)}</h1>"
        for (paragraph in paragraphs(message.orEmpty())) {
            parts += "<p>" + paragraph.split("\n").joinToString("<br>") { escape(it) } + "</p>"
        }
        for (n in 0 until maxOf(0, photoCount)) parts += "<img src=\"photo:$n\">"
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
