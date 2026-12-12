package com.artifact.facsimile

import java.io.ByteArrayOutputStream

/**
 * A link to a person, as docs/plans/2026-12-12-deep-links.md, "The format":
 *
 *     https://facsimile.fyi/to/<handle>/<name>
 *     facsimile://to/<handle>/<name>
 *
 * Read case-insensitively. The handle is 10 characters of Crockford base32,
 * with I and L read as 1 and O as 0; the name is percent-encoded, may be
 * missing, and is cut to 32 characters. Anything else is not a link to a person.
 */
data class DeepLink(val handle: String, val name: String?) {
    /** The `to` entry for POST /faxes. */
    val address: String get() = "~$handle"

    companion object {
        const val HOST = "facsimile.fyi"
        const val SCHEME = "facsimile"
        const val KIND = "to"
        const val NAME_LIMIT = 32
        const val HANDLE_LENGTH = 10
        private const val CROCKFORD = "0123456789ABCDEFGHJKMNPQRSTVWXYZ"

        fun parse(url: String?): DeepLink? {
            val text = url?.trim() ?: return null
            val schemeEnd = text.indexOf("://")
            if (schemeEnd <= 0) return null
            val scheme = text.substring(0, schemeEnd).lowercase()
            val rest = text.substring(schemeEnd + 3).substringBefore('#').substringBefore('?')
            val segments = rest.split('/')
            val path = when (scheme) {
                "https" -> if (segments.first().lowercase() == HOST) segments.drop(1) else return null
                SCHEME -> segments
                else -> return null
            }
            if (path.isEmpty() || path[0].lowercase() != KIND) return null
            val handle = handle(path.getOrNull(1)) ?: return null
            val name = path.getOrNull(2)?.let(::percentDecode)?.trim()?.let(::cut)?.takeIf { it.isNotEmpty() }
            return DeepLink(handle, name)
        }

        /** A handle in its canonical form (upper case, I/L as 1, O as 0), or null when it is not one. */
        fun handle(raw: String?): String? {
            val s = raw?.trim()?.uppercase() ?: return null
            if (s.length != HANDLE_LENGTH) return null
            val out = s.map {
                when (it) {
                    'I', 'L' -> '1'
                    'O' -> '0'
                    else -> it
                }
            }.joinToString("")
            return out.takeIf { o -> o.all { it in CROCKFORD } }
        }

        /** At most 32 characters, never splitting a surrogate pair. */
        fun cut(name: String): String {
            if (name.codePointCount(0, name.length) <= NAME_LIMIT) return name
            return name.substring(0, name.offsetByCodePoints(0, NAME_LIMIT))
        }

        /** RFC 3986 percent-decoding: `+` stays a plus. Malformed escapes are kept as written. */
        fun percentDecode(s: String): String {
            val out = ByteArrayOutputStream()
            var i = 0
            while (i < s.length) {
                val c = s[i]
                if (c == '%' && i + 2 < s.length) {
                    val hex = s.substring(i + 1, i + 3).takeIf { h -> h.all { it.isDigit() || it.lowercaseChar() in 'a'..'f' } }?.toInt(16)
                    if (hex != null) {
                        out.write(hex)
                        i += 3
                        continue
                    }
                }
                out.write(c.toString().toByteArray(Charsets.UTF_8))
                i++
            }
            return out.toString(Charsets.UTF_8.name())
        }
    }
}

/** Someone saved from a link: a handle and a name, and no number. Never written to the phone's contacts. */
data class Person(val handle: String, val name: String?) {
    val recipient: Recipient get() = Recipient(name, "~$handle")

    fun toJson(): org.json.JSONObject = org.json.JSONObject().apply {
        put("handle", handle)
        name?.let { put("name", it) }
    }

    companion object {
        fun fromJson(o: org.json.JSONObject): Person? {
            val handle = DeepLink.handle(o.optStringOrNull("handle")) ?: return null
            return Person(handle, o.optStringOrNull("name"))
        }
    }
}
