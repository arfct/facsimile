package com.artifact.facsimile

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class ModelNameTest {
    @Test fun advertisedNamesGetMakerAndModel() {
        assertEquals("NETUM NT-861", PrinterProfile.modelName("TM-m30III"))
        assertEquals("NETUM NT-861", PrinterProfile.modelName("NT-861"))
        assertEquals("NETUM NT-861", PrinterProfile.modelName("NETUM-BT"))
        assertEquals("PHOMEMO M02 PRO", PrinterProfile.modelName("M02 Pro"))
        assertEquals("PHOMEMO M02S", PrinterProfile.modelName("M02S"))
        assertEquals("PHOMEMO M02X", PrinterProfile.modelName("M02X"))
        assertEquals("PHOMEMO M02", PrinterProfile.modelName("M02"))
        assertEquals("PHOMEMO T02", PrinterProfile.modelName("T02"))
    }

    @Test fun otherNamesShowAsTheyAre() {
        assertNull(PrinterProfile.modelName("P1-85F9"))
        assertNull(PrinterProfile.modelName("Stone Printer"))
        assertNull(PrinterProfile.modelName("ESC/POS PRINTER"))
        assertNull(PrinterProfile.modelName(null))
        assertEquals("P1-85F9", SavedPrinter("a", "P1-85F9", PrinterTransport.LE).displayName)
        assertEquals("NETUM NT-861", SavedPrinter("a", "TM-m30III", PrinterTransport.LE).displayName)
        // The saved name stays the advertised one: the profile is matched from it.
        assertEquals("TM-m30III", SavedPrinter("a", "TM-m30III", PrinterTransport.LE).name)
    }
}
