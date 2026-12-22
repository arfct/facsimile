package com.artifact.facsimile

import android.content.Context
import org.json.JSONObject

/**
 * The renderer package's manifest, `public/render/manifest.json`, written by
 * `server/scripts/build-forms.mjs` (server/public/render/README.md, "The
 * package"), as ios/Shared/RendererPackage.swift. It lists the forms the
 * pickers offer, in order, every form the package draws, and the sha256 of
 * each file.
 */
data class RendererManifest(
    val version: String,
    val api: Int,
    /** Where the [files] paths start, resolved against the manifest's URL. */
    val root: String,
    val forms: List<Form>,
    /** Every form id the package draws, offered or not. */
    val templates: List<String>,
    /** Path under [root] to `sha256-<hex>`. */
    val files: Map<String, String>,
) {
    data class Form(val id: String, val label: String, val re: Boolean, val checks: List<String>)

    /** The offered forms, in picker order. */
    val faxForms: List<FaxForm> get() = forms.map { FaxForm(it.id, it.label, it.checks, it.re) }

    /** True when the package draws [form], a `data-form` value. */
    fun draws(form: String): Boolean = form in templates || forms.any { it.id == form }

    companion object {
        /** The manifest in [text], or null when it does not parse. */
        fun parse(text: String): RendererManifest? = try {
            val o = JSONObject(text)
            val forms = o.getJSONArray("forms")
            val templates = o.optJSONArray("templates")
            val files = o.getJSONObject("files")
            RendererManifest(
                version = o.getString("version"),
                api = o.getInt("api"),
                root = o.optString("root", "/"),
                forms = (0 until forms.length()).map { i ->
                    val f = forms.getJSONObject(i)
                    val checks = f.optJSONArray("checks")
                    Form(
                        f.getString("id"), f.getString("label"), f.optBoolean("re", true),
                        (0 until (checks?.length() ?: 0)).map { checks!!.getJSONObject(it).getString("name") },
                    )
                },
                templates = (0 until (templates?.length() ?: 0)).map { templates!!.getString(it) },
                files = files.keys().asSequence().associateWith { files.getString(it) },
            )
        } catch (e: Exception) {
            null
        }
    }
}

/** The renderer package the app draws with: the copy of `server/public` in the APK's assets. */
object RendererPackage {
    /** The highest `api` (`window.facsimile.version`) this build supports. */
    const val SUPPORTED_API = 1

    /** The bundled package's folder in the APK's assets. */
    const val BUNDLED_ASSETS = "public"

    /** The active package's manifest; null until [load]. */
    @Volatile
    var activeManifest: RendererManifest? = null
        private set

    /** Reads the bundled manifest, once. Called at each entry point before a picker or render. */
    fun load(context: Context) {
        if (activeManifest != null) return
        val text = try {
            context.assets.open("$BUNDLED_ASSETS/render/manifest.json").bufferedReader().use { it.readText() }
        } catch (e: Exception) {
            logError(Tag.RENDER, "No bundled renderer manifest: ${e.message}")
            return
        }
        activeManifest = RendererManifest.parse(text)
    }

    /** Sets the active manifest, for tests that have no assets. */
    fun use(manifest: RendererManifest?) {
        activeManifest = manifest
    }
}
