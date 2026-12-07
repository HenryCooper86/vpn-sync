import org.jetbrains.compose.desktop.application.dsl.TargetFormat

plugins {
    alias(libs.plugins.kotlin.jvm)
    alias(libs.plugins.compose.compiler)
    alias(libs.plugins.compose.multiplatform)
}

// the desktop runtime (with Skia) for the system the build runs on: each package is built on its own system
val hostOs = System.getProperty("os.name").lowercase().let { when { "win" in it -> "windows"; "mac" in it -> "macos"; else -> "linux" } }
val hostArch = if (System.getProperty("os.arch") in setOf("aarch64", "arm64")) "arm64" else "x64"
val vpnSyncVersion = rootProject.extra["vpnSyncVersion"] as String

kotlin { compilerOptions { jvmTarget.set(org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17) } }

java { sourceCompatibility = JavaVersion.VERSION_17; targetCompatibility = JavaVersion.VERSION_17 }

dependencies {
    implementation(project(":shared"))
    implementation("org.jetbrains.compose.desktop:desktop-jvm-$hostOs-$hostArch:${libs.versions.compose.get()}")
    implementation(libs.kotlinx.coroutines.swing)
}

compose.desktop {
    application {
        mainClass = "local.vpnsync.desktop.MainKt"
        jvmArgs += "-Dvpnsync.version=$vpnSyncVersion"
        nativeDistributions {
            targetFormats(TargetFormat.Msi, TargetFormat.Deb, TargetFormat.Rpm, TargetFormat.AppImage)
            packageName = "VPN Sync"
            packageVersion = vpnSyncVersion
            description = "Manage your own VPN servers"
            vendor = "VPN Sync"
            licenseFile.set(rootProject.file("../LICENSE"))
            modules("java.naming", "jdk.crypto.ec", "java.net.http", "jdk.unsupported")
            linux { packageName = "vpn-sync-app"; debMaintainer = "vpn-sync@users.noreply.github.com"; menuGroup = "Network"; appCategory = "Network" }
            windows { menuGroup = "VPN Sync"; upgradeUuid = "6f4d0c2e-5b7a-4e1f-9a8d-2c3b4e5f6a71"; perUserInstall = true; shortcut = true }
        }
    }
}

// The .deb's install and removal scripts, made to go on where a menu entry can't be added (desktopApp/linux/fix-deb.sh).
tasks.matching { it.name == "packageDeb" || it.name == "packageReleaseDeb" }.configureEach {
    val debs = layout.buildDirectory.dir(if (name == "packageDeb") "compose/binaries/main/deb" else "compose/binaries/main-release/deb")
    val script = file("linux/fix-deb.sh")
    doLast {
        debs.get().asFile.listFiles { f -> f.name.endsWith(".deb") }.orEmpty().forEach { deb ->
            val code = ProcessBuilder("bash", script.path, deb.path).inheritIO().start().waitFor()
            if (code != 0) throw GradleException("fix-deb.sh failed for ${deb.name}")
        }
    }
}
