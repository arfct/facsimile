package com.artifact.facsimile

import android.content.Context
import android.content.Intent
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.graphics.Typeface
import androidx.core.app.Person
import androidx.core.content.pm.ShortcutInfoCompat
import androidx.core.content.pm.ShortcutManagerCompat
import androidx.core.graphics.drawable.IconCompat

/**
 * Publishes MYSELF and the recent recipients as dynamic sharing shortcuts, so
 * this machine and the people last faxed appear by name in Android's share
 * sheet. Choosing one opens [ShareActivity] with that recipient filled. The
 * category matches the share-target in res/xml/shortcuts.xml. MYSELF ranks
 * first: a fax to it prints the content alone, on this account's machines.
 */
object Shortcuts {
    const val CATEGORY = "com.artifact.facsimile.category.FAX_RECIPIENT"
    private const val PREFIX = "fax-to:"
    private const val MAX_SHARE = 4

    fun id(number: String): String = PREFIX + number

    /** The address a shortcut ID names (an E.164 number, an email address or `~HANDLE`), or null. */
    fun number(shortcutId: String?): String? =
        shortcutId?.takeIf { it.startsWith(PREFIX) }?.removePrefix(PREFIX)
            ?.takeIf { it.startsWith("+") || it.startsWith("~") || it.contains("@") }

    fun label(r: Recipient): String = r.name?.uppercase() ?: PhoneNumber.display(r.number)

    /** The shortcuts wanted, best first: MYSELF for [own], then [recents] without it. */
    fun wanted(recents: List<Recipient>, own: String?): List<Recipient> {
        val me = own?.takeIf { it.isNotEmpty() }?.let { Recipient(Recipient.MYSELF_NAME, it) }
        return (listOfNotNull(me) + recents.filter { it.number != own }).take(MAX_SHARE)
    }

    fun publish(context: Context, recents: List<Recipient>, own: String? = null) {
        runCatching {
            val wanted = wanted(recents, own)
            val keep = wanted.map { id(it.number) }.toSet()
            val stale = ShortcutManagerCompat.getDynamicShortcuts(context).map { it.id }.filter { it.startsWith(PREFIX) && it !in keep }
            if (stale.isNotEmpty()) ShortcutManagerCompat.removeDynamicShortcuts(context, stale)
            // Push oldest first so the newest ends with the highest rank.
            wanted.withIndex().reversed().forEach { (rank, r) ->
                val person = Person.Builder()
                    .setName(label(r))
                    .setKey(r.number)
                    .setImportant(true)
                    .build()
                val intent = Intent(context, ShareActivity::class.java)
                    .setAction(Intent.ACTION_SEND)
                    .setType("text/plain")
                    .putExtra(ShareActivity.EXTRA_TO, r.number)
                val shortcut = ShortcutInfoCompat.Builder(context, id(r.number))
                    .setShortLabel(label(r))
                    .setLongLabel(label(r))
                    .setIcon(IconCompat.createWithAdaptiveBitmap(initials(label(r))))
                    .setPerson(person)
                    .setLongLived(true)
                    .setCategories(setOf(CATEGORY))
                    .setIntent(intent)
                    .setRank(rank)
                    .build()
                ShortcutManagerCompat.pushDynamicShortcut(context, shortcut)
            }
            logInfo(Tag.SHARE, "Published ${wanted.size} share shortcuts")
        }.onFailure { logError(Tag.SHARE, "Could not publish shortcuts: ${it.message}") }
    }

    /** A paper-white tile with the recipient's initials, as an adaptive icon (108 dp grid). */
    private fun initials(label: String): Bitmap {
        val size = 216
        val bitmap = Bitmap.createBitmap(size, size, Bitmap.Config.ARGB_8888)
        val canvas = Canvas(bitmap)
        canvas.drawColor(Color.WHITE)
        val letters = label.split(' ', '-').filter { it.isNotEmpty() && it[0].isLetterOrDigit() }
            .take(2).joinToString("") { it.take(1) }.ifEmpty { "#" }
        val paint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            color = Color.BLACK
            textSize = 64f
            typeface = Typeface.create(Typeface.MONOSPACE, Typeface.BOLD)
            textAlign = Paint.Align.CENTER
        }
        val y = size / 2f - (paint.descent() + paint.ascent()) / 2f
        canvas.drawText(letters, size / 2f, y, paint)
        return bitmap
    }
}
