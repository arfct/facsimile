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
 * Publishes the recent recipients as dynamic sharing shortcuts, so the people
 * last faxed appear by name in Android's share sheet. Choosing one opens
 * [ShareActivity] with that recipient filled. The category matches the
 * share-target in res/xml/shortcuts.xml.
 */
object Shortcuts {
    const val CATEGORY = "com.artifact.facsimile.category.FAX_RECIPIENT"
    private const val PREFIX = "fax-to:"
    private const val MAX_SHARE = 4

    fun id(number: String): String = PREFIX + number

    /** The E.164 number a shortcut ID names, or null. */
    fun number(shortcutId: String?): String? =
        shortcutId?.takeIf { it.startsWith(PREFIX) }?.removePrefix(PREFIX)?.takeIf { it.startsWith("+") || it.startsWith("~") }

    fun label(r: Recipient): String = r.name?.uppercase() ?: PhoneNumber.display(r.number)

    fun publish(context: Context, recents: List<Recipient>) {
        runCatching {
            val wanted = recents.take(MAX_SHARE)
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
