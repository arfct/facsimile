package com.artifact.facsimile

import android.Manifest
import android.content.Context
import android.content.pm.PackageManager
import android.net.Uri
import android.provider.ContactsContract.CommonDataKinds.Email
import android.provider.ContactsContract.CommonDataKinds.Phone
import androidx.core.content.ContextCompat
import java.text.Collator

/**
 * Reads the phone's contacts for the recipient picker, one row per number
 * that converts to E.164 and one per email address, since an address is a
 * station too. Contacts never leave the phone: only the one number or
 * address a fax is addressed to is sent.
 */
object ContactsSource {
    fun canRead(context: Context): Boolean =
        ContextCompat.checkSelfPermission(context, Manifest.permission.READ_CONTACTS) == PackageManager.PERMISSION_GRANTED

    fun recipients(context: Context, region: String?): List<Recipient> {
        if (!canRead(context)) return emptyList()
        val rows = mutableListOf<Recipient>()
        val seen = HashSet<String>()
        fun add(row: Recipient) {
            // Rows that read the same are one row: the same number saved
            // twice, or two contacts (one per account) with the same name,
            // number and label. The picker's list is keyed by Recipient.key,
            // and a key used twice crashes it.
            if (seen.add(row.key)) rows += row
        }
        read(context, Phone.CONTENT_URI, Phone.DISPLAY_NAME_PRIMARY, Phone.NUMBER, Phone.TYPE, Phone.LABEL) { name, value, type, label ->
            val number = PhoneNumber.e164(value, region) ?: return@read
            add(Recipient(name, number, Phone.getTypeLabel(context.resources, type, label)?.toString()))
        }
        read(context, Email.CONTENT_URI, Email.DISPLAY_NAME_PRIMARY, Email.ADDRESS, Email.TYPE, Email.LABEL) { name, value, type, label ->
            // address() also takes numbers; an email row holds only an address.
            val address = PhoneNumber.address(value, region)?.takeIf { PhoneNumber.isEmail(it) } ?: return@read
            add(Recipient(name, address, Email.getTypeLabel(context.resources, type, label)?.toString()))
        }
        // Numbers and addresses are read separately; sort them together by
        // name, as each query is. The sort is stable, so a contact's numbers
        // come before its addresses. Rows without a name go last.
        val collator = Collator.getInstance()
        return rows.sortedWith(compareBy<Recipient> { it.name == null }.thenComparator { a, b -> collator.compare(a.name.orEmpty(), b.name.orEmpty()) })
    }

    private fun read(
        context: Context,
        uri: Uri,
        nameColumn: String,
        valueColumn: String,
        typeColumn: String,
        labelColumn: String,
        row: (name: String?, value: String, type: Int, label: String?) -> Unit,
    ) {
        runCatching {
            context.contentResolver.query(
                uri,
                arrayOf(nameColumn, valueColumn, typeColumn, labelColumn),
                null,
                null,
                "$nameColumn COLLATE LOCALIZED ASC",
            )?.use { c ->
                val iName = c.getColumnIndexOrThrow(nameColumn)
                val iValue = c.getColumnIndexOrThrow(valueColumn)
                val iType = c.getColumnIndexOrThrow(typeColumn)
                val iLabel = c.getColumnIndexOrThrow(labelColumn)
                while (c.moveToNext()) {
                    row(c.getString(iName)?.takeIf { it.isNotBlank() }, c.getString(iValue).orEmpty(), c.getInt(iType), c.getString(iLabel))
                }
            }
        }.onFailure { logError(Tag.SHARE, "Contacts read failed ($uri): ${it.message}") }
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
