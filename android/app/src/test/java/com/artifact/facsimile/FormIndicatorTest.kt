package com.artifact.facsimile

import org.junit.Assert.assertEquals
import org.junit.Test

class FormIndicatorTest {
    @Test
    fun aTapGoesToTheNearestDot() {
        // Three dots 12 apart, from 100.
        assertEquals(0, dotAt(100f, 100f, 12f, 3))
        assertEquals(0, dotAt(111.9f, 100f, 12f, 3))
        assertEquals(1, dotAt(112f, 100f, 12f, 3))
        assertEquals(2, dotAt(135f, 100f, 12f, 3))
        // Past either end is the end dot.
        assertEquals(0, dotAt(90f, 100f, 12f, 3))
        assertEquals(2, dotAt(150f, 100f, 12f, 3))
    }
}
