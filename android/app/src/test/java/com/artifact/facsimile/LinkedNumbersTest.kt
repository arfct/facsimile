package com.artifact.facsimile

import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertSame
import org.junit.Assert.assertTrue
import org.junit.Test

/** Linked numbers (docs/plans/2026-12-14-linked-numbers.md): the account, the FROM it gives, and old configs. */
class LinkedNumbersTest {
    private val phone = "+1510555" + "0142"
    private val answer = """
        {
          "sendFrom": "margot@example.com",
          "numbers": [
            { "number": "margot@example.com", "handle": "7K3M9QXA2F", "default": true },
            { "number": "$phone", "handle": "Q4N8T2VB6R", "default": false }
          ]
        }
    """.trimIndent()

    private fun config(account: Account? = null) =
        MachineConfig("https://facsimile.fyi", "Margot", phone, "m1", "t1", handle = "Q4N8T2VB6R", account = account)

    @Test fun parsesTheAccount() {
        val a = Account.parse(answer)!!
        assertEquals("margot@example.com", a.sendFrom)
        assertEquals(listOf("margot@example.com", phone), a.numbers.map { it.number })
        assertEquals(listOf("7K3M9QXA2F", "Q4N8T2VB6R"), a.numbers.map { it.handle })
        assertEquals(listOf(true, false), a.numbers.map { it.isDefault })
        assertEquals("7K3M9QXA2F", a.sender?.handle)
    }

    @Test fun sendFromWinsOverTheDefaultFlags() {
        val a = Account.parse("""{"sendFrom":"$phone","numbers":[{"number":"a@b.co","default":true},{"number":"$phone"}]}""")!!
        assertEquals(phone, a.sendFrom)
        assertEquals(listOf(false, true), a.numbers.map { it.isDefault })
        assertNull(a.numbers[0].handle)
    }

    @Test fun anAnswerWithoutNumbersIsNoAccount() {
        assertNull(Account.parse("""{"id":"m1","token":"t1"}"""))
        assertNull(Account.parse("""{"sendFrom":"a@b.co","numbers":[]}"""))
        assertNull(Account.parse("not json"))
        assertNull(Account.parse(null))
    }

    @Test fun roundTripsAsSaved() {
        val a = Account.parse(answer)!!
        assertEquals(a, Account.parse(a.toJson().toString()))
    }

    @Test fun claimAnswerCarriesTheAccount() {
        val o = JSONObject(answer).put("id", "m1").put("token", "t1")
        assertEquals("margot@example.com", Account.fromJson(o)?.sendFrom)
    }

    @Test fun faxesGoOutFromTheDefault() {
        val c = config(Account.parse(answer))
        assertEquals("margot@example.com", c.fromNumber)
        assertEquals("7K3M9QXA2F", c.fromHandle)
        val party = c.fromParty()
        assertEquals("MARGOT", party.name)
        assertEquals(SentStatus.mask("margot@example.com"), party.number)
        assertEquals("7K3M9QXA2F", party.handle)
    }

    @Test fun withoutTheAccountFaxesGoOutFromTheNumberClaimed() {
        val c = config()
        assertEquals(phone, c.fromNumber)
        assertEquals("Q4N8T2VB6R", c.fromHandle)
        assertEquals(SentStatus.mask(phone), c.fromParty().number)
    }

    @Test fun coverSheetFromUsesTheDefault() {
        val input = CoverInput.of(null, config(Account.parse(answer)))
        assertEquals(SentStatus.mask("margot@example.com"), input.fromNumber)
        assertEquals("7K3M9QXA2F", input.fromHandle)
    }

    @Test fun loadsASavedConfigWithoutTheAccount() {
        val saved = mapOf("server" to "https://facsimile.fyi", "name" to "MARGOT", "number" to phone, "machineId" to "m1", "token" to "sealed", "handle" to "Q4N8T2VB6R")
        val c = MachineConfig.restore(get = { saved[it] }, open = { if (it == "sealed") "t1" else null })!!
        assertNull(c.account)
        assertEquals("t1", c.token)
        assertTrue(c.isRegistered)
        assertEquals(phone, c.fromNumber)
        assertEquals("Q4N8T2VB6R", c.fromHandle)
        assertEquals(listOf(LinkedNumber(phone, "Q4N8T2VB6R", true)), Numbers.shown(c))
        assertFalse(Numbers.canRemove(c))
    }

    @Test fun loadsASavedConfigWithTheAccount() {
        val saved = mapOf("server" to "https://facsimile.fyi", "number" to phone, "account" to Account.parse(answer)!!.toJson().toString())
        val c = MachineConfig.restore(get = { saved[it] })!!
        assertEquals("margot@example.com", c.account?.sendFrom)
        assertTrue(Numbers.canRemove(c))
        assertNull(MachineConfig.restore(get = { null }))
    }

    @Test fun localChangesFollowTheServerRules() {
        val a = Account.parse(answer)!!
        assertEquals(phone, a.makingDefault(phone).sendFrom)
        assertEquals(listOf(false, true), a.makingDefault(phone).numbers.map { it.isDefault })
        val removed = a.removing("margot@example.com")
        assertEquals(phone, removed.sendFrom)
        assertEquals(listOf(true), removed.numbers.map { it.isDefault })
        assertSame(removed, removed.removing(phone))
        assertEquals(3, a.adding("pat@example.com", null).numbers.size)
        assertEquals(2, a.adding(phone, null).numbers.size)
    }

    @Test fun numberPathIsEncoded() {
        assertEquals("/api/v1/account/numbers/%2B15105550142", ApiClient.numberPath(phone))
        assertEquals("/api/v1/account/numbers/margot%40example.com", ApiClient.numberPath("margot@example.com"))
    }

    @Test fun serverAnswersReadAsMessages() {
        assertSame(AccountFailure.LastNumber, AccountFailure.from(ApiError(409, "last-number")))
        assertSame(AccountFailure.NotFound, AccountFailure.from(ApiError(404, "not-found")))
        assertSame(AccountFailure.NotYet, AccountFailure.from(ApiError(404, "Not Found")))
        assertSame(AccountFailure.CodeRejected, AccountFailure.from(ApiError(403, "code-rejected")))
        assertSame(AccountFailure.CodeRejected, AccountFailure.from(ApiError(400, "bad-code")))
        assertSame(AccountFailure.BadNumber, AccountFailure.from(ApiError(400, "bad-number")))
        assertSame(AccountFailure.Unverified, AccountFailure.from(ApiError(403, "unverified")))
        assertSame(AccountFailure.PhoneDisabled, AccountFailure.from(ApiError(403, "phone-disabled")))
        assertSame(AccountFailure.ReviewOnly, AccountFailure.from(ApiError(403, "review-only")))
        assertSame(AccountFailure.Unavailable, AccountFailure.from(ApiError(503, "verification-unavailable")))
        assertSame(AccountFailure.BadNumber, AccountFailure.from(ClaimFailure.BadNumber))
        for (f in listOf(AccountFailure.LastNumber, AccountFailure.from(ApiError(500, "boom")))) {
            assertEquals(f.message, f.message?.uppercase())
        }
    }

    @Test
    fun onlyTheServersOwnRefusalSignsOut() {
        assertTrue(ApiError(401, "unauthorized").isSignedOut)
        assertFalse(ApiError(401, "LOG IN TO WI-FI").isSignedOut)
        assertFalse(ApiError(403, "unverified").isSignedOut)
    }
}
