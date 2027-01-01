package com.artifact.facsimile

import java.io.IOException
import java.net.ConnectException
import java.net.NoRouteToHostException
import java.net.SocketTimeoutException
import java.net.UnknownHostException
import kotlin.math.ceil
import kotlin.math.max

/**
 * What can go wrong while claiming a number: asking for the code (step 1) or
 * bringing it back (step 2). The messages are the setup sheet's, the same as
 * ClaimFailure in ios/Facsimile/Claim.swift.
 */
sealed class ClaimFailure(message: String) : Exception(message) {
    object BadNumber : ClaimFailure("NOT A FAX NO. WRITE IT WITH ITS COUNTRY CODE, E.G. +1 510 555 0142.")
    object PhoneDisabled : ClaimFailure("CODES CANNOT GO TO A FAX NO. YET. WRITE AN EMAIL ADDRESS.")
    object UnsupportedDestination : ClaimFailure("CODES CANNOT BE TEXTED TO THAT FAX NO. WRITE AN EMAIL ADDRESS.")
    object BadServer : ClaimFailure("BAD SERVER ADDRESS.")
    object CodeRejected : ClaimFailure("WRONG OR EXPIRED CODE. CHECK THE TEXT, OR SEND AGAIN.")
    object TooManyTries : ClaimFailure("TOO MANY CODES ASKED FOR THIS FAX NO. TRY AGAIN IN AN HOUR.")
    object Unavailable : ClaimFailure("CODES CANNOT BE SENT NOW. TRY AGAIN LATER.")
    object Offline : ClaimFailure("NO CONNECTION. TRY AGAIN WHEN THERE IS ONE.")
    class Other(detail: String) : ClaimFailure("NOT REGISTERED. ${detail.uppercase()}")

    companion object {
        /** The server's answers (server/README.md, "Accounts") and the network's failures, as the sheet shows them. */
        fun from(e: Throwable): ClaimFailure = when (e) {
            is ClaimFailure -> e
            is ApiError -> when {
                e.status == 403 && e.body == "code-rejected" -> CodeRejected
                e.status == 400 && e.body == "bad-code" -> CodeRejected
                e.status == 400 && e.body == "bad-number" -> BadNumber
                e.status == 400 && e.body == "unsupported-destination" -> UnsupportedDestination
                e.status == 403 && e.body == "phone-disabled" -> PhoneDisabled
                e.status == 429 -> TooManyTries
                e.status == 503 -> Unavailable
                else -> Other(e.body.ifBlank { e.status.toString() })
            }
            is UnknownHostException, is ConnectException, is NoRouteToHostException, is SocketTimeoutException -> Offline
            is IOException -> Other(e.message ?: e.javaClass.simpleName)
            else -> Other(e.message ?: e.javaClass.simpleName)
        }
    }
}

/** What can go wrong renaming a machine set up already. As RenameFailure in ios/Facsimile/Claim.swift. */
sealed class RenameFailure(message: String) : Exception(message) {
    object BadName : RenameFailure("A NAME IS 1 TO $MAX_LENGTH CHARACTERS.")
    object UnknownMachine : RenameFailure("THIS MACHINE IS NOT ON THE SERVER. SET IT UP AGAIN.")
    object NotYet : RenameFailure("THE SERVER CANNOT RENAME MACHINES YET. TRY AGAIN LATER.")
    object Offline : RenameFailure(ClaimFailure.Offline.message ?: "")
    class Other(detail: String) : RenameFailure("NOT RENAMED. ${detail.uppercase()}")

    companion object {
        const val MAX_LENGTH = 32

        /** The name as the server will keep it (no control characters, trimmed), or [BadName] when empty or too long. */
        fun check(name: String): String {
            val clean = name.filter { it.code >= 0x20 && it.code != 0x7f }.trim()
            // Kotlin's length counts UTF-16 units, as the server's JavaScript does.
            if (clean.isEmpty() || clean.length > MAX_LENGTH) throw BadName
            return clean
        }

        /** The server's answers to `PATCH /api/v1/machines/me` and the network's failures, as the sheet shows them. */
        fun from(e: Throwable): RenameFailure = when (e) {
            is RenameFailure -> e
            is ApiError -> when {
                e.status == 400 && e.body == "bad-name" -> BadName
                e.status == 401 -> UnknownMachine
                // A server from before renaming.
                e.status == 404 || e.status == 405 -> NotYet
                else -> Other("${e.status} ${e.body}".trim())
            }
            else -> if (ClaimFailure.from(e) === ClaimFailure.Offline) Offline else Other(e.message ?: e.javaClass.simpleName)
        }
    }
}

/**
 * What can go wrong linking, removing or making default an address of the account
 * (docs/plans/2026-12-14-linked-numbers.md, "API"). The code and number answers read as the claim's.
 */
sealed class AccountFailure(message: String) : Exception(message) {
    object BadNumber : AccountFailure(ClaimFailure.BadNumber.message.orEmpty())
    object PhoneDisabled : AccountFailure(ClaimFailure.PhoneDisabled.message.orEmpty())
    object CodeRejected : AccountFailure(ClaimFailure.CodeRejected.message.orEmpty())
    object TooManyTries : AccountFailure(ClaimFailure.TooManyTries.message.orEmpty())
    object Unavailable : AccountFailure(ClaimFailure.Unavailable.message.orEmpty())
    object Offline : AccountFailure(ClaimFailure.Offline.message.orEmpty())
    object Unverified : AccountFailure("THIS MACHINE IS NOT VERIFIED. CLAIM ITS NUMBER AGAIN FIRST.")
    object ReviewOnly : AccountFailure("THE REVIEW ACCOUNT CANNOT LINK NUMBERS.")
    object LastNumber : AccountFailure("THE ONLY NUMBER CANNOT BE REMOVED.")
    object NotFound : AccountFailure("THAT NUMBER IS NOT ON THIS ACCOUNT.")
    object UnknownMachine : AccountFailure(RenameFailure.UnknownMachine.message.orEmpty())
    object NotYet : AccountFailure("THE SERVER CANNOT LINK NUMBERS YET. TRY AGAIN LATER.")
    class Other(detail: String) : AccountFailure("NOT CHANGED. ${detail.uppercase()}")

    companion object {
        fun from(e: Throwable): AccountFailure = when (e) {
            is AccountFailure -> e
            is ClaimFailure -> when (e) {
                ClaimFailure.BadNumber -> BadNumber
                ClaimFailure.PhoneDisabled -> PhoneDisabled
                ClaimFailure.CodeRejected -> CodeRejected
                ClaimFailure.TooManyTries -> TooManyTries
                ClaimFailure.Unavailable -> Unavailable
                ClaimFailure.Offline -> Offline
                else -> Other(e.message.orEmpty().removePrefix("NOT REGISTERED. "))
            }
            is ApiError -> when {
                e.status == 400 && e.body == "bad-number" -> BadNumber
                e.status == 400 && e.body == "bad-code" -> CodeRejected
                e.status == 403 && e.body == "code-rejected" -> CodeRejected
                e.status == 403 && e.body == "unverified" -> Unverified
                e.status == 403 && e.body == "phone-disabled" -> PhoneDisabled
                e.status == 403 && e.body == "review-only" -> ReviewOnly
                e.status == 409 && e.body == "last-number" -> LastNumber
                e.status == 404 && e.body == "not-found" -> NotFound
                e.status == 401 -> UnknownMachine
                // A server from before linked numbers.
                e.status == 404 || e.status == 405 -> NotYet
                e.status == 429 -> TooManyTries
                e.status == 503 -> Unavailable
                else -> Other("${e.status} ${e.body}".trim())
            }
            else -> if (ClaimFailure.from(e) === ClaimFailure.Offline) Offline else Other(e.message ?: e.javaClass.simpleName)
        }
    }
}

/** The CODE field: the six digits texted to the number. */
object CodeEntry {
    const val LENGTH = 6

    /** Digits only, at most six: what the field keeps of what was typed, pasted or autofilled. */
    fun clean(text: String): String = text.filter { it in '0'..'9' }.take(LENGTH)

    fun isComplete(text: String): Boolean = text.length == LENGTH && text.all { it in '0'..'9' }

    /** Under the CODE field. A number gets the code by text message; an address (which the app never names) just gets it. */
    fun sentNote(to: String): String =
        if (PhoneNumber.isEmail(to)) "SIX DIGITS, SENT TO ${to.uppercase()}."
        else "SIX DIGITS, SENT BY TEXT MESSAGE TO ${PhoneNumber.display(to)}."
}

/** SEND AGAIN waits 30 seconds after a code is sent. Times in milliseconds. */
data class ResendClock(val sentAt: Long? = null) {
    fun secondsLeft(now: Long): Int {
        val sent = sentAt ?: return 0
        return max(0, ceil((WAIT_MS - (now - sent)) / 1000.0).toInt())
    }

    fun canResend(now: Long): Boolean = secondsLeft(now) == 0

    /** The button's label: `SEND AGAIN`, or `SEND AGAIN IN 27` while it waits. */
    fun label(now: Long): String {
        val left = secondsLeft(now)
        return if (left == 0) "SEND AGAIN" else "SEND AGAIN IN $left"
    }

    companion object {
        const val WAIT_MS = 30_000L
    }
}
