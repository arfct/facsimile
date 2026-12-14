package com.artifact.facsimile

/**
 * A CrossPoint reader's pairing code (docs/plans/2026-12-13-reader-pairing.md,
 * decisions 5 and 6): 8 characters from [ALPHABET], shown as `XXXX-XXXX`.
 * Typed codes ignore case, spaces and hyphens. The reader's QR opens
 *
 *     https://facsimile.fyi/r/XXXX-XXXX
 *     facsimile://r/XXXX-XXXX
 *
 * Free of Android so it can be tested.
 */
object ReaderCode {
    const val ALPHABET = "ABCDEFGHJKLMNPQRSTUVWXYZ23456789"
    const val LENGTH = 8
    const val KIND = "r"

    /** [raw] as 8 upper-case characters, spaces and hyphens gone; null when it is not a code. */
    fun normalize(raw: String?): String? {
        val s = raw?.filterNot { it.isWhitespace() || it == '-' }?.uppercase() ?: return null
        return s.takeIf { it.length == LENGTH && it.all { c -> c in ALPHABET } }
    }

    /** A normalized code as the reader shows it, `XXXX-XXXX`. */
    fun display(code: String): String = code.take(LENGTH / 2) + "-" + code.drop(LENGTH / 2)

    /**
     * The normalized code from a pairing link, `https://facsimile.fyi/r/<code>`
     * or `facsimile://r/<code>`, read case-insensitively; null for anything else.
     */
    fun parseLink(url: String?): String? {
        val text = url?.trim() ?: return null
        val schemeEnd = text.indexOf("://")
        if (schemeEnd <= 0) return null
        val scheme = text.substring(0, schemeEnd).lowercase()
        val rest = text.substring(schemeEnd + 3).substringBefore('#').substringBefore('?')
        val segments = rest.split('/')
        val path = when (scheme) {
            "https" -> if (segments.first().lowercase() == DeepLink.HOST) segments.drop(1) else return null
            DeepLink.SCHEME -> segments
            else -> return null
        }
        if (path.size !in 2..3 || path[0].lowercase() != KIND) return null
        if (path.size == 3 && path[2].isNotEmpty()) return null
        return normalize(DeepLink.percentDecode(path[1]))
    }
}
