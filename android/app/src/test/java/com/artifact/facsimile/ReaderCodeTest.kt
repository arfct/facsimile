package com.artifact.facsimile

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class ReaderCodeTest {
    @Test fun normalizes() {
        assertEquals("ABCDEFGH", ReaderCode.normalize("ABCD-EFGH"))
        assertEquals("ABCDEFGH", ReaderCode.normalize("abcd-efgh"))
        assertEquals("ABCDEFGH", ReaderCode.normalize(" ab cd - ef gh "))
        assertEquals("ABCDEFGH", ReaderCode.normalize("ABCDEFGH"))
        assertEquals("Z2345678", ReaderCode.normalize("z234--5678"))
        assertEquals("ABCD9EFG", ReaderCode.normalize("abcd\t9efg"))
    }

    @Test fun notCodes() {
        assertNull(ReaderCode.normalize(null))
        assertNull(ReaderCode.normalize(""))
        assertNull(ReaderCode.normalize("ABCD-EFG")) // 7
        assertNull(ReaderCode.normalize("ABCD-EFGHJ")) // 9
        // Not in the alphabet: I, O, 0, 1.
        assertNull(ReaderCode.normalize("ABCD-EFGI"))
        assertNull(ReaderCode.normalize("ABCD-EFGO"))
        assertNull(ReaderCode.normalize("ABCD-EFG0"))
        assertNull(ReaderCode.normalize("ABCD-EFG1"))
        assertNull(ReaderCode.normalize("ABCD_EFGH"))
        assertNull(ReaderCode.normalize("ABCD.EFGH"))
        assertNull(ReaderCode.normalize("ÄBCD-EFGH"))
    }

    @Test fun alphabet() {
        assertEquals(32, ReaderCode.ALPHABET.length)
        assertEquals(32, ReaderCode.ALPHABET.toSet().size)
        assertEquals(ReaderCode.ALPHABET.take(8), ReaderCode.normalize(ReaderCode.ALPHABET.take(8).lowercase()))
    }

    @Test fun displays() {
        assertEquals("ABCD-EFGH", ReaderCode.display("ABCDEFGH"))
    }

    @Test fun links() {
        assertEquals("ABCDEFGH", ReaderCode.parseLink("https://facsimile.fyi/r/ABCD-EFGH"))
        assertEquals("ABCDEFGH", ReaderCode.parseLink("https://facsimile.fyi/r/abcd-efgh/"))
        assertEquals("ABCDEFGH", ReaderCode.parseLink("https://FACSIMILE.FYI/R/ABCDEFGH"))
        assertEquals("ABCDEFGH", ReaderCode.parseLink("https://facsimile.fyi/r/ABCD-EFGH?x=1#y"))
        assertEquals("ABCDEFGH", ReaderCode.parseLink("https://facsimile.fyi/r/ABCD%20EFGH"))
        assertEquals("ABCDEFGH", ReaderCode.parseLink("facsimile://r/ABCD-EFGH"))
        assertEquals("ABCDEFGH", ReaderCode.parseLink("FACSIMILE://R/abcdefgh"))
        assertEquals("ABCDEFGH", ReaderCode.parseLink("  facsimile://r/ABCD-EFGH  "))
    }

    @Test fun notLinks() {
        assertNull(ReaderCode.parseLink(null))
        assertNull(ReaderCode.parseLink(""))
        assertNull(ReaderCode.parseLink("facsimile.fyi/r/ABCD-EFGH"))
        assertNull(ReaderCode.parseLink("http://facsimile.fyi/r/ABCD-EFGH"))
        assertNull(ReaderCode.parseLink("https://example.com/r/ABCD-EFGH"))
        assertNull(ReaderCode.parseLink("https://facsimile.fyi.evil.com/r/ABCD-EFGH"))
        assertNull(ReaderCode.parseLink("https://facsimile.fyi/r/"))
        assertNull(ReaderCode.parseLink("https://facsimile.fyi/r/ABCD-EFG1"))
        assertNull(ReaderCode.parseLink("https://facsimile.fyi/r/ABCD-EFGH/extra"))
        assertNull(ReaderCode.parseLink("https://facsimile.fyi/rr/ABCD-EFGH"))
        assertNull(ReaderCode.parseLink("https://facsimile.fyi/to/7K3M9QXA2F"))
        assertNull(ReaderCode.parseLink("facsimile://to/ABCD-EFGH"))
        assertNull(ReaderCode.parseLink("facsimile://r"))
    }

    @Test fun personLinksAreNotPairingLinks() {
        assertNull(DeepLink.parse("https://facsimile.fyi/r/ABCD-EFGH"))
        assertNull(DeepLink.parse("facsimile://r/ABCD-EFGH"))
    }
}
