package com.artifact.facsimile

import android.app.Activity
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.provider.ContactsContract.CommonDataKinds.Phone
import androidx.activity.result.contract.ActivityResultContract

/**
 * The recipient picker's contacts. The app holds no contacts permission: the
 * system's contact picker hands back the one phone number chosen, with read
 * access to that row only, and the app reads its number, name and label.
 * Contacts never leave the phone: only the one number a fax is addressed to
 * is sent, and a recipient's name is kept on the phone with the recent
 * recipients.
 */
object ContactsSource {
    /** Opens the system's contact picker for a phone number; the result is the picked row, or null. */
    object PickPhone : ActivityResultContract<Unit, Uri?>() {
        override fun createIntent(context: Context, input: Unit): Intent =
            Intent(Intent.ACTION_PICK, Phone.CONTENT_URI)

        override fun parseResult(resultCode: Int, intent: Intent?): Uri? =
            intent?.data?.takeIf { resultCode == Activity.RESULT_OK }
    }

    /** What a picked row is: a recipient, a number that is not a fax no., or nothing readable. */
    sealed interface Picked {
        data class Number(val recipient: Recipient) : Picked
        data class NotAFaxNumber(val name: String?, val raw: String) : Picked
        data object Unreadable : Picked
    }

    /** Reads the row the picker returned. Call off the main thread. */
    fun read(context: Context, uri: Uri, region: String?): Picked = runCatching {
        context.contentResolver.query(
            uri,
            arrayOf(Phone.DISPLAY_NAME_PRIMARY, Phone.NUMBER, Phone.TYPE, Phone.LABEL),
            null,
            null,
            null,
        )?.use { c ->
            if (!c.moveToFirst()) return@use Picked.Unreadable
            val name = c.getString(c.getColumnIndexOrThrow(Phone.DISPLAY_NAME_PRIMARY))
            val raw = c.getString(c.getColumnIndexOrThrow(Phone.NUMBER)).orEmpty()
            val type = c.getInt(c.getColumnIndexOrThrow(Phone.TYPE))
            val label = c.getString(c.getColumnIndexOrThrow(Phone.LABEL))
            picked(name, raw, region, Phone.getTypeLabel(context.resources, type, label)?.toString())
        } ?: Picked.Unreadable
    }.getOrElse {
        logError(Tag.SHARE, "Picked contact unreadable: ${it.message}")
        Picked.Unreadable
    }

    /** A picked name and number as a recipient, if the number converts to E.164. */
    fun picked(name: String?, raw: String, region: String?, label: String? = null): Picked {
        val shownName = name?.takeIf { it.isNotBlank() }
        return PhoneNumber.e164(raw, region)?.let { Picked.Number(Recipient(shownName, it, label)) }
            ?: Picked.NotAFaxNumber(shownName, raw)
    }

    /** Recipients whose name, number or email address matches [query]. */
    fun filter(list: List<Recipient>, query: String): List<Recipient> {
        val q = query.trim()
        if (q.isEmpty()) return list
        val qDigits = q.filter { it.isDigit() }
        return list.filter { r ->
            r.name.orEmpty().contains(q, ignoreCase = true) ||
                (qDigits.isNotEmpty() && r.number.contains(qDigits)) ||
                (PhoneNumber.isEmail(r.number) && r.number.contains(q, ignoreCase = true)) ||
                (r.handle != null && r.number.contains(q, ignoreCase = true))
        }
    }
}
