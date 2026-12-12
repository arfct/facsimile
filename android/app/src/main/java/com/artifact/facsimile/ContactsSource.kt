package com.artifact.facsimile

import android.Manifest
import android.content.Context
import android.content.pm.PackageManager
import android.provider.ContactsContract
import androidx.core.content.ContextCompat

/**
 * Reads the phone's contacts for the recipient picker, one row per number
 * that converts to E.164. Contacts never leave the phone: only the one number
 * a fax is addressed to is sent.
 */
object ContactsSource {
    fun canRead(context: Context): Boolean =
        ContextCompat.checkSelfPermission(context, Manifest.permission.READ_CONTACTS) == PackageManager.PERMISSION_GRANTED

    fun recipients(context: Context, region: String?): List<Recipient> {
        if (!canRead(context)) return emptyList()
        val rows = mutableListOf<Recipient>()
        val seen = HashSet<String>()
        val projection = arrayOf(
            ContactsContract.CommonDataKinds.Phone.CONTACT_ID,
            ContactsContract.CommonDataKinds.Phone.DISPLAY_NAME_PRIMARY,
            ContactsContract.CommonDataKinds.Phone.NUMBER,
            ContactsContract.CommonDataKinds.Phone.TYPE,
            ContactsContract.CommonDataKinds.Phone.LABEL,
        )
        runCatching {
            context.contentResolver.query(
                ContactsContract.CommonDataKinds.Phone.CONTENT_URI,
                projection,
                null,
                null,
                "${ContactsContract.CommonDataKinds.Phone.DISPLAY_NAME_PRIMARY} COLLATE LOCALIZED ASC",
            )?.use { c ->
                val iId = c.getColumnIndexOrThrow(ContactsContract.CommonDataKinds.Phone.CONTACT_ID)
                val iName = c.getColumnIndexOrThrow(ContactsContract.CommonDataKinds.Phone.DISPLAY_NAME_PRIMARY)
                val iNumber = c.getColumnIndexOrThrow(ContactsContract.CommonDataKinds.Phone.NUMBER)
                val iType = c.getColumnIndexOrThrow(ContactsContract.CommonDataKinds.Phone.TYPE)
                val iLabel = c.getColumnIndexOrThrow(ContactsContract.CommonDataKinds.Phone.LABEL)
                while (c.moveToNext()) {
                    val number = PhoneNumber.e164(c.getString(iNumber).orEmpty(), region) ?: continue
                    // The same number saved twice on one contact is one row.
                    if (!seen.add("${c.getLong(iId)}|$number")) continue
                    val label = ContactsContract.CommonDataKinds.Phone.getTypeLabel(
                        context.resources,
                        c.getInt(iType),
                        c.getString(iLabel),
                    )?.toString()
                    rows += Recipient(c.getString(iName)?.takeIf { it.isNotBlank() }, number, label)
                }
            }
        }.onFailure { logError(Tag.SHARE, "Contacts read failed: ${it.message}") }
        return rows
    }

    /** Recipients whose name or number matches [query]. */
    fun filter(list: List<Recipient>, query: String): List<Recipient> {
        val q = query.trim()
        if (q.isEmpty()) return list
        val qDigits = q.filter { it.isDigit() }
        return list.filter { r ->
            r.name.orEmpty().contains(q, ignoreCase = true) || (qDigits.isNotEmpty() && r.number.contains(qDigits))
        }
    }
}
