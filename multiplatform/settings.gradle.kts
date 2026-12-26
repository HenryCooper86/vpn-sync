rootProject.name = "vpn-sync"

pluginManagement {
    repositories { google(); mavenCentral(); gradlePluginPortal() }
}
dependencyResolutionManagement {
    repositories { google(); mavenCentral() }
}

include(":shared", ":androidApp", ":tvApp", ":desktopApp")
