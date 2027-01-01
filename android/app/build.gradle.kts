import java.util.Properties
import javax.inject.Inject

// AGP 9 has built-in Kotlin; the kotlin-android plugin must not be applied.
plugins {
    alias(libs.plugins.android.application)
    alias(libs.plugins.kotlin.compose)
}

// Push (docs/plans/2026-12-14-push.md): the Firebase project's config is
// applied only when it is there. Without app/google-services.json the app
// builds as before and push is off at run time.
if (file("google-services.json").exists()) {
    apply(plugin = libs.plugins.google.services.get().pluginId)
}

// Play upload key. android/keystore/ is gitignored. Release builds stay
// unsigned when it's absent (CI, fresh clones).
val keystoreProperties = rootProject.file("keystore/keystore.properties")
    .takeIf { it.exists() }
    ?.let { file -> Properties().apply { file.inputStream().use(::load) } }

/**
 * Copies files from elsewhere in the repository into a generated assets
 * folder at build time, so the renderer, the stickers, the sounds and the fixtures have
 * one copy in git: server/public, stickers, ios/Facsimile/Sounds and ios/Facsimile/Fixtures.
 */
abstract class BundleFiles : DefaultTask() {
    @get:InputDirectory
    @get:PathSensitive(PathSensitivity.RELATIVE)
    abstract val source: DirectoryProperty

    @get:Input
    abstract val into: Property<String>

    @get:Input
    abstract val patterns: ListProperty<String>

    @get:OutputDirectory
    abstract val outputDir: DirectoryProperty

    @get:Inject
    abstract val files: FileSystemOperations

    @TaskAction
    fun copy() {
        val target = outputDir.dir(into.get())
        files.sync {
            from(source)
            include(patterns.get())
            into(target)
        }
    }
}

val repo = rootProject.layout.projectDirectory.dir("..")

// The version people see follows the iOS app's MARKETING_VERSION, so both
// stores show the same version.
val marketingVersion: String = repo.file("ios/project.yml").asFile.readText()
    .let { Regex("""MARKETING_VERSION:\s*"?([0-9.]+)"?""").find(it)?.groupValues?.get(1) }
    ?: error("MARKETING_VERSION not found in ios/project.yml")

// The build number is the commit count at HEAD, with no offset (the Primer's
// "Version and build numbers"; scripts/build-number.sh). Built from main, it
// rises by one per merged PR and never repeats. A branch's count isn't
// ordered against main's, and versionCode is one integer, so a branch build
// isn't uploaded (scripts/release.sh refuses one). -PversionCode overrides it.
fun git(vararg args: String): String = providers.exec {
    commandLine("git", *args)
    workingDir = rootDir
}.standardOutput.asText.get().trim()

val buildNumber: Int = providers.gradleProperty("versionCode").orNull?.toInt()
    ?: git("rev-list", "--count", "HEAD").toInt()
val buildCommit: String = git("rev-parse", "HEAD")

val bundleRenderer = tasks.register<BundleFiles>("bundleRenderer") {
    source.set(repo.dir("server/public"))
    into.set("public")
    patterns.set(listOf("**/*"))
    outputDir.set(layout.buildDirectory.dir("generated/facsimile/renderer"))
}

// The sticker drawer's stickers (docs/plans/2026-12-30-draw-and-stickers.md).
val bundleStickers = tasks.register<BundleFiles>("bundleStickers") {
    source.set(repo.dir("stickers"))
    into.set("stickers")
    patterns.set(listOf("*/**"))
    outputDir.set(layout.buildDirectory.dir("generated/facsimile/stickers"))
}

val bundleSounds = tasks.register<BundleFiles>("bundleSounds") {
    source.set(repo.dir("ios/Facsimile/Sounds"))
    into.set("sounds")
    patterns.set(listOf("motor.wav", "cut.wav", "fax-send.wav", "fax-receive.wav"))
    outputDir.set(layout.buildDirectory.dir("generated/facsimile/sounds"))
}

// The INCOMING FAX notification's sound must be a resource, not an asset.
val bundleNotifySound = tasks.register<BundleFiles>("bundleNotifySound") {
    source.set(repo.dir("ios/Facsimile/Sounds"))
    into.set("raw")
    patterns.set(listOf("fax_notify.wav"))
    outputDir.set(layout.buildDirectory.dir("generated/facsimile/res"))
}

val bundleFixtures = tasks.register<BundleFiles>("bundleFixtures") {
    source.set(repo.dir("ios/Facsimile/Fixtures"))
    into.set("fixtures")
    patterns.set(listOf("*.png"))
    outputDir.set(layout.buildDirectory.dir("generated/facsimile/fixtures"))
}

android {
    namespace = "com.artifact.facsimile"
    compileSdk = 37

    defaultConfig {
        applicationId = "com.artifact.facsimile"
        minSdk = 31
        targetSdk = 37
        versionCode = buildNumber
        // Android's App info and Play show versionName alone, so it carries the
        // build number too: "1.0 (130)".
        versionName = "$marketingVersion ($buildNumber)"
        // The commit the build was made from, so a build traces back to it.
        buildConfigField("String", "COMMIT", "\"$buildCommit\"")
        buildConfigField("String", "PUBLIC_SERVER", "\"https://facsimile.fyi\"")
    }

    signingConfigs {
        if (keystoreProperties != null) {
            create("release") {
                storeFile = rootProject.file(keystoreProperties.getProperty("storeFile"))
                storePassword = keystoreProperties.getProperty("storePassword")
                keyAlias = keystoreProperties.getProperty("keyAlias")
                keyPassword = keystoreProperties.getProperty("keyPassword")
            }
        }
    }

    buildTypes {
        debug {
            // On an emulator a debug build talks to `npm run dev` on the host
            // (10.0.2.2 is the host's localhost as the emulator sees it).
            buildConfigField("String", "EMULATOR_SERVER", "\"http://10.0.2.2:8791\"")
        }
        release {
            buildConfigField("String", "EMULATOR_SERVER", "\"\"")
            isMinifyEnabled = false
            if (keystoreProperties != null) {
                signingConfig = signingConfigs.getByName("release")
            }
        }
    }

    buildFeatures {
        buildConfig = true
        compose = true
    }

    testOptions {
        unitTests.isReturnDefaultValues = false
    }

    lint {
        // Network and Gradle version checks are not this build's business.
        disable += setOf("GradleDependency", "NewerVersionAvailable", "AndroidGradlePluginVersion")
        abortOnError = true
        warningsAsErrors = false
    }
}

// The printer encoder tests read the expected bytes from tools/printer-fixtures,
// the dither tests the expected dots from tools/dither-fixtures, and the forward
// tests the payloads iOS and the server test too from docs/fixtures/forward. The sticker
// tests read the stickers bundled.
tasks.withType<Test>().configureEach {
    inputs.dir(repo.dir("tools/printer-fixtures")).withPathSensitivity(PathSensitivity.RELATIVE)
    inputs.dir(repo.dir("tools/dither-fixtures")).withPathSensitivity(PathSensitivity.RELATIVE)
    inputs.dir(repo.dir("docs/fixtures/forward")).withPathSensitivity(PathSensitivity.RELATIVE)
    inputs.dir(repo.dir("stickers")).withPathSensitivity(PathSensitivity.RELATIVE)
}

androidComponents {
    onVariants { variant ->
        variant.sources.assets?.addGeneratedSourceDirectory(bundleRenderer, BundleFiles::outputDir)
        variant.sources.assets?.addGeneratedSourceDirectory(bundleStickers, BundleFiles::outputDir)
        variant.sources.assets?.addGeneratedSourceDirectory(bundleSounds, BundleFiles::outputDir)
        variant.sources.res?.addGeneratedSourceDirectory(bundleNotifySound, BundleFiles::outputDir)
        if (variant.buildType == "debug") {
            variant.sources.assets?.addGeneratedSourceDirectory(bundleFixtures, BundleFiles::outputDir)
        }
    }
}

dependencies {
    implementation(libs.androidx.core.ktx)
    implementation(libs.androidx.activity.compose)
    val composeBom = platform(libs.androidx.compose.bom)
    implementation(composeBom)
    implementation(libs.androidx.compose.ui)
    implementation(libs.androidx.compose.foundation)
    implementation(libs.androidx.compose.material3)
    implementation(libs.androidx.compose.material.icons.core)
    implementation(libs.androidx.compose.ui.tooling.preview)
    implementation(libs.androidx.glance.appwidget)
    implementation(libs.androidx.work.runtime)
    implementation(libs.androidx.webkit)
    implementation(libs.androidx.browser)
    implementation(libs.kotlinx.coroutines.android)
    implementation(platform(libs.firebase.bom))
    implementation(libs.firebase.messaging)

    testImplementation(libs.junit)
    // The real org.json for unit tests; android.jar's copy is a stub.
    testImplementation(libs.json)
}
