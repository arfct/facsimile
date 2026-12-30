package com.artifact.facsimile

import android.content.Context
import android.graphics.BitmapFactory
import androidx.annotation.DrawableRes
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import org.json.JSONObject

/**
 * The stickers of the sticker sheet, from `stickers/` at the root of the repo, bundled as assets at
 * build time (docs/plans/2026-12-30-draw-and-stickers.md, "The sticker files").
 */
object Stickers {
    /** One line of stickers.json. */
    data class Entry(val id: String, val name: String, val file: String, val width: Float)

    private const val DIR = "stickers"
    /** The private ones scripts/fetch-stickers.sh adds, shown in place of [DIR]'s own. */
    private const val PRIVATE = "magiccap"
    private val lock = Mutex()
    private var loaded: List<Sticker>? = null

    /** The list in the order shown. An entry with no file or no width is left out. */
    fun parse(json: String): List<Entry> {
        val list = JSONObject(json).optJSONArray("stickers") ?: return emptyList()
        return (0 until list.length()).mapNotNull { i ->
            val o = list.optJSONObject(i) ?: return@mapNotNull null
            val id = o.optString("id")
            val file = o.optString("file")
            val width = o.optDouble("width", 0.0).toFloat()
            if (id.isEmpty() || file.isEmpty() || !(width > 0)) return@mapNotNull null
            Entry(id, o.optString("name").ifEmpty { id }.uppercase(), file, width.coerceIn(PlacedSticker.MIN_WIDTH, PlacedSticker.MAX_WIDTH))
        }
    }

    /** The bundled stickers, read once. One that cannot be read is left out. */
    suspend fun load(context: Context): List<Sticker> = lock.withLock {
        loaded ?: withContext(Dispatchers.IO) { read(context) }.also { loaded = it }
    }

    private fun read(context: Context): List<Sticker> {
        val dir = if (context.assets.list(DIR).orEmpty().contains(PRIVATE)) "$DIR/$PRIVATE" else DIR
        val entries = try {
            parse(context.assets.open("$dir/stickers.json").use { it.readBytes() }.decodeToString())
        } catch (e: Exception) {
            logError(Tag.SHARE, "Could not read the stickers: ${e.message}")
            return emptyList()
        }
        return entries.mapNotNull { entry ->
            val bitmap = runCatching { context.assets.open("$dir/${entry.file}").use { BitmapFactory.decodeStream(it) } }.getOrNull()
            if (bitmap == null) {
                logError(Tag.SHARE, "Could not read sticker ${entry.id}")
                return@mapNotNull null
            }
            val argb = IntArray(bitmap.width * bitmap.height)
            bitmap.getPixels(argb, 0, bitmap.width, 0, 0, bitmap.width, bitmap.height)
            Sticker(entry.id, entry.name, entry.width, StickerArt.of(argb, bitmap.width, bitmap.height))
        }
    }
}

/** What the bar under the sheet has on its left, in order. */
enum class BarItem(val label: String, /** Shown in place of the label, which TalkBack still reads. */ @DrawableRes val icon: Int? = null) {
    PHOTOS("ADD PHOTOS"), DRAW("DRAW"), STICKERS("STICKERS"),
    THIN("PEN 1", R.drawable.ic_draw_thin), THICK("PEN 2", R.drawable.ic_draw_thick),
    WHITEOUT("WHITEOUT", R.drawable.ic_draw_whiteout), ERASER("ERASER", R.drawable.ic_draw_eraser),
    UNDO("UNDO", R.drawable.ic_draw_undo), DONE("DONE", R.drawable.ic_draw_done);

    companion object {
        /**
         * With DRAW on, its tools. Else photos, DRAW and STICKERS, with no STICKERS when there are
         * none, and UNDO once there is something to take back, as a stylus draws with DRAW off.
         */
        fun shown(drawing: Boolean, hasStickers: Boolean, canUndo: Boolean): List<BarItem> =
            if (drawing) listOf(THIN, THICK, WHITEOUT, ERASER, UNDO, DONE)
            else listOfNotNull(PHOTOS, DRAW, STICKERS.takeIf { hasStickers }, UNDO.takeIf { canUndo })
    }
}
