// Makes the iPhone app icon from your own picture, like the Mac app does: app/logo.local.png (kept out of git) →
// ios/VPNSyncPhone/AppIconLocal.icon (also kept out of git), drawn in layers by app/make-icon.swift, as the app's own
// icon is. Then put  VPNSYNC_APP_ICON = AppIconLocal  in ios/Local.xcconfig.
// Usage (from ios/): swift make-local-icon.swift
import Foundation

guard FileManager.default.fileExists(atPath: "../app/logo.local.png") else { print("no picture at app/logo.local.png"); exit(1) }
// (the flat icon set this made before the icon had layers has the same name, and Xcode refuses two)
try? FileManager.default.removeItem(atPath: "VPNSyncPhone/Assets.xcassets/AppIconLocal.appiconset")
let make = Process()
make.executableURL = URL(fileURLWithPath: "/usr/bin/env")
make.arguments = ["swift", "make-icon.swift", "--layers", "../ios/VPNSyncPhone/AppIconLocal.icon"]
make.currentDirectoryURL = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).deletingLastPathComponent().appendingPathComponent("app")
try make.run()
make.waitUntilExit()
guard make.terminationStatus == 0 else { exit(make.terminationStatus) }
print("wrote VPNSyncPhone/AppIconLocal.icon; set VPNSYNC_APP_ICON = AppIconLocal in ios/Local.xcconfig")
