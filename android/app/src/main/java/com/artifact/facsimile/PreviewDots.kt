package com.artifact.facsimile

/**
 * The dots across a sheet as the phone shows it. A resolution is named for its scale of the
 * 192-unit sheet (docs/design/cover-sheets.md, "Units and scale"): SD is 2x and HD is 3x. LD, 1x,
 * is not shown on a phone. What is sent and what a printer prints do not follow it.
 */
object PreviewDots {
    const val SD = 384
    const val HD = 576

    /** [hd]: the HD PREVIEWS setting. */
    fun of(hd: Boolean): Int = if (hd) HD else SD
}
