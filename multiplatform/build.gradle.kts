plugins {
    alias(libs.plugins.android.application) apply false
    alias(libs.plugins.android.kmp.library) apply false
    alias(libs.plugins.kotlin.multiplatform) apply false
    alias(libs.plugins.kotlin.jvm) apply false
    alias(libs.plugins.kotlin.serialization) apply false
    alias(libs.plugins.compose.compiler) apply false
    alias(libs.plugins.compose.multiplatform) apply false
}

// One version for VPN Sync's apps: the Mac app's (app/Info.plist), which is what a release's tag says. (The server
// tools' VERSION may be an older fix of the same x.y.)
val vpnSyncVersion: String = Regex("<key>CFBundleShortVersionString</key>\\s*<string>([0-9.]+)</string>")
    .find(rootProject.file("../app/Info.plist").readText())?.groupValues?.get(1)
    ?: error("no CFBundleShortVersionString in app/Info.plist")
extra["vpnSyncVersion"] = vpnSyncVersion
