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
 * The stickers of the drawer: a `.stickerpack` folder, as Xcode has it for Messages, from
 * `stickers/` at the root of the repo, bundled as assets at build time
 * (docs/plans/2026-12-30-draw-and-stickers.md, "The sticker files").
 */
object Stickers {
    /**
     * One sticker of a pack: its picture's path in the pack, and the picture's size in pixels, 0
     * when the pack does not give it. The size is ours: Xcode and Messages pass over it.
     */
    data class Entry(val id: String, val name: String, val file: String, val width: Int = 0, val height: Int = 0)

    private const val DIR = "stickers"
    private const val PUBLIC = "facsimile.stickerpack"
    /** The private one scripts/fetch-stickers.sh adds, shown in place of [PUBLIC]. */
    private const val PRIVATE = "magiccap.stickerpack"
    private const val CONTENTS = "Contents.json"
    /** A picture's pixels for the sheet's whole width. */
    const val SHEET_PIXELS = 3072f
    private val lock = Mutex()
    private var loaded: List<Sticker>? = null

    /** Which of the packs in the stickers folder is shown. */
    fun pack(folders: Collection<String>): String = if (PRIVATE in folders) PRIVATE else PUBLIC

    /** A pack's stickers in the order shown, [read] giving a file's text. One that cannot be read is left out. */
    fun parse(read: (String) -> String): List<Entry> {
        val list = JSONObject(read(CONTENTS)).optJSONArray("stickers") ?: return emptyList()
        return (0 until list.length()).mapNotNull { i ->
            val folder = list.optJSONObject(i)?.optString("filename").orEmpty()
            if (folder.isEmpty()) return@mapNotNull null
            val properties = runCatching { JSONObject(read("$folder/$CONTENTS")).optJSONObject("properties") }.getOrNull()
            val file = properties?.optString("filename").orEmpty()
            if (file.isEmpty()) return@mapNotNull null
            val id = folder.substringBeforeLast('.')
            Entry(id, properties?.optString("accessibility-label").orEmpty().ifEmpty { id }.uppercase(), "$folder/$file", properties?.optInt("width") ?: 0, properties?.optInt("height") ?: 0)
        }
    }

    /** How wide a picture [pixels] across is put on, in sheet widths. */
    fun width(pixels: Int): Float = (pixels / SHEET_PIXELS).coerceIn(PlacedSticker.MIN_WIDTH, PlacedSticker.MAX_WIDTH)

    /** The bundled stickers, listed once. Each picture is read when it is first shown. */
    suspend fun load(context: Context): List<Sticker> = lock.withLock {
        loaded ?: withContext(Dispatchers.IO) { read(context.applicationContext) }.also { loaded = it }
    }

    private fun read(context: Context): List<Sticker> {
        val dir = "$DIR/${pack(context.assets.list(DIR).orEmpty().toList())}"
        val entries = try {
            parse { file -> context.assets.open("$dir/$file").use { it.readBytes() }.decodeToString() }
        } catch (e: Exception) {
            logError(Tag.SHARE, "Could not read the stickers: ${e.message}")
            return emptyList()
        }
        return entries.mapNotNull { entry ->
            var (width, height) = entry.width to entry.height
            if (width <= 0 || height <= 0) {
                val size = BitmapFactory.Options().apply { inJustDecodeBounds = true }
                runCatching { context.assets.open("$dir/${entry.file}").use { BitmapFactory.decodeStream(it, null, size) } }
                width = size.outWidth
                height = size.outHeight
            }
            if (width <= 0 || height <= 0) {
                logError(Tag.SHARE, "Could not read sticker ${entry.id}")
                return@mapNotNull null
            }
            Sticker(entry.id, entry.name, width(width), height.toFloat() / width) { art(context, "$dir/${entry.file}") }
        }
    }

    /** One at a time: a picture is megabytes before it is reduced. */
    @Synchronized
    private fun art(context: Context, path: String): StickerArt {
        val bitmap = runCatching { context.assets.open(path).use { BitmapFactory.decodeStream(it) } }.getOrNull()
        if (bitmap == null) {
            logError(Tag.SHARE, "Could not read $path")
            return StickerArt(1, 1, byteArrayOf(StickerArt.CLEAR))
        }
        val argb = IntArray(bitmap.width * bitmap.height)
        bitmap.getPixels(argb, 0, bitmap.width, 0, 0, bitmap.width, bitmap.height)
        val art = StickerArt.reduced(argb, bitmap.width, bitmap.height)
        bitmap.recycle()
        return art
    }
}

/** What the bar under the sheet has on its left, in order. */
enum class BarItem(val label: String, /** Shown in place of the label, which TalkBack still reads. */ @DrawableRes val icon: Int? = null) {
    PHOTOS("ADD PHOTOS"), DRAW("DRAW"), STICKERS("STICKERS"),
    THIN("PEN 1", R.drawable.ic_draw_thin), THICK("PEN 2", R.drawable.ic_draw_thick),
    WHITEOUT("WHITEOUT", R.drawable.ic_draw_whiteout),
    UNDO("UNDO", R.drawable.ic_draw_undo), DONE("DONE", R.drawable.ic_draw_done);

    companion object {
        /**
         * With DRAW on, its tools. Else photos, DRAW and STICKERS, with no STICKERS when there are
         * none, and UNDO once there is something to take back, as a stylus draws with DRAW off.
         */
        fun shown(drawing: Boolean, hasStickers: Boolean, canUndo: Boolean): List<BarItem> =
            if (drawing) listOf(THIN, THICK, WHITEOUT, UNDO, DONE)
            else listOfNotNull(PHOTOS, DRAW, STICKERS.takeIf { hasStickers }, UNDO.takeIf { canUndo })
    }
}
