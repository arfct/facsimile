package com.artifact.facsimile

import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File
import java.nio.file.Files

/** Links to a person, against the fixtures both apps share. */
class DeepLinkTest {
    private fun fixtures(): JSONArray {
        // Gradle runs unit tests in android/app; the fixtures are at the repository's root.
        val file = generateSequence(File("").absoluteFile) { it.parentFile }
            .map { File(it, "docs/fixtures/deep-links.json") }
            .first { it.exists() }
        return JSONArray(file.readText())
    }

    @Test fun theSharedFixtures() {
        val cases = fixtures()
        assertTrue(cases.length() >= 10)
        for (i in 0 until cases.length()) {
            val c = cases.getJSONObject(i)
            val url = c.getString("url")
            val link = DeepLink.parse(url)
            assertEquals(url, c.optStringOrNull("handle"), link?.handle)
            assertEquals(url, c.optStringOrNull("name"), link?.name)
        }
    }

    @Test fun notLinks() {
        assertNull(DeepLink.parse(null))
        assertNull(DeepLink.parse(""))
        assertNull(DeepLink.parse("facsimile.fyi/to/7K3M9QXA2F"))
        assertNull(DeepLink.parse("http://example.com/to/7K3M9QXA2F"))
        assertNull(DeepLink.parse("facsimile://"))
    }

    @Test fun percentDecodingKeepsPlusAndBadEscapes() {
        assertEquals("A+B", DeepLink.percentDecode("A+B"))
        assertEquals("100%", DeepLink.percentDecode("100%"))
        assertEquals("%ZZ", DeepLink.percentDecode("%ZZ"))
        assertEquals("É", DeepLink.percentDecode("%c3%89"))
    }

    @Test fun aSavedPersonIsSentToTheirHandle() {
        val person = Person("7K3M9QXA2F", "MARGOT")
        assertEquals("~7K3M9QXA2F", person.recipient.number)
        assertEquals("7K3M9QXA2F", person.recipient.handle)
        assertEquals("7K3M9QXA2F", PhoneNumber.display(person.recipient.number))
        assertNull(Recipient(null, "+151****0142").handle)
    }

    @Test fun peopleAreKeptByHandle() {
        val dir = Files.createTempDirectory("people").toFile()
        val store = FaxStore(dir)
        store.savePerson(Person("7K3M9QXA2F", "MARGOT"))
        store.savePerson(Person("0000000001", "ALBERT"))
        val list = store.savePerson(Person("7K3M9QXA2F", "MARGOT R."))
        assertEquals(listOf("ALBERT", "MARGOT R."), list.map { it.name })
        assertEquals(list, store.people())
        assertTrue(File(dir, "people.json").exists())
    }

    @Test fun aSenderHandleIsReadFromTheTransmission() {
        val t = Transmission.parse("""{"id":"t1","html":"","from":{"name":"MARGOT","number":"+151****0142","handle":"7k3m9qxa2f"}}""")
        assertEquals("7K3M9QXA2F", t?.from?.handle)
        val back = Party.fromJson(JSONObject(t!!.from!!.toJson().toString()))
        assertEquals("7K3M9QXA2F", back?.handle)
    }

    @Test
    fun stationLearnsItsHandleFromThePoll() {
        val old = StationConfig("https://facsimile.fyi", "N", "+15105550142", "s", "t")
        assertNull(old.withHandle(null))
        val learned = old.withHandle(DeepLink.handle(" 7k3m9qxa2f "))
        assertEquals("7K3M9QXA2F", learned?.handle)
        assertNull(learned!!.withHandle("7K3M9QXA2F"))
        assertEquals("4M8RZT2KQB", learned.withHandle("4M8RZT2KQB")?.handle)
        assertNull(DeepLink.handle("TOO-SHORT"))
    }
}
