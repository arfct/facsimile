package com.artifact.facsimile

import java.net.UnknownHostException
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertSame
import org.junit.Assert.assertThrows
import org.junit.Test

/** Renaming a machine from the setup sheet, as RenameTests on iOS. */
class RenameTest {
    @Test fun requestIsPatchToMachinesMeWithName() {
        assertEquals("PATCH", ApiClient.RENAME_METHOD)
        assertEquals("/api/v1/machines/me", ApiClient.RENAME_PATH)
        val body = JSONObject(ApiClient.renameBody("MARGOT'S DEN").toString(Charsets.UTF_8))
        assertEquals(1, body.length())
        assertEquals("MARGOT'S DEN", body.getString("name"))
    }

    @Test fun namesAreCheckedAsTheServerDoes() {
        assertEquals("Den", RenameFailure.check("  Den\u0007 "))
        assertEquals(32, RenameFailure.check("X".repeat(32)).length)
        for (bad in listOf("", "   ", "\u0001", "X".repeat(33))) {
            assertThrows(RenameFailure.BadName::class.java) { RenameFailure.check(bad) }
        }
    }

    @Test fun serverAnswers() {
        assertSame(RenameFailure.BadName, RenameFailure.from(ApiError(400, "bad-name")))
        assertSame(RenameFailure.UnknownMachine, RenameFailure.from(ApiError(401, "unauthorized")))
        assertSame(RenameFailure.NotYet, RenameFailure.from(ApiError(404, "not-found")))
        assertSame(RenameFailure.Offline, RenameFailure.from(UnknownHostException("x")))
        assertEquals("NOT RENAMED. 500 INTERNAL", RenameFailure.from(ApiError(500, "internal")).message)
    }

    @Test fun messagesAsOnIos() {
        assertEquals("A NAME IS 1 TO 32 CHARACTERS.", RenameFailure.BadName.message)
        assertEquals("THIS MACHINE IS NOT ON THE SERVER. SET IT UP AGAIN.", RenameFailure.UnknownMachine.message)
        assertEquals("THE SERVER CANNOT RENAME MACHINES YET. TRY AGAIN LATER.", RenameFailure.NotYet.message)
        assertEquals("NO CONNECTION. TRY AGAIN WHEN THERE IS ONE.", RenameFailure.Offline.message)
    }
}
