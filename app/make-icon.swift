// Draws VPN Sync's icons from its picture: app/logo.png (the GitHub profile's picture), or app/logo.local.png (a
// picture of your own, kept out of git) when there is one and --official isn't given.
// Usage (from app/):
//   swift make-icon.swift [--official] out.png              the Mac icon, 1024×1024: the picture on macOS's tile
//   swift make-icon.swift [--official] --ios out.png        the iPhone icon, 1024×1024, square (iOS rounds it)
//   swift make-icon.swift [--official] --android out.png    the Android launcher icon's one layer, 432×432
//   swift make-icon.swift [--official] --tile N out.png     N×N, the picture on a rounded tile to the edges (Windows
//                                                           and Linux: the window, the menu, the installer)
// The Mac app (build.sh) takes a picture of your own; the icons kept in git (ios/, multiplatform/) are --official.
import AppKit
import CoreGraphics

var args = Array(CommandLine.arguments.dropFirst())
let official = args.first == "--official"
if official { args.removeFirst() }
func usage() -> Never { print("usage: swift make-icon.swift [--official] [--ios | --android | --tile N] out.png"); exit(2) }

let source = !official && FileManager.default.fileExists(atPath: "logo.local.png") ? "logo.local.png" : "logo.png"
guard let pic = NSImage(contentsOfFile: source), let cg = pic.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
    print("no picture at app/\(source)"); exit(1)
}

let cs = CGColorSpace(name: CGColorSpace.sRGB)!
func white(_ a: CGFloat) -> CGColor { CGColor(colorSpace: cs, components: [1, 1, 1, a])! }
func canvas(_ side: Int, opaque: Bool = false) -> CGContext {
    let c = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0, space: cs,
                      bitmapInfo: opaque ? CGImageAlphaInfo.noneSkipLast.rawValue : CGImageAlphaInfo.premultipliedLast.rawValue)!
    c.interpolationQuality = .high
    return c
}
/// The picture filling [r], the longer side cropped.
func drawPicture(_ ctx: CGContext, in r: CGRect) {
    let w = CGFloat(cg.width), h = CGFloat(cg.height), k = max(r.width / w, r.height / h)
    ctx.draw(cg, in: CGRect(x: r.midX - w * k / 2, y: r.midY - h * k / 2, width: w * k, height: h * k))
}
/// A soft highlight at the top of [r], like light on glass.
func highlight(_ ctx: CGContext, in r: CGRect, alpha: CGFloat, depth: CGFloat) {
    ctx.drawLinearGradient(CGGradient(colorsSpace: cs, colors: [white(alpha), white(0)] as CFArray, locations: [0, 1])!,
                           start: CGPoint(x: r.midX, y: r.maxY), end: CGPoint(x: r.midX, y: r.maxY - r.height * depth), options: [])
}
func write(_ ctx: CGContext, _ out: String) -> Never {
    try! NSBitmapImageRep(cgImage: ctx.makeImage()!).representation(using: .png, properties: [:])!
        .write(to: URL(fileURLWithPath: out))
    exit(0)
}

switch args.count == 1 ? "mac" : args[0] {
case "mac":
    // macOS's icon grid: an 824×824 tile in the middle of 1024, with its shadow and a fine light edge
    let ctx = canvas(1024)
    let body = CGRect(x: 100, y: 100, width: 824, height: 824)
    let tile = CGPath(roundedRect: body, cornerWidth: 186, cornerHeight: 186, transform: nil)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -14), blur: 34, color: CGColor(colorSpace: cs, components: [0, 0, 0, 0.38])!)
    ctx.addPath(tile); ctx.setFillColor(CGColor(colorSpace: cs, components: [0.125, 0.125, 0.125, 1])!); ctx.fillPath()
    ctx.restoreGState()
    ctx.saveGState()
    ctx.addPath(tile); ctx.clip()
    drawPicture(ctx, in: body)
    highlight(ctx, in: body, alpha: 0.18, depth: 0.27)
    ctx.restoreGState()
    ctx.addPath(CGPath(roundedRect: body.insetBy(dx: 1.5, dy: 1.5), cornerWidth: 185, cornerHeight: 185, transform: nil))
    ctx.setStrokeColor(white(0.22)); ctx.setLineWidth(3); ctx.strokePath()
    write(ctx, args[0])
case "--ios" where args.count == 2:
    let ctx = canvas(1024, opaque: true)
    let all = CGRect(x: 0, y: 0, width: 1024, height: 1024)
    drawPicture(ctx, in: all)
    highlight(ctx, in: all, alpha: 0.16, depth: 0.26)
    write(ctx, args[1])
case "--android" where args.count == 2:
    // An adaptive icon is 108 units, of which the launcher shows the middle 72 in its own shape: the whole layer
    // first, for launchers that move it, then the part that shows, cropped as on the iPhone.
    let ctx = canvas(432)
    let all = CGRect(x: 0, y: 0, width: 432, height: 432), shown = all.insetBy(dx: 72, dy: 72)
    drawPicture(ctx, in: all)
    ctx.saveGState(); ctx.clip(to: shown); drawPicture(ctx, in: shown); ctx.restoreGState()
    highlight(ctx, in: shown, alpha: 0.16, depth: 0.26)
    write(ctx, args[1])
case "--tile" where args.count == 3:
    guard let n = Int(args[1]), (16...1024).contains(n) else { usage() }
    let ctx = canvas(n)
    let all = CGRect(x: 0, y: 0, width: n, height: n)
    ctx.addPath(CGPath(roundedRect: all, cornerWidth: CGFloat(n) * 0.225, cornerHeight: CGFloat(n) * 0.225, transform: nil)); ctx.clip()
    drawPicture(ctx, in: all)
    highlight(ctx, in: all, alpha: 0.16, depth: 0.26)
    write(ctx, args[2])
default:
    usage()
}
