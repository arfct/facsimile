package com.artifact.facsimile

import java.io.File

/**
 * The renderer package's manifest and templates as the APK bundles them,
 * read from server/public in the repo, for tests that have no assets.
 */
object BundledManifest {
    /** The repo's server/public folder. */
    val public: File by lazy {
        var d: File? = File(System.getProperty("user.dir") ?: ".").absoluteFile
        while (d != null) {
            val candidate = File(d, "server/public/render/manifest.json")
            if (candidate.isFile) return@lazy File(d, "server/public")
            d = d.parentFile
        }
        error("server/public not found above ${System.getProperty("user.dir")}")
    }

    val manifest: RendererManifest by lazy {
        RendererManifest.parse(File(public, "render/manifest.json").readText()) ?: error("manifest.json does not parse")
    }

    /** Makes the bundled manifest the active one, as `RendererPackage.load` does in the app. */
    fun use() = RendererPackage.use(manifest)

    fun template(id: String): String = File(public, "forms/$id.html").readText()
}
