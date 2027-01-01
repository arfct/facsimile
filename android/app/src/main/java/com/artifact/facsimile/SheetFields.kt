package com.artifact.facsimile

import org.json.JSONObject
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt

/**
 * Where a drawn sheet's editable parts are, in the sheet's own dots from its
 * top left: the message, the RE line, the check boxes and the recipient. The
 * FAX sheet lays its inline fields over the drawn form from these. The
 * renderer page reports them ([PROBE]) after it has drawn a form with an
 * blank message and a blank RE line. The same as ios/ShareUI/SheetFields.swift.
 */
data class SheetFields(
    val width: Double,
    val height: Double,
    val message: Slot? = null,
    /**
     * Blank space under the message that the message fills before the sheet
     * grows (a box with a minimum height), in dots.
     */
    val slack: Double = 0.0,
    val re: Slot? = null,
    val checks: List<Check> = emptyList(),
    /** Each place the recipient's name or number prints. */
    val to: List<Box> = emptyList(),
) {
    data class Box(val x: Double, val y: Double, val w: Double, val h: Double) {
        val maxY: Double get() = y + h
    }

    /** How a slot's text is set, from the page's computed style. */
    data class TextStyle(
        /** Font size and line height in dots. */
        val size: Double,
        val line: Double,
        val weight: Int,
        /** Roboto Mono; otherwise Roboto Flex. */
        val mono: Boolean,
        /** White text, on a black band. */
        val white: Boolean,
        /** `left`, `center` or `right`. */
        val align: String,
        val upper: Boolean,
        /** The size in whole dots when the slot is set in Integer Roboto Flex; then [size] is that number and the drawing is the one for that grid. */
        val pixel: Int? = null,
    )

    data class Slot(val box: Box, val style: TextStyle)

    data class Check(val name: String, val label: String, val box: Box, val on: Boolean)

    enum class Part { TOP, BOTTOM }

    /** The row the sheet is cut at: everything above stays above the message. */
    val cut: Double get() = min(max(0.0, message?.box?.y ?: height), height)

    /**
     * The first row drawn under the message when the content typed and
     * attached is [content] dots tall: the drawn (blank) message is skipped,
     * and so is as much of the slack as the content past it has filled.
     */
    fun resume(content: Double): Double {
        val m = message ?: return height
        return min(height, m.box.maxY + min(max(0.0, slack), max(0.0, content - m.box.h)))
    }

    /** The sheet's height with [content] dots of message and photos in it. */
    fun height(content: Double): Double = cut + max(0.0, content) + (height - resume(content))

    /**
     * Which side of the message [box] is on, and its top within that part.
     * A box under the message moves down with the content.
     */
    fun place(box: Box): Pair<Part, Double> {
        val m = message
        if (m == null || box.y < m.box.maxY || box.y < cut) return Part.TOP to box.y
        return Part.BOTTOM to box.y - m.box.maxY
    }

    companion object {
        /** The whole-dot sizes Integer Roboto Flex has a drawing for. */
        val pixelSizes = 7..26

        /** Sizes agreed per head where they differ from the rule, by board size. */
        val pixelAgreed = mapOf(576 to mapOf(13 to 20))

        /**
         * A role's size at a head [dots] wide: its size on the 384-dot board
         * scaled to the head, rounded down to a whole dot, within the sizes the
         * font has. As render.js `pixelSize` and `pixelSizes`.
         */
        fun pixelSize(board: Int, dots: Int): Int {
            pixelAgreed[dots]?.get(board)?.let { return it }
            val px = kotlin.math.floor(board * dots / 384.0 + 1e-9).toInt()
            return px.coerceIn(pixelSizes.first, pixelSizes.last)
        }

        /** The message as every sheet's base stylesheet sets it: Integer Roboto Flex Regular 13 on 20. */
        val messageStyle = TextStyle(size = 13.0, line = 20.0, weight = 400, mono = false, white = false, align = "left", upper = false, pixel = 13)

        /** An RE line in a sheet with no form: the message's `h1`, Roboto Flex 20 on 24. */
        val headingStyle = TextStyle(size = 20.0, line = 24.0, weight = 800, mono = false, white = false, align = "left", upper = true)

        /**
         * The gap under that `h1`, and around each photo, in dots on the 384-dot board. The `h1`
         * has a margin of 12, but the message under it has one of 20, and the larger prints.
         */
        const val HEADING_GAP = 20.0
        const val PHOTO_GAP = 20.0

        /**
         * The `h1` at a head [dots] wide: its size scaled, its line rounded to a whole dot, as
         * base.css sets `.message h1`.
         */
        fun heading(dots: Int): TextStyle {
            val d = dots / 384.0
            return headingStyle.copy(size = headingStyle.size * d, line = (headingStyle.line * d).roundToInt().toDouble())
        }

        /** The gap under the `h1` at a head [dots] wide, a whole number of dots. */
        fun headingGap(dots: Int): Double = (HEADING_GAP * dots / 384.0).roundToInt().toDouble()

        /** The gap around each photo at a head [dots] wide, a whole number of dots. */
        fun photoGap(dots: Int): Double = (PHOTO_GAP * dots / 384.0).roundToInt().toDouble()

        /**
         * The bare sheet of a self send: the content alone inside the sheet's
         * padding (12 above, 8 at the sides, 20 below), for a machine [dots] wide.
         */
        fun bare(dots: Int = 384): SheetFields {
            val d = dots / 384.0
            val top = (12 * d).roundToInt().toDouble()
            val side = (8 * d).roundToInt().toDouble()
            val bottom = (20 * d).roundToInt().toDouble()
            val px = pixelSize(messageStyle.pixel!!, dots)
            val style = messageStyle.copy(size = px.toDouble(), line = (messageStyle.line * d).roundToInt().toDouble(), pixel = px)
            return SheetFields(
                width = dots.toDouble(),
                height = top + bottom,
                message = Slot(Box(side, top, dots - side * 2, 0.0), style),
            )
        }

        /** Reads what [PROBE] returned; null when it is not a sheet. */
        fun decode(json: String?): SheetFields? = try {
            val o = JSONObject(json ?: return null)
            val checks = o.optJSONArray("checks")
            val to = o.optJSONArray("to")
            SheetFields(
                width = o.getDouble("width"),
                height = o.getDouble("height"),
                message = o.optJSONObject("message")?.let(::slot),
                slack = o.optDouble("slack", 0.0),
                re = o.optJSONObject("re")?.let(::slot),
                checks = List(checks?.length() ?: 0) { i ->
                    val c = checks!!.getJSONObject(i)
                    Check(c.getString("name"), c.optString("label"), box(c.getJSONObject("box")), c.optBoolean("on"))
                },
                to = List(to?.length() ?: 0) { i -> box(to!!.getJSONObject(i)) },
            )
        } catch (e: Exception) {
            null
        }

        private fun box(o: JSONObject) = Box(o.getDouble("x"), o.getDouble("y"), o.getDouble("w"), o.getDouble("h"))

        private fun slot(o: JSONObject): Slot {
            val s = o.getJSONObject("style")
            return Slot(
                box(o.getJSONObject("box")),
                TextStyle(
                    size = s.getDouble("size"),
                    line = s.getDouble("line"),
                    weight = s.optInt("weight", 400),
                    mono = s.optBoolean("mono", true),
                    white = s.optBoolean("white"),
                    align = s.optString("align", "left"),
                    upper = s.optBoolean("upper"),
                    pixel = s.optInt("pixel", 0).takeIf { it > 0 },
                ),
            )
        }

        /**
         * An expression run in the renderer page after `render()`: the slots
         * of the sheet just drawn. An RE slot in a row is given the row's
         * free width, and reads from the right when the row pushes its value
         * there.
         */
        val PROBE = """
            (function () {
              const sheet = document.getElementById("sheet");
              const box = (r) => ({ x: r.left, y: r.top, w: r.width, h: r.height });
              const style = (el) => {
                const s = getComputedStyle(el);
                const size = parseFloat(s.fontSize) || 13;
                return {
                  size, line: parseFloat(s.lineHeight) || size * 1.2,
                  weight: parseInt(s.fontWeight, 10) || 400,
                  mono: /mono/i.test(s.fontFamily),
                  pixel: /Integer Roboto Flex(?! Compact)/.test(s.fontFamily) ? Math.round(size) : undefined,
                  white: /^rgba?\(\s*255,\s*255,\s*255/.test(s.color),
                  align: ["center", "right", "end"].includes(s.textAlign) ? (s.textAlign === "center" ? "center" : "right") : "left",
                  upper: s.textTransform === "uppercase",
                };
              };
              const inner = (el) => {
                const r = el.getBoundingClientRect(), s = getComputedStyle(el);
                return {
                  left: r.left + parseFloat(s.borderLeftWidth) + parseFloat(s.paddingLeft),
                  right: r.right - parseFloat(s.borderRightWidth) - parseFloat(s.paddingRight),
                  bottom: r.bottom - parseFloat(s.borderBottomWidth) - parseFloat(s.paddingBottom),
                };
              };
              const out = { width: sheet.clientWidth, height: Math.ceil(sheet.getBoundingClientRect().height), slack: 0, checks: [], to: [] };
              const m = sheet.querySelector('[data-slot="message"]');
              if (m) {
                const r = m.getBoundingClientRect();
                out.message = { box: box(r), style: style(m) };
                const p = m.parentElement;
                if (p && p !== sheet && parseFloat(getComputedStyle(p).minHeight) > 0) out.slack = Math.max(0, inner(p).bottom - r.bottom);
              }
              const re = sheet.querySelector('[data-slot="re"]');
              if (re) {
                const r = re.getBoundingClientRect(), st = style(re);
                const p = re.parentElement, ps = getComputedStyle(p);
                let b = box(r);
                if (ps.display === "flex" && !ps.flexDirection.startsWith("column")) {
                  const edge = inner(p), prev = re.previousElementSibling;
                  const left = prev ? prev.getBoundingClientRect().right + (parseFloat(ps.columnGap) || 0) : edge.left;
                  b = { x: left, y: r.top, w: Math.max(0, edge.right - left), h: r.height };
                  if (ps.justifyContent === "space-between" && prev) st.align = "right";
                }
                out.re = { box: b, style: st };
              }
              for (const c of sheet.querySelectorAll("[data-check]")) {
                out.checks.push({ name: c.getAttribute("data-check"), label: c.textContent.trim().toUpperCase(),
                  box: box(c.getBoundingClientRect()), on: c.classList.contains("on") });
              }
              for (const t of sheet.querySelectorAll('[data-text*="{to."], [data-fit*="{to."]')) {
                out.to.push(box((t.closest(".field, .trow, .row, .cell") || t).getBoundingClientRect()));
              }
              return out;
            })()
        """.trimIndent()
    }
}
