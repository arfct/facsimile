package com.artifact.facsimile

/**
 * The dots the FAX sheet draws its previews at: the cover sheets and the attached photos, as
 * the default machine would print them. A printer that is the default draws at its own width
 * ([SavedPrinter.printDots]: 576 for an NT-861 or a TM-m30III, 384 for a cat printer); ON
 * SCREEN, or a default no longer in the list, draws at the machine's own width (384 unless it
 * registered another). The roll, the widget and what is sent keep the machine's width.
 */
object PreviewDots {
    /** [default] is the default machine's address, null for ON SCREEN; [machineWidth] the config's width. */
    fun of(default: String?, printers: List<SavedPrinter>, machineWidth: Int?): Int {
        val own = machineWidth?.takeIf { it > 0 } ?: PrinterRaster.WIDTH
        val printer = printers.firstOrNull { PrinterBook.isDefault(it, default) } ?: return own
        return printer.printDots
    }
}
