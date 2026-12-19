package com.artifact.facsimile

import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/** Self sends: a fax to the account's own addresses prints the content alone (server/public/render/README.md). */
class SelfSendTest {
    private val phone = "+1****55" + "0142"
    private val account = Account(
        "margot@example.com",
        listOf(LinkedNumber("margot@example.com", "7K3M9QXA2F", true), LinkedNumber(phone, "Q4N8T2VB6R", false)),
    )
    private fun config(account: Account? = null) =
        MachineConfig("https://facsimile.fyi", "Margot", phone, "m1", "t1", handle = "Q4N8T2VB6R", account = account)

    @Test fun ownAddressesAreEveryLinkedNumberAndHandle() {
        val c = config(account)
        assertTrue(c.isOwn(phone))
        assertTrue(c.isOwn("Margot@Example.com"))
        assertTrue(c.isOwn("~7k3m9qxa2f"))
        assertTrue(c.isOwn(" ~Q4N8T2VB6R "))
        assertFalse(c.isOwn("+14155550188"))
        assertFalse(c.isOwn("~XXXXXXXXXX"))
        assertFalse(c.isOwn(""))
    }

    @Test fun withoutAnAccountTheClaimedNumberIsOwn() {
        val c = config()
        assertTrue(c.isOwn(phone))
        assertTrue(c.isOwn("~Q4N8T2VB6R"))
        assertFalse(c.isOwn("margot@example.com"))
    }

    @Test fun aSelfSendIsKeptAndDrawnAsOne() {
        val fax = SentFax("s", "FX-s", 1L, Party("MARGOT", "+151****0142"), 0,
            listOf(SentRecipient(phone, Recipient.MYSELF_NAME, DeliveryStatus.WAITING)), isSelf = true)
        val back = SentFax.fromJson(JSONObject(fax.toJson().toString()))!!
        assertTrue(back.isSelf)
        assertTrue(SentStatus.transmission(back, "<article></article>").getBoolean("self"))
        val other = fax.copy(isSelf = false)
        assertFalse(SentFax.fromJson(other.toJson())!!.isSelf)
        assertFalse(SentStatus.transmission(other, "").has("self"))
    }

    @Test fun myselfLeadsTheShareShortcuts() {
        val recents = listOf(Recipient("Dan", "+14155550188"), Recipient(null, phone), Recipient("Jo", "~JO12345678"))
        val wanted = Shortcuts.wanted(recents, phone)
        assertEquals(listOf(phone, "+14155550188", "~JO12345678"), wanted.map { it.number })
        assertEquals(Recipient.MYSELF_NAME, wanted.first().name)
        assertEquals(listOf("+14155550188", phone, "~JO12345678"), Shortcuts.wanted(recents, null).map { it.number })
        assertEquals("margot@example.com", Shortcuts.number(Shortcuts.id("margot@example.com")))
    }
}
