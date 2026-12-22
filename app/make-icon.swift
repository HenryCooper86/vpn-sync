// Draws VPN Sync's icons from its picture: app/logo.png (the GitHub profile's picture), or app/logo.local.png (a
// picture of your own, kept out of git) when there is one and --official isn't given.
// Usage (from app/):
//   swift make-icon.swift [--official] out.png              the Mac icon, 1024×1024: the picture on macOS's tile
//   swift make-icon.swift [--official] --ios out.png        the iPhone icon, 1024×1024, square (iOS rounds it)
//   swift make-icon.swift [--official] --android out.png    the Android launcher icon's one layer, 432×432
//   swift make-icon.swift [--official] --tile N out.png     N×N, the picture on a rounded tile to the edges (Windows
//                                                           and Linux: the window, the menu, the installer)
//   swift make-icon.swift [--official] --layers Out.icon    an Icon Composer icon (iPhone, Mac): the picture behind,
//                                                           the person in front of it, and how each looks in the
//                                                           system's Dark, Clear and Tinted styles
//   swift make-icon.swift [--official] --android-mono [--night] out.png
//                                                           the Android themed icon's one-colour layer, 432×432
//                                                           (--night: the one for dark mode)
// The Mac app (build.sh, --layers) takes a picture of your own; the icons kept in git (ios/, multiplatform/) are
// --official.
import AppKit
import CoreGraphics
import CoreImage
import Vision

var args = Array(CommandLine.arguments.dropFirst())
let official = args.first == "--official"
if official { args.removeFirst() }
func usage() -> Never {
    print("usage: swift make-icon.swift [--official] [--ios | --android | --tile N | --android-mono] out.png")
    print("       swift make-icon.swift [--official] --layers Out.icon"); exit(2)
}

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

// MARK: layers, for the system's icon styles
//
// iOS 26 and macOS 26 draw an icon in Default, Dark, Clear and Tinted styles. From one flat picture, Clear and Tinted
// keep only its brightness: the misty background and the person become one milky grey. From layers they keep the
// person in front of glass. The layers:
//   background       the picture, as it always was (the person is in it too, under the layer in front)
//   background-dark  the picture blurred and darkened to charcoal, for Dark
//   subject          the person alone (Vision's subject lifting, as Photos does), in front
//   subject-mono     the person in black and white with its local contrast raised, for Clear and Tinted: these use
//                    only brightness, so the face, goggles and beard must read in it

let ci = CIContext(options: [.workingColorSpace: cs, .outputColorSpace: cs])
let side = 1024
let square = CGRect(x: 0, y: 0, width: side, height: side)

/// The picture filling the square, opaque.
func pictureImage() -> CIImage {
    let ctx = canvas(side, opaque: true)
    drawPicture(ctx, in: square)
    return CIImage(cgImage: ctx.makeImage()!)
}
/// [img] with [f] applied over its edges as if they went on, cut back to the square (blurs darken edges otherwise).
func edged(_ img: CIImage, _ f: (CIImage) -> CIImage) -> CIImage { f(img.clampedToExtent()).cropped(to: square) }
/// Each channel x → x·scale + bias, the same for r, g and b.
func levels(_ img: CIImage, scale: CGFloat, bias: (CGFloat, CGFloat, CGFloat)) -> CIImage {
    img.applyingFilter("CIColorMatrix", parameters: [
        "inputRVector": CIVector(x: scale, y: 0, z: 0, w: 0), "inputGVector": CIVector(x: 0, y: scale, z: 0, w: 0),
        "inputBVector": CIVector(x: 0, y: 0, z: scale, w: 0), "inputBiasVector": CIVector(x: bias.0, y: bias.1, z: bias.2, w: 0),
    ]).applyingFilter("CIColorClamp")
}
/// The person: 1 on them, 0 around, the edge softened (the picture is small, so the mask's edge is coarse).
func subjectMask(_ pic: CIImage) -> CIImage {
    let base = ci.createCGImage(pic, from: square)!
    let req = VNGenerateForegroundInstanceMaskRequest()
    let handler = VNImageRequestHandler(cgImage: base)
    do { try handler.perform([req]) } catch { print("subject lifting failed: \(error)"); exit(1) }
    guard let found = req.results?.first,
          let buf = try? found.generateScaledMaskForImage(forInstances: found.allInstances, from: handler) else {
        print("no person found in the picture"); exit(1)
    }
    // (one channel: copied to r, g and b, so blends read it as grey)
    var m = CIImage(cvPixelBuffer: buf).applyingFilter("CIColorMatrix", parameters: [
        "inputRVector": CIVector(x: 1, y: 0, z: 0, w: 0), "inputGVector": CIVector(x: 1, y: 0, z: 0, w: 0),
        "inputBVector": CIVector(x: 1, y: 0, z: 0, w: 0), "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 1),
    ])
    m = edged(m) { $0.applyingGaussianBlur(sigma: 3) }
    m = levels(m, scale: 2, bias: (-0.5, -0.5, -0.5))          // 25%…75% → 0…1: a firm edge, without steps
    return edged(m) { $0.applyingGaussianBlur(sigma: 1) }
}
func cutOut(_ img: CIImage, _ mask: CIImage) -> CIImage {
    img.applyingFilter("CIBlendWithMask", parameters: [kCIInputBackgroundImageKey: CIImage.empty(), kCIInputMaskImageKey: mask]).cropped(to: square)
}
/// Black and white with the local contrast raised (a wide unsharp mask, then a fine one), levels 10%…95%, mid-tones darker.
func monochrome(_ pic: CIImage) -> CIImage {
    var g = pic.applyingFilter("CIColorControls", parameters: [kCIInputSaturationKey: 0])
    g = edged(g) { $0.applyingFilter("CIUnsharpMask", parameters: [kCIInputRadiusKey: 60, kCIInputIntensityKey: 0.6]) }
    g = edged(g) { $0.applyingFilter("CIUnsharpMask", parameters: [kCIInputRadiusKey: 2, kCIInputIntensityKey: 0.5]) }
    g = levels(g, scale: 1 / 0.85, bias: (-0.10 / 0.85, -0.10 / 0.85, -0.10 / 0.85))
    return g.applyingFilter("CIGammaAdjust", parameters: ["inputPower": 1.3])     // (mid-tones down: the face keeps its shadows)
}
/// The picture blurred, nearly grey, and darkened toward a deep slate.
func darkBackground(_ pic: CIImage) -> CIImage {
    let soft = edged(pic) { $0.applyingGaussianBlur(sigma: 16) }.applyingFilter("CIColorControls", parameters: [kCIInputSaturationKey: 0.25])
    let slate: (CGFloat, CGFloat, CGFloat) = (14 / 255, 26 / 255, 31 / 255)
    return levels(soft, scale: 0.24 * 0.75, bias: (slate.0 * 0.25, slate.1 * 0.25, slate.2 * 0.25))
}
func writePNG(_ img: CIImage, _ path: String) {
    do { try ci.writePNGRepresentation(of: img, to: URL(fileURLWithPath: path), format: .RGBA8, colorSpace: cs) }
    catch { print("can't write \(path): \(error)"); exit(1) }
}

/// The icon's description: the person in front (no glass rim: on a photo it draws a jagged white outline), with a
/// soft shadow on the picture behind; the picture gives way to the system's glass in Clear and Tinted.
let iconJSON = """
{
  "groups" : [
    {
      "layers" : [
        {
          "glass" : false,
          "image-name-specializations" : [
            { "value" : "subject.png" },
            { "appearance" : "tinted", "value" : "subject-mono.png" }
          ],
          "name" : "person"
        }
      ],
      "shadow" : { "kind" : "neutral", "opacity" : 0.5 },
      "translucency" : { "enabled" : false, "value" : 0.5 }
    },
    {
      "layers" : [
        {
          "glass" : false,
          "image-name-specializations" : [
            { "value" : "background.png" },
            { "appearance" : "dark", "value" : "background-dark.png" },
            { "appearance" : "tinted", "value" : "none.png" }
          ],
          "name" : "picture"
        }
      ]
    }
  ],
  "supported-platforms" : { "squares" : "shared" }
}

"""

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
case "--layers" where args.count == 2:
    let out = args[1], assets = out + "/Assets"
    try? FileManager.default.removeItem(atPath: out)
    try! FileManager.default.createDirectory(atPath: assets, withIntermediateDirectories: true)
    let p = pictureImage(), mask = subjectMask(p)
    writePNG(p, assets + "/background.png")
    writePNG(darkBackground(p), assets + "/background-dark.png")
    writePNG(cutOut(p, mask), assets + "/subject.png")
    writePNG(cutOut(monochrome(p), mask), assets + "/subject-mono.png")
    writePNG(CIImage(color: .clear).cropped(to: CGRect(x: 0, y: 0, width: 16, height: 16)), assets + "/none.png")      // (no picture: the glass)
    try! iconJSON.write(toFile: out + "/icon.json", atomically: true, encoding: .utf8)
    exit(0)
case "--android-mono" where args.count == 2 || (args.count == 3 && args[1] == "--night"):
    // Android 13's themed icons: one colour, the launcher's, laid out as the --android layer. The launcher inks it
    // dark on a pale circle, and pale on a dark one in dark mode, so a photo in one colour is a negative in one of
    // them. Two layers, the night one in mipmap-night: ink where the person is dark (goggles, eyes, the shadows of the
    // beard and coat) for dark ink, and where they are bright (face, beard) for pale ink. (The Pixel launcher keeps
    // the one it drew when the app was installed or updated, through a change of mode. A woodcut that reads both
    // ways round was tried: at icon size it was noise.)
    let night = args.count == 3
    let p = pictureImage(), mask = subjectMask(p)
    let ink = night ? monochrome(p)
        : levels(monochrome(p).applyingFilter("CIColorInvert"), scale: 1 / 0.55, bias: (-0.25 / 0.55, -0.25 / 0.55, -0.25 / 0.55))
    let lit = ink.applyingFilter("CIMultiplyCompositing", parameters: [kCIInputBackgroundImageKey: mask])
    let white = CIImage(color: .white).cropped(to: square)
    let layer = ci.createCGImage(cutOut(white, lit), from: square)!
    let ctx = canvas(432)
    ctx.draw(layer, in: CGRect(x: 72, y: 72, width: 288, height: 288))
    write(ctx, args[args.count - 1])
default:
    usage()
}
