import java.util.Properties
import javax.inject.Inject

// AGP 9 has built-in Kotlin; the kotlin-android plugin must not be applied.
plugins {
    alias(libs.plugins.android.application)
    alias(libs.plugins.kotlin.compose)
}

// Play upload key. android/keystore/ is gitignored. Release builds stay
// unsigned when it's absent (CI, fresh clones).
val keystoreProperties = rootProject.file("keystore/keystore.properties")
    .takeIf { it.exists() }
    ?.let { file -> Properties().apply { file.inputStream().use(::load) } }

/**
 * Copies files from elsewhere in the repository into a generated assets
 * folder at build time, so the renderer, the sounds and the fixtures have one
 * copy in git: server/public, ios/Facsimile/Sounds, ios/Facsimile/Fixtures and
 * crosspoint/plugin.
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

val bundleRenderer = tasks.register<BundleFiles>("bundleRenderer") {
    source.set(repo.dir("server/public"))
    into.set("public")
    patterns.set(listOf("**/*"))
    outputDir.set(layout.buildDirectory.dir("generated/facsimile/renderer"))
}

val bundleSounds = tasks.register<BundleFiles>("bundleSounds") {
    source.set(repo.dir("ios/Facsimile/Sounds"))
    into.set("sounds")
    patterns.set(listOf("*.wav"))
    outputDir.set(layout.buildDirectory.dir("generated/facsimile/sounds"))
}

// The CrossPoint e-reader plugin the app installs on a reader at /plugins/facsimile/
// (docs/plans/2026-12-13-crosspoint.md). Its canonical copy is crosspoint/plugin;
// the APK's assets/crosspoint/plugin mirrors it.
val bundleCrossPoint = tasks.register<BundleFiles>("bundleCrossPoint") {
    source.set(repo.dir("crosspoint/plugin"))
    into.set("crosspoint/plugin")
    patterns.set(listOf("device.json", "README.md"))
    outputDir.set(layout.buildDirectory.dir("generated/facsimile/crosspoint"))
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
        versionCode = 4
        versionName = "0.1.0"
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

// The printer encoder tests read the expected bytes from tools/printer-fixtures.
tasks.withType<Test>().configureEach {
    inputs.dir(repo.dir("tools/printer-fixtures")).withPathSensitivity(PathSensitivity.RELATIVE)
}

androidComponents {
    onVariants { variant ->
        variant.sources.assets?.addGeneratedSourceDirectory(bundleRenderer, BundleFiles::outputDir)
        variant.sources.assets?.addGeneratedSourceDirectory(bundleSounds, BundleFiles::outputDir)
        variant.sources.assets?.addGeneratedSourceDirectory(bundleCrossPoint, BundleFiles::outputDir)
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
    implementation(libs.kotlinx.coroutines.android)

    testImplementation(libs.junit)
    // The real org.json for unit tests; android.jar's copy is a stub.
    testImplementation(libs.json)
}
