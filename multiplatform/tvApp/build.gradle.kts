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
    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }
    buildFeatures { compose = true }
    packaging {
        // (WireGuard's library brings its command-line tools along, which are GPL: only libwg-go.so is used. .github/apk-libs.sh checks it)
        jniLibs.excludes += setOf("**/libwg.so", "**/libwg-quick.so")
        resources.excludes += setOf("META-INF/versions/9/OSGI-INF/MANIFEST.MF", "META-INF/DEPENDENCIES", "META-INF/LICENSE*", "META-INF/NOTICE*", "META-INF/*.kotlin_module")
    }
}

kotlin { compilerOptions { jvmTarget.set(org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17) } }

dependencies {
    implementation(project(":shared"))
    implementation(libs.wireguard.tunnel)
    implementation(libs.androidx.activity.compose)
    // (ActivityBridge, which asks Android's questions, is made for a FragmentActivity)
    implementation(libs.androidx.biometric)
    implementation(libs.androidx.core.ktx)
    implementation(libs.compose.ui)
}
