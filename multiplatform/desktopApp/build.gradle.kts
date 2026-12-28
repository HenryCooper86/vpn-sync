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

// The part that connects a Linux computer (linux/link), carried in the app for the copy from the .tar.gz to install.
tasks.named<ProcessResources>("processResources") { from("linux/link") { into("linux-link") } }

// What connects a Windows computer (wintunnel/): the service's program, WireGuard's driver, and the licences of both, for
// Intel and for ARM, as wintunnel/build.sh leaves them. They go into the app's resources, so into the .msi, and no Windows package is
// made without them.
if (hostOs == "windows") {
    val built = rootProject.file("../wintunnel/out")
    val files = listOf("amd64", "arm64").flatMap { a -> listOf("vpn-sync-tunnel.exe", "wireguard.dll", "wireguard-dll-LICENSE.txt", "vpn-sync-tunnel-LICENSES.txt").map { "$a/$it" } }
    val resources = layout.buildDirectory.dir("windows-resources")
    val windowsTunnel = tasks.register<Sync>("windowsTunnel") {
        from(built) { include(files) }
        into(resources.map { it.dir("windows/tunnel") })
    }
    val checkWindowsTunnel = tasks.register("checkWindowsTunnel") {
        val from = built
        val needed = files
        doLast {
            val missing = needed.filter { !File(from, it).isFile }
            if (missing.isNotEmpty()) throw GradleException("What connects a Windows computer isn't built (${missing.joinToString()} in $from): run wintunnel/build.sh")
        }
    }
    compose.desktop.application.nativeDistributions.appResourcesRootDir.set(resources)
    tasks.matching { it.name == "prepareAppResources" }.configureEach { dependsOn(windowsTunnel) }
    tasks.matching { it.name in setOf("createDistributable", "createReleaseDistributable", "packageMsi", "packageReleaseMsi") }.configureEach { dependsOn(checkWindowsTunnel) }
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
            linux { packageName = "vpn-sync-app"; iconFile.set(project.file("icons/vpn-sync.png")); debMaintainer = "vpn-sync@users.noreply.github.com"; menuGroup = "Network"; appCategory = "Network" }
            windows { menuGroup = "VPN Sync"; iconFile.set(project.file("icons/vpn-sync.ico")); upgradeUuid = "6f4d0c2e-5b7a-4e1f-9a8d-2c3b4e5f6a71"; perUserInstall = true; shortcut = true }
        }
    }
}

// The .deb's and .rpm's install and removal scripts, made to go on where a menu entry can't be added
// (desktopApp/linux/fix-deb.sh and fix-rpm.sh).
for ((kind, release) in listOf("Deb" to false, "Deb" to true, "Rpm" to false, "Rpm" to true)) {
    tasks.matching { it.name == "package${if (release) "Release" else ""}$kind" }.configureEach {
        val dir = layout.buildDirectory.dir("compose/binaries/${if (release) "main-release" else "main"}/${kind.lowercase()}")
        val script = file("linux/fix-${kind.lowercase()}.sh")
        val ext = ".${kind.lowercase()}"
        doLast {
            dir.get().asFile.listFiles { f -> f.name.endsWith(ext) }.orEmpty().forEach { pkg ->
                val code = ProcessBuilder("bash", script.path, pkg.path).inheritIO().start().waitFor()
                if (code != 0) throw GradleException("${script.name} failed for ${pkg.name}")
            }
        }
    }
}
