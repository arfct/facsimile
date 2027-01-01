package com.artifact.facsimile

import org.junit.Assert.assertEquals
import org.junit.Test

/** Setup's VERSION row. */
class BuildLineTest {
    @Test
    fun versionBuildAndCommit() {
        assertEquals("0.1 (22) · 0AEFDFC", BuildLine.of("0.1 (22)", "0aefdfc1234"))
        assertEquals("0.1 (22)", BuildLine.of("0.1 (22)", ""))
    }
}
