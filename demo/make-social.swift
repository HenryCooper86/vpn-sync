// Composes GitHub's social preview image (docs/images/social.jpg, 1280x640): the name and a line on the left, the Mac
// window with the iPhone in front of it on the right, and the Android phone in front of the window's left edge.
// Usage: swift demo/make-social.swift mac.png iphone.png android.png out.png
import AppKit

let a = CommandLine.arguments
guard a.count >= 5, let mac = NSImage(contentsOfFile: a[1])?.cgImage(forProposedRect: nil, context: nil, hints: nil),
      let phone = NSImage(contentsOfFile: a[2])?.cgImage(forProposedRect: nil, context: nil, hints: nil),
      let android = NSImage(contentsOfFile: a[3])?.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
    print("usage: swift make-social.swift mac.png iphone.png android.png out.png"); exit(1)
}
let W = 1280.0, H = 640.0
let cs = CGColorSpace(name: CGColorSpace.sRGB)!
let ctx = CGContext(data: nil, width: Int(W), height: Int(H), bitsPerComponent: 8, bytesPerRow: 0, space: cs,
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
ctx.interpolationQuality = .high

// background: a deep blue-violet wash, like the app's backdrop
let bg = CGGradient(colorsSpace: cs, colors: [CGColor(red: 0.10, green: 0.13, blue: 0.27, alpha: 1),
                                             CGColor(red: 0.22, green: 0.16, blue: 0.40, alpha: 1),
                                             CGColor(red: 0.08, green: 0.20, blue: 0.30, alpha: 1)] as CFArray,
                    locations: [0, 0.55, 1])!
ctx.drawLinearGradient(bg, start: CGPoint(x: 0, y: H), end: CGPoint(x: W, y: 0), options: [])
for (x, y, r, c) in [(300.0, 420.0, 520.0, CGColor(red: 0.35, green: 0.45, blue: 1, alpha: 0.28)),
                     (1150.0, 160.0, 480.0, CGColor(red: 0.75, green: 0.35, blue: 1, alpha: 0.22))] {
    let g = CGGradient(colorsSpace: cs, colors: [c, CGColor(red: 0, green: 0, blue: 0, alpha: 0)] as CFArray, locations: [0, 1])!
    ctx.drawRadialGradient(g, startCenter: CGPoint(x: x, y: y), startRadius: 0, endCenter: CGPoint(x: x, y: y), endRadius: r, options: [])
}

func place(_ img: CGImage, height h: Double, x: Double, y: Double, radius: Double, shadow: Double) -> CGRect {
    let w = h * Double(img.width) / Double(img.height)
    let r = CGRect(x: x, y: y, width: w, height: h)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -18), blur: shadow, color: CGColor(red: 0, green: 0, blue: 0, alpha: 0.5))
    ctx.addPath(CGPath(roundedRect: r, cornerWidth: radius, cornerHeight: radius, transform: nil))
    ctx.setFillColor(CGColor(gray: 0.1, alpha: 1)); ctx.fillPath()
    ctx.restoreGState()
    ctx.saveGState()
    ctx.addPath(CGPath(roundedRect: r, cornerWidth: radius, cornerHeight: radius, transform: nil)); ctx.clip()
    ctx.draw(img, in: r)
    ctx.restoreGState()
    return r
}

// the Mac window and the phone on the right, the phone overlapping the window's right edge and running off the bottom
let mh = 555.0, mw = mh * Double(mac.width) / Double(mac.height)
let ph = 500.0, pw = ph * Double(phone.width) / Double(phone.height)
let overlap = 85.0
let left = W - 70 - (mw + pw - overlap)
let px = left + mw - overlap, py = 26.0
_ = place(mac, height: mh, x: left, y: H - 30 - mh, radius: 12, shadow: 36)
let bezel = CGRect(x: px - 8, y: py - 8, width: pw + 16, height: ph + 16)
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -14), blur: 40, color: CGColor(red: 0, green: 0, blue: 0, alpha: 0.55))
ctx.addPath(CGPath(roundedRect: bezel, cornerWidth: 38, cornerHeight: 38, transform: nil))
ctx.setFillColor(CGColor(red: 0.06, green: 0.06, blue: 0.08, alpha: 1)); ctx.fillPath()
ctx.restoreGState()
_ = place(phone, height: ph, x: px, y: py, radius: 31, shadow: 0)
// the Android phone: smaller, lower, over the window's left edge (a thinner, squarer bezel than the iPhone's)
let ah = 400.0, aw = ah * Double(android.width) / Double(android.height)
let ax = left - aw * 0.55, ay = 18.0
let abezel = CGRect(x: ax - 6, y: ay - 6, width: aw + 12, height: ah + 12)
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -14), blur: 36, color: CGColor(red: 0, green: 0, blue: 0, alpha: 0.55))
ctx.addPath(CGPath(roundedRect: abezel, cornerWidth: 26, cornerHeight: 26, transform: nil))
ctx.setFillColor(CGColor(red: 0.06, green: 0.06, blue: 0.08, alpha: 1)); ctx.fillPath()
ctx.restoreGState()
_ = place(android, height: ah, x: ax, y: ay, radius: 21, shadow: 0)

// the words
func text(_ s: String, size: CGFloat, weight: NSFont.Weight, alpha: CGFloat, x: CGFloat, y: CGFloat) {
    let a = NSAttributedString(string: s, attributes: [.font: NSFont.systemFont(ofSize: size, weight: weight),
                                                       .foregroundColor: NSColor(white: 1, alpha: alpha)])
    let line = CTLineCreateWithAttributedString(a)
    ctx.textPosition = CGPoint(x: x, y: y)
    CTLineDraw(line, ctx)
}
text("VPN Sync", size: 68, weight: .bold, alpha: 1, x: 52, y: 362)
for (i, l) in ["Your own VPN servers,", "from your Mac, iPhone,", "Android, Windows and Linux"].enumerated() {
    text(l, size: 27, weight: .regular, alpha: 0.82, x: 52, y: 306 - CGFloat(i) * 31)
}

let img = NSBitmapImageRep(cgImage: ctx.makeImage()!)
try! img.representation(using: .jpeg, properties: [.compressionFactor: 0.86])!.write(to: URL(fileURLWithPath: a[4]))
print("wrote \(a[4])")
