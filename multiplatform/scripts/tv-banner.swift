// Draws the TV app's banner (what Android TV shows on its home screen instead of an icon): the logo and the name on the
// app's dusk colours, 640 by 360. Run in the repo's root: swift multiplatform/scripts/tv-banner.swift
import AppKit

let w = 640, h = 360
let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: w, pixelsHigh: h, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
func c(_ x: Int) -> NSColor { NSColor(deviceRed: CGFloat(x >> 16 & 255) / 255, green: CGFloat(x >> 8 & 255) / 255, blue: CGFloat(x & 255) / 255, alpha: 1) }
NSGradient(colors: [c(0x3A2F7D), c(0x231F52), c(0x142142)])!.draw(in: NSRect(x: 0, y: 0, width: w, height: h), angle: -35)
let logo = NSImage(contentsOfFile: "app/logo.png")!
let side: CGFloat = 200, box = NSRect(x: 56, y: (CGFloat(h) - side) / 2, width: side, height: side)
NSGraphicsContext.saveGraphicsState()
NSBezierPath(roundedRect: box, xRadius: 46, yRadius: 46).addClip()
logo.draw(in: box)
NSGraphicsContext.restoreGraphicsState()
let words = NSAttributedString(string: "VPN Sync", attributes: [.font: NSFont.systemFont(ofSize: 68, weight: .bold), .foregroundColor: NSColor.white])
let s = words.size()
words.draw(at: NSPoint(x: 288, y: (CGFloat(h) - s.height) / 2))
NSGraphicsContext.current?.flushGraphics()
let out = "multiplatform/tvApp/src/main/res/drawable-xxxhdpi"
try FileManager.default.createDirectory(atPath: out, withIntermediateDirectories: true)
try rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: out + "/banner.png"))
