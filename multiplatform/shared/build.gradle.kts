import org.jetbrains.kotlin.gradle.dsl.JvmTarget

// the desktop runtime (Skia) for the system the build runs on, for the tests that draw screens to pictures
val hostOs = System.getProperty("os.name").lowercase().let { when { "win" in it -> "windows"; "mac" in it -> "macos"; else -> "linux" } }
val hostArch = if (System.getProperty("os.arch") in setOf("aarch64", "arm64")) "arm64" else "x64"

plugins {
    alias(libs.plugins.kotlin.multiplatform)
    alias(libs.plugins.android.kmp.library)
    alias(libs.plugins.kotlin.serialization)
    alias(libs.plugins.compose.compiler)
    alias(libs.plugins.compose.multiplatform)
}

kotlin {
    android {
        namespace = "local.vpnsync.shared"
        compileSdk {
            version = release(37) { minorApiLevel = 2 }
        }
        minSdk = 26
        withHostTest {}
        // (Compose resources, the strings among them, reach the APK as Android assets)
        androidResources { enable = true }
        compilerOptions { jvmTarget.set(JvmTarget.JVM_17) }
    }
    jvm("desktop") { compilerOptions { jvmTarget.set(JvmTarget.JVM_17) } }

    sourceSets {
        val commonMain = getByName("commonMain") {
            dependencies {
                implementation(libs.compose.runtime)
                implementation(libs.compose.foundation)
                implementation(libs.compose.material3)
                implementation(libs.compose.ui)
                implementation(libs.compose.resources)
                implementation(libs.kotlinx.coroutines.core)
                implementation(libs.kotlinx.serialization.json)
                implementation(libs.ktor.client.core)
            }
        }
        val commonTest = getByName("commonTest") {
            dependencies { implementation(kotlin("test")) }
        }
        // what both targets share because both are JVM: SSH, the .vpnsync crypto, keys, sockets
        val jvmShared = create("jvmShared") {
            dependsOn(commonMain)
            dependencies {
                implementation(libs.sshj)
                implementation(libs.bouncycastle.bcprov)
                implementation(libs.zxing.core)
                implementation(libs.ktor.client.okhttp)
                implementation(libs.navigationevent.compose)
            }
        }
        val jvmSharedTest = create("jvmSharedTest") {
            dependsOn(commonTest)
            dependencies {
                implementation(kotlin("test-junit"))
                implementation(libs.junit)
                implementation(libs.kotlinx.coroutines.test)
            }
        }
        val androidMain = getByName("androidMain") {
            dependsOn(jvmShared)
            dependencies {
                implementation(libs.androidx.biometric)
                implementation(libs.androidx.core.ktx)
                implementation(libs.androidx.activity.compose)
                // (only what reads a profile: link/TunSpec.kt. The VPN itself is ours, link/AndroidTunnel.kt with androidtunnel/, and
                // the apps leave this one's service and its native libraries out)
                implementation(libs.wireguard.tunnel)
            }
        }
        val desktopMain = getByName("desktopMain") {
            dependsOn(jvmShared)
            dependencies {
                implementation(libs.java.keyring)
                implementation(libs.kotlinx.coroutines.swing)
            }
        }
        val desktopTest = getByName("desktopTest") {
            dependsOn(jvmSharedTest)
            dependencies {
                implementation("org.jetbrains.compose.desktop:desktop-jvm-$hostOs-$hostArch:${libs.versions.compose.get()}")
                implementation(libs.compose.ui.test)
            }
        }
        val androidHostTest = getByName("androidHostTest") {
            dependsOn(jvmSharedTest)
        }
    }
}

// The Chinese strings, from the Apple apps' catalog (shared/Localizable.xcstrings): English text -> zh-Hans, as
// files/zh-Hans.json among the app's resources (made at build time, not kept in git). The code looks them up
// with tr("English text").
val catalog = rootProject.file("../shared/Localizable.xcstrings")
val zhJson = file("src/commonMain/composeResources/files/zh-Hans.json")
val zhStrings = tasks.register("zhStrings") {
    val src = catalog
    val out = zhJson
    inputs.file(src)
    outputs.file(out)
    doLast {
        @Suppress("UNCHECKED_CAST")
        val all = (groovy.json.JsonSlurper().parse(src) as Map<String, Any?>)["strings"] as Map<String, Map<String, Any?>>
        val zh = sortedMapOf<String, String>()
        for ((key, entry) in all) {
            @Suppress("UNCHECKED_CAST")
            val unit = ((entry["localizations"] as? Map<String, Any?>)?.get("zh-Hans") as? Map<String, Any?>)?.get("stringUnit") as? Map<String, Any?>
            (unit?.get("value") as? String)?.let { zh[key] = it }
        }
        out.parentFile.mkdirs()
        out.writeText(groovy.json.JsonOutput.toJson(zh))
    }
}

// The server tools the app uploads when it sets a server up (Set Up This Server): the repo's server/ folder as one
// .tgz, files/server-tools.tgz among the app's resources (made at build time, not kept in git). The same bytes on every
// build: files in name order, no dates, no owners, a program is 755 and the rest 644, and the gzip header has no date.
val serverFolder = rootProject.file("../server")
val serverToolsFile = file("src/commonMain/composeResources/files/server-tools.tgz")
val serverTools = tasks.register<Tar>("serverTools") {
    // (a checkout on Windows can give them Windows line endings, which no server's bash reads: .gitattributes keeps them out)
    val folder = serverFolder       // (a script's own variable can't go in Gradle's configuration cache)
    doFirst {
        val bad = folder.walkTopDown().filter { f -> f.isFile && f.readBytes().any { it == 13.toByte() } }.toList()
        if (bad.isNotEmpty()) throw GradleException("Windows line endings in ${bad.joinToString { it.name }}: check the files out again with .gitattributes")
    }
    from(serverFolder) {
        exclude("**/.DS_Store")
        // (the programs the installer puts in place, as the Mac's copy has them: install-mac.sh's chmod)
        eachFile {
            val program = path == "install.sh" || path.startsWith("bin/") || (path.startsWith("lib/") && path.endsWith(".exp")) ||
                (path.startsWith("addons/") && path.endsWith(".sh"))
            permissions { unix(if (program) "rwxr-xr-x" else "rw-r--r--") }
        }
    }
    dirPermissions { unix("rwxr-xr-x") }
    includeEmptyDirs = false
    isReproducibleFileOrder = true
    isPreserveFileTimestamps = false
    compression = Compression.GZIP
    destinationDirectory.set(serverToolsFile.parentFile)
    archiveFileName.set(serverToolsFile.name)
}

// The licences of what is built into the Android apps' two VPN libraries (LICENSES.txt in androidtunnel/ and in androidopenvpn/),
// one after the other, as files/licences.txt among the app's resources, for Settings → Licences (made at build time, not kept in git).
val licencesSources = listOf("androidtunnel", "androidopenvpn").map { rootProject.file("../$it/LICENSES.txt") }
val licencesFile = file("src/commonMain/composeResources/files/licences.txt")
val licencesText = tasks.register("licencesText") {
    val src = licencesSources
    val out = licencesFile
    inputs.files(src)
    outputs.file(out)
    doLast {
        out.parentFile.mkdirs()
        out.writeText(src.joinToString("\n") { it.readText() })
    }
}

compose.resources { packageOfResClass = "local.vpnsync.resources" }
tasks.configureEach { if (name != "zhStrings" && name != "serverTools" && name != "licencesText" && ("Resource" in name || "resource" in name)) dependsOn(zhStrings, serverTools, licencesText) }

// The TV's tests press key after key through whole pages. Linux draws each step without a graphics chip there, and the
// longest take more than the minute a test has otherwise (runComposeUiTest's own testTimeout can't make it longer).
tasks.withType<Test>().configureEach { systemProperty("kotlinx.coroutines.test.default_timeout", "10m") }

// WireGuard's library asks Java itself where a name leads. In these tests that is what this file says, and no name server is asked.
val hosts = file("src/androidHostTest/hosts")
tasks.withType<Test>().matching { it.name == "testAndroidHostTest" }.configureEach {
    inputs.file(hosts).withPathSensitivity(PathSensitivity.NONE)
    systemProperty("jdk.net.hosts.file", hosts.path)
}
