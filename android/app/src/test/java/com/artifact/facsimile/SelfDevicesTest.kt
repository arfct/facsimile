package com.artifact.facsimile

import java.time.Instant
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/** MYSELF's device list: what it offers nearby, the machines it lists, and the sheet a local self send draws. */
class SelfDevicesTest {
    private fun found(address: String, name: String, service: Boolean = false) =
        FoundDevice(address, name, PrinterTransport.LE, PrinterMatch.of(name, service))

    @Test fun nearbyBluetoothIsConfidentPrintersNotSaved() {
        val saved = listOf(SavedPrinter("AA:00:00:00:00:01", "P1-85F9", PrinterTransport.LE))
        val list = SelfDevices.nearbyBluetooth(
            listOf(
                found("aa:00:00:00:00:01", "P1-85F9"), // saved, in another case
                found("AA:00:00:00:00:02", "GB03", service = true), // a printer service
                found("AA:00:00:00:00:03", "M02 Pro"), // a known model
                found("AA:00:00:00:00:04", "Office Printer"), // a printer's name alone: a guess
                found("AA:00:00:00:00:05", "AirPods"), // no printer
                found("AA:00:00:00:00:03", "M02 Pro"), // found twice
            ),
            saved,
        )
        assertEquals(listOf("AA:00:00:00:00:02", "AA:00:00:00:00:03"), list.map { it.address })
        assertTrue(list.all { it.match.rank in SelfDevices.CONFIDENT })
        assertFalse(PrinterMatch.Rank.NAME in SelfDevices.CONFIDENT)
    }

    @Test fun nearbyNetworkIsProbesNotSaved() {
        val saved = listOf(SavedPrinter(NetPrinter.formatAddress("10.0.5.35", NetPrinter.PORT), "NT-861", PrinterTransport.NETWORK))
        val probes = listOf(
            NetPrinter.Probe("10.0.5.35", NetPrinter.PORT, NetPrinter.Status.ONLINE, "NETUM", "NT-861"),
            NetPrinter.Probe("10.0.5.36", NetPrinter.PORT, NetPrinter.Status.ONLINE, "EPSON", "TM-m30III"),
        )
        assertEquals(listOf("10.0.5.36"), SelfDevices.nearbyNetwork(probes, saved).map { it.host })
    }

    @Test fun accountMachinesKeepTheServersOrder() {
        val text = """{"machines":[
            {"id":"m2","name":"Desk","kind":"printer","number":"+15105550142","seen":"2026-12-19T09:00:00Z"},
            {"id":"m3","name":"Kitchen iPad","kind":"tablet"},
            {"id":"m4"},
            {"name":"No ID"}
        ]}"""
        val list = AccountMachine.parseList(text)
        assertEquals(listOf("m2", "m3"), list.map { it.id })
        assertEquals("tablet", list[1].kind)
        assertEquals(null, list[1].seen)
        assertEquals(emptyList<AccountMachine>(), AccountMachine.parseList("{}"))
    }

    @Test fun aLocalSelfSendIsDrawnBare() {
        val t = SelfDevices.transmission("f1", Party("MARGOT", "+15105550142"), "<article>x</article>", 2, Instant.parse("2026-12-19T10:00:00Z"))
        val back = JSONObject(t.toString())
        assertTrue(back.getBoolean("self"))
        assertEquals("f1", back.getString("id"))
        assertEquals(SelfDevices.REF, back.getString("ref"))
        assertEquals("MARGOT", back.getJSONObject("from").getString("name"))
        assertEquals("2026-12-19T10:00:00Z", back.getString("date"))
        assertEquals(2, back.getInt("photos"))
        assertEquals("<article>x</article>", back.getString("html"))
        assertFalse(back.has("form"))
    }

    @Test fun theToRowNamesTheDevice() {
        assertEquals("ON SCREEN", SelfTarget.OnScreen.label)
        assertTrue(SelfTarget.OnScreen.isLocal)
        assertEquals("DESK", SelfTarget.Remote("m2", "Desk").label)
        assertFalse(SelfTarget.Remote("m2", "Desk").isLocal)
        assertEquals("KITCHEN P1", SelfTarget.Saved("AA", "Kitchen P1").label)
    }
}
