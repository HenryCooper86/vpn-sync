plugins {
    alias(libs.plugins.android.application)
    alias(libs.plugins.compose.compiler)
}

// one version for every VPN Sync: the server tools' VERSION file
val vpnSyncVersion = rootProject.file("../server/lib/VERSION").readText().trim()
val (major, minor, patch) = vpnSyncVersion.split(".").map { it.toInt() }

android {
    namespace = "local.vpnsync.android"
    compileSdk {
        version = release(37) { minorApiLevel = 2 }
    }
    defaultConfig {
        applicationId = "local.vpnsync.android"
        minSdk = 26
        targetSdk = 36
        versionName = vpnSyncVersion
        versionCode = major * 10_000 + minor * 100 + patch
    }
    buildTypes {
        release {
            isMinifyEnabled = false
        }
    }
    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }
    buildFeatures { compose = true }
    packaging {
        resources.excludes += setOf("META-INF/versions/9/OSGI-INF/MANIFEST.MF", "META-INF/DEPENDENCIES", "META-INF/LICENSE*", "META-INF/NOTICE*", "META-INF/*.kotlin_module")
    }
}

kotlin { compilerOptions { jvmTarget.set(org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17) } }

dependencies {
    implementation(project(":shared"))
    implementation(libs.androidx.activity.compose)
    // (MainActivity is a FragmentActivity, for the unlock prompt: the fragment library comes with it)
    implementation(libs.androidx.biometric)
    implementation(libs.androidx.core.ktx)
    implementation(libs.compose.material3)
    implementation(libs.compose.ui)
}
