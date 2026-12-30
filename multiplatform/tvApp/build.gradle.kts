import java.util.Properties

plugins {
    alias(libs.plugins.android.application)
    alias(libs.plugins.compose.compiler)
}

// the apps' one version (the root build reads it from app/Info.plist)
val vpnSyncVersion = rootProject.extra["vpnSyncVersion"] as String
val (major, minor, patch) = (vpnSyncVersion.split(".").map { it.toInt() } + listOf(0, 0)).take(3)

// The release key, from the environment (CI's secrets); without it a release build is signed with nothing and
// can't be installed, so CI refuses to go on. Debug builds use the usual debug key.
val releaseKey = System.getenv("VPNSYNC_ANDROID_KEYSTORE")?.takeIf { it.isNotEmpty() }

// An icon from your own picture (scripts/android-icon.sh --mine): vpnsync.icon=mine in local.properties, which isn't
// in git, so the released app always has its own icon.
val ownIcon = rootProject.file("local.properties").takeIf { it.exists() }
    ?.let { f -> Properties().apply { f.inputStream().use { load(it) } }.getProperty("vpnsync.icon") } == "mine"

// The VPN itself, built by androidtunnel/build.sh and not kept in git
val tunnelLibs = rootProject.file("../androidtunnel/out/jniLibs")
val tunnelAbis = listOf("arm64-v8a", "armeabi-v7a", "x86_64")

android {
    namespace = "local.vpnsync.tvapp"
    compileSdk {
        version = release(37) { minorApiLevel = 2 }
    }
    defaultConfig {
        applicationId = "local.vpnsync.tv"
        minSdk = 26
        targetSdk = 36
        versionName = vpnSyncVersion
        versionCode = major * 10_000 + minor * 100 + patch
        // (what androidtunnel/build.sh builds for)
        ndk { abiFilters += tunnelAbis }
    }
    signingConfigs {
        if (releaseKey != null) create("release") {
            storeFile = file(releaseKey)
            storePassword = System.getenv("VPNSYNC_ANDROID_KEYSTORE_PASSWORD")
            keyAlias = System.getenv("VPNSYNC_ANDROID_KEY_ALIAS")
            keyPassword = System.getenv("VPNSYNC_ANDROID_KEY_PASSWORD")
        }
    }
    buildTypes {
        release {
            // (no shrinking: sshj and BouncyCastle find classes by name)
            isMinifyEnabled = false
            if (releaseKey != null) signingConfig = signingConfigs.getByName("release")
        }
    }
    // (in the build types' resources, which replace the main ones)
    if (ownIcon) for (type in listOf("debug", "release")) sourceSets.getByName(type).res.directories.add("../androidApp/local-icon/res")
    // (the phone app's icon and its rule that nothing is backed up)
    sourceSets.getByName("main").res.directories.add("../androidApp/src/main/res")
    sourceSets.getByName("main").jniLibs.directories.add(tunnelLibs.path)
    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }
    buildFeatures { compose = true }
    packaging {
        // (WireGuard's library brings its command-line tools along, which are GPL (.github/apk-libs.sh checks it), and its own
        // tunnel: ours is androidtunnel/, and two libraries written in Go can't be in one process)
        jniLibs.excludes += setOf("**/libwg.so", "**/libwg-quick.so", "**/libwg-go.so")
        // (compressed: with every VPN type in it the library is large, and the APK is what people download)
        jniLibs.useLegacyPackaging = true
        resources.excludes += setOf("META-INF/versions/9/OSGI-INF/MANIFEST.MF", "META-INF/DEPENDENCIES", "META-INF/LICENSE*", "META-INF/NOTICE*", "META-INF/*.kotlin_module")
    }
}

// (without it the app would be built all the same, and never connect)
val tunnelIsBuilt = tasks.register("tunnelIsBuilt") {
    val libs = tunnelAbis.map { tunnelLibs.resolve("$it/libvpnsync-tunnel.so") }       // (a script's own variable can't go in Gradle's configuration cache)
    doLast {
        val missing = libs.filter { !it.isFile }
        if (missing.isNotEmpty()) throw GradleException("The VPN library isn't built: run androidtunnel/build.sh first (missing: ${missing.joinToString()})")
    }
}
tasks.configureEach { if (name.startsWith("merge") && name.endsWith("JniLibFolders")) dependsOn(tunnelIsBuilt) }

kotlin { compilerOptions { jvmTarget.set(org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17) } }

dependencies {
    implementation(project(":shared"))
    implementation(libs.androidx.activity.compose)
    // (ActivityBridge, which asks Android's questions, is made for a FragmentActivity)
    implementation(libs.androidx.biometric)
    implementation(libs.androidx.core.ktx)
    implementation(libs.compose.ui)
}
