package com.artifact.facsimile

import java.io.File
import java.nio.file.Files
import kotlinx.coroutines.runBlocking
import org.json.JSONArray
import org.json.JSONObject
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** [RendererStore] against a stub server that serves the bundled package with one extra test form (plan, phase 2). */
class RendererStoreTest {
    private val manifestUrl = "https://stub.test/render/api/1/manifest.json"
    private val root: File = Files.createTempDirectory("renderer").toFile()
    private val bundledFolder = BundledManifest.public
    private val bundled = FolderFiles(bundledFolder)
    private val baseText = File(bundledFolder, "render/manifest.json").readText()
    private var activeVersion: String? = null
    private val store = RendererStore(
        root, bundled, BundledManifest.manifest.version,
        object : RendererStore.Active {
            override var version: String?
                get() = activeVersion
                set(value) { activeVersion = value }
        },
    )

    /** A stub server: URL to body, and the requests made. */
    private val bodies = mutableMapOf<String, ByteArray>()
    private val requests = mutableListOf<String>()
    private var offline = false
    private val fetch: suspend (String) -> ByteArray = { url ->
        requests += url
        if (offline) throw java.io.IOException("offline")
        bodies[url] ?: throw java.io.FileNotFoundException(url)
    }

    @After fun clean() {
        root.deleteRecursively()
    }

    /** Serves the bundled manifest with a test form `test-<tag>` and its stylesheet added; returns the version. */
    private fun serve(tag: String, api: Int = 1, served: String? = null): String {
        val id = "test-$tag"
        val css = "/* $id */".toByteArray()
        val m = JSONObject(baseText)
        val version = "test$tag"
        m.put("version", version).put("api", api)
        m.getJSONArray("forms").put(JSONObject().put("id", id).put("label", "TEST").put("re", true).put("checks", JSONArray()))
        m.getJSONArray("templates").put(id)
        m.getJSONObject("files").put("forms/$id.css", RendererStore.hash(css))
        bodies[manifestUrl] = m.toString().toByteArray()
        bodies["https://stub.test/forms/$id.css"] = served?.toByteArray() ?: css
        return version
    }

    @Test fun newPackageBecomesActive() = runBlocking {
        val version = serve("a")
        assertNull(store.activeFolder)
        assertEquals(RendererStore.Outcome.Activated(version), store.update(manifestUrl, fetch))
        assertEquals(version, store.activeVersion)
        // Only the manifest and the new file were fetched: the rest were in the bundle with the same hash.
        assertEquals(listOf(manifestUrl, "https://stub.test/forms/test-a.css"), requests)
        val folder = store.activeFolder!!
        val manifest = store.activeManifest()!!
        for ((path, hash) in manifest.files) assertEquals(path, hash, RendererStore.hash(File(folder, path).readBytes()))
        assertTrue(File(folder, "fonts/RobotoFlex.woff2").isFile)
        assertEquals("test-a", manifest.faxForms.last().id)
        assertTrue(manifest.draws("test-a"))

        // The same version again is current and fetches only the manifest.
        requests.clear()
        assertEquals(RendererStore.Outcome.Current, store.update(manifestUrl, fetch))
        assertEquals(listOf(manifestUrl), requests)
    }

    @Test fun wrongHashKeepsThePreviousPackage() = runBlocking {
        val first = serve("a")
        assertEquals(RendererStore.Outcome.Activated(first), store.update(manifestUrl, fetch))
        serve("b", served = "/* changed by a deploy mid-fetch */")
        assertEquals(RendererStore.Outcome.HashMismatch("forms/test-b.css"), store.update(manifestUrl, fetch))
        assertEquals(first, store.activeVersion)
        assertEquals(listOf(first), root.list()!!.toList())
    }

    @Test fun unsupportedApiIsIgnored() = runBlocking {
        serve("a", api = RendererPackage.SUPPORTED_API + 1)
        assertEquals(RendererStore.Outcome.UnsupportedApi(RendererPackage.SUPPORTED_API + 1), store.update(manifestUrl, fetch))
        assertEquals(listOf(manifestUrl), requests)
        assertNull(store.activeVersion)
    }

    @Test fun offlineUsesTheBundle() = runBlocking {
        offline = true
        assertTrue(store.update(manifestUrl, fetch) is RendererStore.Outcome.Failed)
        assertNull(store.activeFolder)
    }

    @Test fun keepsThePreviousAndPrunesOlder() = runBlocking {
        val versions = listOf("a", "b", "c").map { tag ->
            serve(tag).also { assertEquals(RendererStore.Outcome.Activated(it), store.update(manifestUrl, fetch)) }
        }
        assertEquals(versions.drop(1), root.list()!!.sorted())
        assertEquals(versions.last(), store.activeVersion)
    }

    @Test fun pathsStayInThePackage() {
        assertTrue(RendererStore.safe("render/index.html"))
        for (bad in listOf("../secrets", "/etc/passwd", "render/../../x", "render/.hidden")) {
            assertTrue(bad, !RendererStore.safe(bad))
        }
    }
}
