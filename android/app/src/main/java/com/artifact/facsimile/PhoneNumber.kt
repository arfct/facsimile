package com.artifact.facsimile

import java.util.Locale

/**
 * Fax numbers are phone numbers in E.164 (`+15105550142`).
 *
 * The same rules as iOS (ios/Shared/PhoneNumber.swift):
 * - a number already written with a country code (`+44 20 7946 0958`, or `0044…`);
 * - a North American number (`(510) 555-0142`, `1 510 555 0142`) when the
 *   region is `1`, the region of the station's own number, or of the phone's
 *   locale before the station has one.
 * Anything else is null. Other national formats are not handled.
 */
object PhoneNumber {
    private val nanp = setOf("US", "CA", "PR", "GU", "VI", "AS", "MP")

    /** The calling code taken from an E.164 number, as far as the first build knows them. */
    fun regionOfE164(number: String?): String? = if (number != null && number.startsWith("+1")) "1" else null

    /** `1` when the phone's locale is in the North American plan. */
    fun localeRegion(locale: Locale = Locale.getDefault()): String? = if (locale.country in nanp) "1" else null

    /**
     * A station's address as typed: a number, made E.164 as [e164] does, or an
     * email address (a station kind the app does not mention), checked simply
     * as the server does and lower-cased. The contact picker lists a contact's
     * email addresses through it too. As `PhoneNumber.address` on iOS.
     */
    fun address(raw: String, region: String?): String? {
        val trimmed = raw.trim()
        if ('@' in trimmed) return email(trimmed)
        return e164(trimmed, region)
    }

    fun isEmail(address: String): Boolean = '@' in address

    private val emailPattern = Regex(
        "[a-z0-9.!#$%&'*+/=?^_`{|}~-]{1,64}@[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?(?:\\.[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?)+",
    )

    private fun email(raw: String): String? {
        val s = raw.lowercase(Locale.ROOT)
        if (s.length > 254 || !emailPattern.matches(s)) return null
        return s
    }

    fun e164(raw: String, region: String?): String? {
        val trimmed = raw.trim()
        if (trimmed.isEmpty()) return null
        // Letters mean it is not a number (vanity numbers are not handled).
        if (trimmed.any { it.isLetter() }) return null
        val digits = trimmed.filter { it in '0'..'9' }
        val plus = trimmed.startsWith("+") || trimmed.startsWith("\uFF0B")

        if (plus) return valid("+$digits")
        if (digits.startsWith("00")) return valid("+" + digits.drop(2))
        if (region == "1") {
            if (digits.length == 10 && digits[0] != '0' && digits[0] != '1') return "+1$digits"
            if (digits.length == 11 && digits.startsWith("1")) {
                val first = digits[1]
                if (first != '0' && first != '1') return "+$digits"
            }
        }
        return null
    }

    /** E.164 allows at most 15 digits; fewer than 8 is not a phone number. */
    private fun valid(candidate: String): String? {
        val digits = candidate.drop(1)
        if (!candidate.startsWith("+") || digits.length !in 8..15 || digits.startsWith("0")) return null
        return candidate
    }

    /** For display, in the groups wording.md uses: `+1 510 555 0142`. */
    fun display(e164: String): String {
        // A saved person: their handle, without the `~` the wire needs.
        if (e164.startsWith("~")) return e164.drop(1)
        if (!e164.startsWith("+")) return e164
        val d = e164.drop(1)
        if (d.length == 11 && d[0] == '1' && d.all { it.isDigit() }) {
            return "+1 ${d.substring(1, 4)} ${d.substring(4, 7)} ${d.substring(7, 11)}"
        }
        return e164
    }
}
