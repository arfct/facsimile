package com.artifact.facsimile

import android.content.Context
import java.io.File
import java.net.HttpURLConnection
import java.net.URI
import java.net.URL
import java.security.MessageDigest
import java.util.UUID
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.async
import kotlinx.coroutines.withTimeoutOrNull
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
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

/** Files of a package that is already on the device: the APK's assets or a folder. */
interface PackageFiles {
    /** The bytes at [path] in the package, or null. */
    fun read(path: String): ByteArray?

    /** Copies the font library into [into]. */
    fun copyFonts(into: File)
}

/** A package folder on disk. */
class FolderFiles(private val folder: File) : PackageFiles {
    override fun read(path: String): ByteArray? = File(folder, path).takeIf { it.isFile }?.readBytes()
    override fun copyFonts(into: File) {
        File(folder, "fonts").takeIf { it.isDirectory }?.copyRecursively(into, overwrite = true)
    }
}

/** The bundled package in the APK's assets. */
class AssetFiles(private val context: Context, private val base: String = RendererPackage.BUNDLED_ASSETS) : PackageFiles {
    override fun read(path: String): ByteArray? = try {
        context.assets.open("$base/$path").use { it.readBytes() }
    } catch (e: Exception) {
        null
    }

    override fun copyFonts(into: File) {
        into.mkdirs()
        for (name in context.assets.list("$base/fonts").orEmpty()) {
            context.assets.open("$base/fonts/$name").use { input -> File(into, name).outputStream().use { input.copyTo(it) } }
        }
    }
}

/**
 * Downloads, checks, keeps and activates renderer packages (plan, "The apps
 * download and keep packages"), as ios/Shared/RendererPackage.swift's
 * `RendererStore`. Packages live in `root/<version>/`; the active version is
 * kept by [active]. The previous package is kept until the next one is
 * active; older ones are deleted.
 */
class RendererStore(
    val root: File,
    private val bundled: PackageFiles,
    private val bundledVersion: String?,
    private val active: Active,
) {
    /** Where the active version is kept: SharedPreferences in the app. */
    interface Active {
        var version: String?
    }

    sealed class Outcome {
        data class Activated(val version: String) : Outcome()
        object Current : Outcome() {
            override fun toString() = "Current"
        }
        data class UnsupportedApi(val api: Int) : Outcome()
        data class HashMismatch(val path: String) : Outcome()
        data class Failed(val reason: String) : Outcome()
    }

    private val mutex = Mutex()

    /** The active version, when its folder is complete. */
    val activeVersion: String?
        get() = active.version?.takeIf { File(root, "$it/render/manifest.json").isFile }

    /** The active package's folder, or null for the bundle. */
    val activeFolder: File? get() = activeVersion?.let { File(root, it) }

    /** The active package's manifest, or null for the bundle's. */
    fun activeManifest(): RendererManifest? =
        activeFolder?.let { RendererManifest.parse(File(it, "render/manifest.json").readText()) }

    /**
     * Fetches the manifest at [url] and, when it is a new version with a
     * supported `api`, builds and activates its package. Files the bundle or
     * the active package already hold with the same hash are copied; the rest
     * are fetched. One wrong hash discards the new folder and keeps the
     * active package. One update runs at a time.
     */
    suspend fun update(url: String, fetch: suspend (String) -> ByteArray): Outcome = mutex.withLock {
        val data = try {
            fetch(url)
        } catch (e: Exception) {
            return@withLock Outcome.Failed("manifest: ${e.message}")
        }
        val manifest = RendererManifest.parse(String(data, Charsets.UTF_8))
            ?: return@withLock Outcome.Failed("manifest does not parse")
        if (manifest.api != RendererPackage.SUPPORTED_API) return@withLock Outcome.UnsupportedApi(manifest.api)
        if (manifest.version == (activeVersion ?: bundledVersion)) return@withLock Outcome.Current
        if (!safe(manifest.version)) return@withLock Outcome.Failed("bad version ${manifest.version}")
        val base = URI(url).resolve(manifest.root)

        val staging = File(root, ".staging-${manifest.version}-${UUID.randomUUID()}")
        try {
            staging.mkdirs()
            val sources = listOfNotNull(activeFolder?.let { FolderFiles(it) }, bundled)
            for ((path, hash) in manifest.files.toSortedMap()) {
                if (!safe(path)) return@withLock Outcome.Failed("bad path $path")
                val target = File(staging, path)
                target.parentFile?.mkdirs()
                val local = sources.asSequence().mapNotNull { it.read(path) }.firstOrNull { hash(it) == hash }
                if (local != null) {
                    target.writeBytes(local)
                    continue
                }
                val body = fetch(base.resolve(path).toString())
                if (hash(body) != hash) return@withLock Outcome.HashMismatch(path)
                target.writeBytes(body)
            }
            // The package carries no fonts: the bundle's library goes beside
            // the page, where its relative font URLs look.
            bundled.copyFonts(File(staging, "fonts"))
            File(staging, "render").mkdirs()
            File(staging, "render/manifest.json").writeBytes(data)
            activate(staging, manifest.version)
        } catch (e: Exception) {
            Outcome.Failed(e.message ?: e.toString())
        } finally {
            staging.deleteRecursively()
        }
    }

    private fun activate(staging: File, version: String): Outcome {
        val previous = activeVersion
        val folder = File(root, version)
        folder.deleteRecursively()
        if (!staging.renameTo(folder)) return Outcome.Failed("activate: could not move $staging")
        active.version = version
        prune(listOfNotNull(version, previous))
        return Outcome.Activated(version)
    }

    /** Deletes every package but [keep], and any staging left by a crash. */
    private fun prune(keep: List<String>) {
        root.listFiles()?.filter { it.name !in keep }?.forEach { it.deleteRecursively() }
    }

    companion object {
        fun hash(data: ByteArray): String =
            "sha256-" + MessageDigest.getInstance("SHA-256").digest(data).joinToString("") { "%02x".format(it) }

        /** A relative path with no `..`, no leading `/` and no hidden parts. */
        fun safe(path: String): Boolean =
            path.isNotEmpty() && !path.startsWith("/") && !path.contains('\\') &&
                path.split('/').all { it.isNotEmpty() && !it.startsWith(".") }
    }
}

/**
 * The renderer package the app draws with: the active downloaded package in
 * the app's files dir, or the copy of `server/public` in the APK's assets.
 */
object RendererPackage {
    /** The highest `api` (`window.facsimile.version`) this build supports. */
    const val SUPPORTED_API = 1

    /** The bundled package's folder in the APK's assets. */
    const val BUNDLED_ASSETS = "public"

    /** Packages live in `files/renderer/<version>/`. */
    const val DIR = "renderer"

    /** A manifest URL that replaces the server's, from the debug hooks' `render_manifest` extra. */
    @Volatile
    var manifestOverride: String? = null

    @Volatile
    private var bundledManifest: RendererManifest? = null

    @Volatile
    private var store: RendererStore? = null

    /** The active package's manifest, or the bundle's; null until [load]. */
    @Volatile
    var activeManifest: RendererManifest? = null
        private set

    /** The active package's folder name under `files/renderer/`, or null for the bundle. */
    val activeVersion: String? get() = store?.activeVersion

    /** Reads the bundled and active manifests, once. Called at each entry point before a picker or render. */
    fun load(context: Context) {
        if (store != null) return
        synchronized(this) {
            if (store != null) return
            val app = context.applicationContext
            val text = AssetFiles(app).read("render/manifest.json")?.toString(Charsets.UTF_8)
            if (text == null) logError(Tag.RENDER, "No bundled renderer manifest")
            bundledManifest = text?.let { RendererManifest.parse(it) }
            val prefs = app.getSharedPreferences("renderer", Context.MODE_PRIVATE)
            val s = RendererStore(
                File(app.filesDir, DIR), AssetFiles(app), bundledManifest?.version,
                object : RendererStore.Active {
                    override var version: String?
                        get() = prefs.getString("active", null)
                        set(value) {
                            prefs.edit().putString("active", value).commit()
                        }
                },
            )
            activeManifest = s.activeManifest() ?: bundledManifest
            store = s
        }
    }

    /** Sets the active manifest, for tests that have no assets. */
    fun use(manifest: RendererManifest?) {
        activeManifest = manifest
    }

    /** The manifest the app asks for: the one for the highest `api` it supports, on [server]. */
    fun manifestUrl(server: String?): String =
        manifestOverride ?: "${(server ?: BuildConfig.PUBLIC_SERVER).trimEnd('/')}/render/api/$SUPPORTED_API/manifest.json"

    /** Fetches [url]. */
    suspend fun fetch(url: String): ByteArray = withContext(Dispatchers.IO) {
        val connection = URL(url).openConnection() as HttpURLConnection
        connection.connectTimeout = 15_000
        connection.readTimeout = 30_000
        try {
            if (connection.responseCode != 200) throw java.io.IOException("HTTP ${connection.responseCode} for $url")
            connection.inputStream.use { it.readBytes() }
        } finally {
            connection.disconnect()
        }
    }

    /** Checks the server for a new package and logs the outcome. */
    suspend fun check(context: Context, server: String?, reason: String): RendererStore.Outcome? {
        load(context)
        val s = store ?: return null
        val outcome = s.update(manifestUrl(server)) { fetch(it) }
        if (outcome is RendererStore.Outcome.Activated) activeManifest = s.activeManifest() ?: bundledManifest
        logInfo(Tag.RENDER, "Renderer check ($reason): $outcome, active ${s.activeVersion ?: "bundled"}")
        return outcome
    }

    /** The `data-form` of a transmission's HTML, or null for none. */
    fun formOf(html: String?): String? =
        formsOf(html).firstOrNull()

    /** Every form in a transmission's HTML: its own and those of the faxes attached to it. */
    fun formsOf(html: String?): List<String> =
        Regex("""data-form="([a-z0-9-]+)"""").findAll(html.orEmpty()).map { it.groupValues[1] }.toList()

    /** Where an unknown-form check runs, so it goes on past the render's budget. */
    private val checks = CoroutineScope(SupervisorJob() + Dispatchers.IO)

    /**
     * Before a received fax is drawn: when its form is one the active package
     * does not draw, checks the server once, for at most [budgetMs] of the
     * render's time, so a new package that arrives in time draws it (plan 5).
     * The check itself goes on past the budget. Logs the form id and both
     * versions either way. Returns true when it checked.
     */
    suspend fun prepare(html: String?, budgetMs: Long = 10_000, check: suspend () -> Unit): Boolean {
        val manifest = activeManifest ?: return false
        val form = formsOf(html).firstOrNull { !manifest.draws(it) } ?: return false
        val running = checks.async { check() }
        withTimeoutOrNull(budgetMs) { running.await() }
        val after = activeManifest
        val drawn = after?.draws(form) == true
        logInfo(
            Tag.RENDER,
            "Unknown form $form on receipt: package ${manifest.version} -> ${after?.version ?: "none"}, " +
                if (drawn) "drawn with its form" else "drawn plain",
        )
        return true
    }
}
