import org.gradle.process.ExecOperations
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.util.Properties
import java.util.zip.ZipFile

plugins {
    id("com.android.application")
    id("org.jetbrains.kotlin.plugin.compose")
    id("com.android.compose.screenshot")
}

val isPlay = project.hasProperty("play")
val splitApks = project.hasProperty("splitApks") && !isPlay
val customAbis = (project.findProperty("abi") as String?)
    ?.split(",")
    ?.map { it.trim() }
    ?.filter { it.isNotEmpty() }
    ?.takeIf { it.isNotEmpty() }

android {
    namespace = "app.yuyue"
    compileSdk = 37
    buildToolsVersion = "36.1.0"

    defaultConfig {
        applicationId = "app.yuyue"
        minSdk = 26
        targetSdk = 36
        versionCode = 21
        versionName = "0.3.2"
        if (!splitApks) {
            ndk { abiFilters += (customAbis ?: listOf("arm64-v8a", "armeabi-v7a")) }
        }
        // 检查更新: the APK from GitHub updates itself; Google Play's (`-Pplay`) leaves it to the store.
        buildConfigField("boolean", "SELF_UPDATE", (!isPlay).toString())
        // AirTraffic / AirFeedback app key: injected via -PairAppKey, local.properties (airAppKey), or YUYUE_AIR_APP_KEY.
        val localProps = Properties().apply {
            val f = rootProject.file("local.properties")
            if (f.exists()) f.inputStream().use { load(it) }
        }
        val airAppKey = (
            (project.findProperty("airAppKey") as String?)
                ?: localProps.getProperty("airAppKey")
                ?: System.getenv("YUYUE_AIR_APP_KEY")
                ?: ""
        ).trim().replace("\\", "\\\\").replace("\"", "\\\"")
        buildConfigField("String", "AIR_APP_KEY", "\"$airAppKey\"")
        val googleOAuthClientId = (
            (project.findProperty("googleClientId") as String?)
                ?: localProps.getProperty("googleClientId")
                ?: System.getenv("YUYUE_GOOGLE_DESKTOP_CLIENT_ID")
                ?: System.getenv("YY_GOOGLE_CLIENT_ID")
                ?: ""
        ).trim().replace("\\", "\\\\").replace("\"", "\\\"")
        val googleOAuthClientSecret = (
            (project.findProperty("googleClientSecret") as String?)
                ?: localProps.getProperty("googleClientSecret")
                ?: System.getenv("YUYUE_GOOGLE_DESKTOP_CLIENT_SECRET")
                ?: System.getenv("YY_GOOGLE_CLIENT_SECRET")
                ?: ""
        ).trim().replace("\\", "\\\\").replace("\"", "\\\"")
        buildConfigField("String", "GOOGLE_OAUTH_CLIENT_ID", "\"$googleOAuthClientId\"")
        buildConfigField("String", "GOOGLE_OAUTH_CLIENT_SECRET", "\"$googleOAuthClientSecret\"")
        val oneDriveClientId = (
            (project.findProperty("onedriveClientId") as String?)?.takeIf { it.isNotBlank() }
                ?: localProps.getProperty("onedriveClientId")?.takeIf { it.isNotBlank() }
                ?: System.getenv("YUYUE_ONEDRIVE_CLIENT_ID")?.takeIf { it.isNotBlank() }
                ?: System.getenv("YY_ONEDRIVE_CLIENT_ID")?.takeIf { it.isNotBlank() }
                ?: "77196afa-1b5d-42db-aea4-fa564c8161c7"
        ).trim().replace("\\", "\\\\").replace("\"", "\\\"")
        buildConfigField("String", "ONEDRIVE_CLIENT_ID", "\"$oneDriveClientId\"")
    }

    if (splitApks) {
        // Direct-download release splits (`-PsplitApks`): arm64-v8a, armeabi-v7a, plus universal fallback.
        // All outputs share the same `versionCode` for in-app self-update and cross-platform build parity.
        splits {
            abi {
                isEnable = true
                reset()
                include("arm64-v8a", "armeabi-v7a")
                isUniversalApk = true
            }
        }
    }

    signingConfigs {
        // The store key lives outside the repo: android/keystore.properties (storeFile, storePassword,
        // keyAlias, keyPassword). Without it a release build is signed with the debug key, to try on a phone.
        val props = rootProject.file("keystore.properties")
        if (props.exists()) {
            val p = Properties().apply { props.inputStream().use { load(it) } }
            create("store") {
                storeFile = rootProject.file(p.getProperty("storeFile"))
                storePassword = p.getProperty("storePassword")
                keyAlias = p.getProperty("keyAlias")
                keyPassword = p.getProperty("keyPassword")
            }
        }
    }

    buildTypes {
        release {
            signingConfig = signingConfigs.findByName("store") ?: signingConfigs.getByName("debug")
            isMinifyEnabled = true
            isShrinkResources = true
            proguardFiles(getDefaultProguardFile("proguard-android-optimize.txt"), "proguard-rules.pro")
        }
    }

    buildFeatures {
        compose = true
        buildConfig = true
    }

    // 界面快照 source set (src/screenshotTest). The flag in gradle.properties turns the feature on.
    experimentalProperties["android.experimental.enableScreenshotTest"] = true

    // The reader bundle (`cd reader && pnpm build`) is served to the WebView as /app/….
    sourceSets["main"].assets.directories.add("../../reader/dist")
    // Wi‑Fi 传书's page for the computer, shared with Apple (provider-icons/*.svg excluded below).
    sourceSets["main"].assets.directories.add("../../shared")
    // Structured tri-lingual changelogs (zh-Hans.md / zh-Hant.md / en.md) for 关于 › 更新日志.
    sourceSets["main"].assets.directories.add("../../changelog")
    androidResources {
        ignoreAssetsPatterns += "provider-icons"
    }
    // 点词's dictionary (scripts/ecdict-android.py).
    sourceSets["main"].assets.directories.add("src/main/assets-dict")

    // Google Play's build (`-Pplay`): no permission to install apps.
    if (isPlay) sourceSets["release"].manifest.srcFile("src/play/AndroidManifest.xml")

    // Direct-download APKs (GitHub/CNB) compress .so to cut download size (~50% smaller); all bundled
    // .so ELF LOAD segments are 16 KB aligned so Android 15+ 16 KB page devices stay compatible.
    // Google Play AAB (`-Pplay`) keeps uncompressed jniLibs for Play Store delivery.
    // Also exclude unsupported ABIs from transitive AARs (onnxruntime/jna) so `-PsplitApks`'s universal
    // APK only contains arm64-v8a and armeabi-v7a (matching libyuyue_core.so).
    val activeAbis = if (splitApks) setOf("arm64-v8a", "armeabi-v7a") else (customAbis?.toSet() ?: setOf("arm64-v8a", "armeabi-v7a"))
    val unusedAbis = listOf("arm64-v8a", "armeabi-v7a", "armeabi", "x86", "x86_64", "mips", "mips64").filter { it !in activeAbis }
    packaging {
        jniLibs {
            useLegacyPackaging = !isPlay
            excludes += unusedAbis.map { "lib/$it/**" }
        }
    }

    testOptions {
        unitTests.all { test ->
            System.getProperty("jna.library.path")?.let { test.systemProperty("jna.library.path", it) }
        }
    }
}

kotlin { jvmToolchain(21) }

/** English for the interface, from the catalog the Apple app uses (scripts/l10n-android.py). */
abstract class L10nTask : DefaultTask() {
    @get:InputFile abstract val catalog: RegularFileProperty
    @get:InputFile abstract val extra: RegularFileProperty
    @get:InputFile abstract val script: RegularFileProperty
    @get:OutputDirectory abstract val outputDir: DirectoryProperty
    @get:javax.inject.Inject abstract val exec: ExecOperations

    @TaskAction
    fun run() {
        exec.exec { commandLine("python3", script.get().asFile.path, outputDir.get().file("l10n/en.json").asFile.path) }
    }
}

val l10n = tasks.register<L10nTask>("l10n") {
    catalog.set(file("../../apple/Yuyue/Localizable.xcstrings"))
    extra.set(file("src/main/l10n/extra-en.json"))
    script.set(file("../../scripts/l10n-android.py"))
    outputDir.set(layout.buildDirectory.dir("generated/l10n"))
}

androidComponents {
    onVariants { variant -> variant.sources.assets?.addGeneratedSourceDirectory(l10n, L10nTask::outputDir) }
}

// Fail fast if `reader/dist` hasn't been built yet, instead of shipping an APK whose WebView renders blank.
val checkReaderDist = tasks.register("checkReaderDist") {
    val js = file("../../reader/dist/reader.js")
    val css = file("../../reader/dist/reader.css")
    val capHtml = file("../../reader/dist/caption.html")
    val capJs = file("../../reader/dist/caption.js")
    val capCss = file("../../reader/dist/caption.css")
    doLast {
        if (!js.isFile || !css.isFile || !capHtml.isFile || !capJs.isFile || !capCss.isFile) {
            throw GradleException("Missing reader/dist assets (reader.{js,css} or caption.{html,js,css}). Run `cd reader && pnpm install && pnpm build` before building Android.")
        }
    }
}

tasks.configureEach {
    if (name.startsWith("merge") && name.endsWith("Assets")) {
        dependsOn(checkReaderDist)
    }
}

// Guard against R8 9.4.x emitting invalid 8-bit register operands (VerifyError at startup)
// when a single DEX method crosses 255 registers (e.g. a huge Compose lambda).
val verifyReleaseDexRegisters = tasks.register("verifyReleaseDexRegisters") {
    val releaseDirProvider = layout.buildDirectory.dir("outputs/apk/release")
    doLast {
        val releaseDir = releaseDirProvider.get().asFile
        if (!releaseDir.isDirectory) return@doLast
        val meta = releaseDir.resolve("output-metadata.json")
        val apks = if (meta.isFile) {
            Regex(""""outputFile"\s*:\s*"([^"]+\.apk)"""")
                .findAll(meta.readText())
                .map { releaseDir.resolve(it.groupValues[1]) }
                .filter { it.isFile }
                .toList()
        } else {
            releaseDir.listFiles { f -> f.isFile && f.extension == "apk" }?.sortedBy { it.name }.orEmpty()
        }
        if (apks.isEmpty()) return@doLast
        val offenders = mutableListOf<String>()
        var maxRegs = 0
        var maxMethod = ""
        for (apk in apks) {
            ZipFile(apk).use { zip ->
                val dexEntries = zip.entries().asSequence()
                    .filter { it.name.matches(Regex("""classes\d*\.dex""")) }
                    .toList()
                for (entry in dexEntries) {
                    val bytes = zip.getInputStream(entry).readBytes()
                    val buf = ByteBuffer.wrap(bytes).order(ByteOrder.LITTLE_ENDIAN)
                    if (bytes.size < 112 || String(bytes, 0, 4) != "dex\n") continue
                    val stringIdsOff = buf.getInt(0x3C)
                    val typeIdsOff = buf.getInt(0x44)
                    val methodIdsOff = buf.getInt(0x5C)
                    val classDefsSize = buf.getInt(0x60)
                    val classDefsOff = buf.getInt(0x64)

                    fun readUleb128(pos: IntArray): Int {
                        var result = 0
                        var shift = 0
                        while (true) {
                            val b = bytes[pos[0]++].toInt() and 0xFF
                            result = result or ((b and 0x7F) shl shift)
                            if ((b and 0x80) == 0) break
                            shift += 7
                        }
                        return result
                    }

                    fun readString(idx: Int): String {
                        val dataOff = buf.getInt(stringIdsOff + idx * 4)
                        val p = intArrayOf(dataOff)
                        readUleb128(p) // UTF-16 length
                        var end = p[0]
                        while (end < bytes.size && bytes[end] != 0.toByte()) end++
                        return String(bytes, p[0], end - p[0], Charsets.UTF_8)
                    }

                    fun methodName(methodIdx: Int): String {
                        val off = methodIdsOff + methodIdx * 8
                        val clsIdx = buf.getShort(off).toInt() and 0xFFFF
                        val nameIdx = buf.getInt(off + 4)
                        val clsDesc = readString(buf.getInt(typeIdsOff + clsIdx * 4))
                        val name = readString(nameIdx)
                        return "$clsDesc->$name"
                    }

                    for (i in 0 until classDefsSize) {
                        val classDataOff = buf.getInt(classDefsOff + i * 32 + 24)
                        if (classDataOff == 0) continue
                        val p = intArrayOf(classDataOff)
                        val staticFields = readUleb128(p)
                        val instanceFields = readUleb128(p)
                        val directMethods = readUleb128(p)
                        val virtualMethods = readUleb128(p)
                        repeat(staticFields + instanceFields) {
                            readUleb128(p)
                            readUleb128(p)
                        }
                        for (count in intArrayOf(directMethods, virtualMethods)) {
                            var methodIdx = 0
                            repeat(count) {
                                methodIdx += readUleb128(p)
                                readUleb128(p) // access_flags
                                val codeOff = readUleb128(p)
                                if (codeOff != 0) {
                                    val regs = buf.getShort(codeOff).toInt() and 0xFFFF
                                    if (regs > maxRegs) {
                                        maxRegs = regs
                                        maxMethod = "${apk.name}!${entry.name}: ${methodName(methodIdx)}"
                                    }
                                    if (regs >= 256) {
                                        offenders += "${apk.name}!${entry.name}: ${methodName(methodIdx)} (registers=$regs)"
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
        logger.lifecycle("verifyReleaseDexRegisters (${apks.size} APK(s)): max registers = $maxRegs ($maxMethod)")
        if (offenders.isNotEmpty()) {
            throw GradleException(
                "Release DEX contains method(s) with >= 256 registers, which triggers an R8 8-bit register truncation VerifyError on ART:\n" +
                    offenders.joinToString("\n") { "  - $it" } +
                    "\nSplit the offending composable/function into smaller helpers so every method stays under 256 registers."
            )
        }
    }
}

tasks.configureEach {
    if (name == "assembleRelease") {
        finalizedBy(verifyReleaseDexRegisters)
    }
}

dependencies {
    val bom = platform("androidx.compose:compose-bom:2026.12.00")
    implementation(bom)
    implementation("androidx.compose.ui:ui")
    implementation("androidx.compose.foundation:foundation")
    implementation("androidx.compose.material3:material3")
    implementation("androidx.compose.material:material-icons-extended")
    // 底栏 blurs the page under it (Android 12+; below that, a translucent paper colour).
    implementation("dev.chrisbanes.haze:haze:2.3.0")
    implementation("dev.chrisbanes.haze:haze-blur:2.3.0")
    // 液态玻璃底栏 (Kyant0/AndroidLiquidGlass, Apache-2.0): real-time lens refraction + chromatic dispersion.
    implementation("io.github.kyant0:backdrop:2.0.2")
    implementation("androidx.compose.ui:ui-tooling-preview")
    debugImplementation("androidx.compose.ui:ui-tooling")
    implementation("androidx.activity:activity-compose:1.13.1")
    implementation("androidx.lifecycle:lifecycle-viewmodel-compose:2.11.1")
    implementation("androidx.navigation:navigation-compose:2.10.2")
    implementation("androidx.webkit:webkit:1.18.0")
    implementation("androidx.media3:media3-session:1.11.2")
    implementation("androidx.media3:media3-exoplayer:1.11.2")
    // 强制对齐: Meta's MMS alignment model, run on the device (the model itself is downloaded).
    implementation("com.microsoft.onnxruntime:onnxruntime-android:1.32.0")
    implementation("androidx.documentfile:documentfile:1.1.0")
    implementation("androidx.exifinterface:exifinterface:1.4.2")
    implementation("androidx.security:security-crypto:1.1.0")
    implementation("org.jetbrains.kotlinx:kotlinx-coroutines-android:1.11.0")
    // WebDAV needs PROPFIND and MKCOL, which the platform client refuses.
    implementation("com.squareup.okhttp3:okhttp:5.5.1")
    // 同步 · Google Drive: the phone's Google account allows the app's hidden folder.
    implementation("com.google.android.gms:play-services-auth:22.0.0")
    // UniFFI's Kotlin bindings call the core through JNA.
    implementation("net.java.dev.jna:jna:5.19.1@aar")
    // PDF outline, text extraction and glyph coordinates across all Android versions (API 26+).
    implementation("com.tom-roush:pdfbox-android:2.0.27.0")
    // Anonymous usage analytics (AirTraffic / PostHog; pinned to 3.77.1 for /batch compatibility).
    implementation("com.posthog:posthog-android:3.77.1")
    testImplementation("junit:junit:4.13.2")
    // Desktop JNA JAR for host JVM conformance tests against libyuyue_core.
    testImplementation("net.java.dev.jna:jna:5.19.1")
    // @PreviewTest renders on the host JVM (layoutlib), not on a device. Previews live in
    // src/screenshotTest and call the app's composables with fixture data.
    screenshotTestImplementation(bom)
    screenshotTestImplementation("androidx.compose.ui:ui-tooling")
    screenshotTestImplementation("androidx.compose.ui:ui-tooling-preview")
    screenshotTestImplementation("com.android.tools.screenshot:screenshot-validation-api:0.0.1-alpha16")
}
