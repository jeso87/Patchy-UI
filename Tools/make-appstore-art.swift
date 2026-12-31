import AppKit

// Draws Patchy Remote's App Store product page art (header and search results) from the dark demo
// screenshots in docs/appstore/screenshots, in the style of the release banners: warm dark plate,
// an orange glow, a bold headline. Apple crops these per device, so everything that matters sits in
// the middle third.
//
//   swift Tools/make-appstore-art.swift docs/appstore
//
// Writes header-3840x1646.png and search-3840x2560.png into <folder>/art/.

func hex(_ v: UInt32, _ a: CGFloat = 1) -> NSColor {
    NSColor(srgbRed: CGFloat((v >> 16) & 0xFF) / 255, green: CGFloat((v >> 8) & 0xFF) / 255, blue: CGFloat(v & 0xFF) / 255, alpha: a)
}

let root = URL(fileURLWithPath: CommandLine.arguments[1])
let shots = root.appending(path: "screenshots")
let out = root.appending(path: "art")
try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
let repo = root.deletingLastPathComponent().deletingLastPathComponent()
let icon = NSImage(contentsOf: repo.appending(path: "PatchyRemote/Assets.xcassets/AppIcon.appiconset/icon_1024.png"))!

func shot(_ name: String) -> NSImage { NSImage(contentsOf: shots.appending(path: "iphone17-\(name)-dark.png"))! }

/// An iPhone: the screenshot clipped to the screen's corners inside a dark titanium band, with a shadow.
func phone(_ image: NSImage, in rect: NSRect, angle: CGFloat = 0) {
    NSGraphicsContext.saveGraphicsState()
    let t = NSAffineTransform()
    t.translateX(by: rect.midX, yBy: rect.midY)
    t.rotate(byDegrees: angle)
    t.translateX(by: -rect.midX, yBy: -rect.midY)
    t.concat()
    let band = rect.width * 0.028
    let outer = NSBezierPath(roundedRect: rect, xRadius: rect.width * 0.165, yRadius: rect.width * 0.165)
    let shadow = NSShadow()
    shadow.shadowColor = NSColor(white: 0, alpha: 0.55)
    shadow.shadowBlurRadius = rect.width * 0.09
    shadow.shadowOffset = NSSize(width: 0, height: -rect.width * 0.03)
    NSGraphicsContext.saveGraphicsState()
    shadow.set()
    hex(0x3A3632).setFill()
    outer.fill()
    NSGraphicsContext.restoreGraphicsState()
    NSGradient(starting: hex(0x5A544E), ending: hex(0x2A2724))!.draw(in: outer, angle: -60)
    let screen = rect.insetBy(dx: band, dy: band)
    let inner = NSBezierPath(roundedRect: screen, xRadius: rect.width * 0.14, yRadius: rect.width * 0.14)
    inner.addClip()
    image.draw(in: screen)
    NSGraphicsContext.restoreGraphicsState()
}

func text(_ string: String, size: CGFloat, weight: NSFont.Weight, color: NSColor, centerX: CGFloat, top: CGFloat, tracking: CGFloat = 0) -> CGFloat {
    let style = NSMutableParagraphStyle()
    style.alignment = .center
    let attributes: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: size, weight: weight), .foregroundColor: color,
                                                      .paragraphStyle: style, .kern: tracking]
    let s = NSAttributedString(string: string, attributes: attributes)
    let bounds = s.boundingRect(with: NSSize(width: 3600, height: 2000), options: [.usesLineFragmentOrigin])
    s.draw(with: NSRect(x: centerX - 1800, y: top - bounds.height, width: 3600, height: bounds.height), options: [.usesLineFragmentOrigin])
    return top - bounds.height
}

/// The plate: warm dark gradient with the orange glow top right, as on the release banners.
func plate(_ size: NSSize) {
    NSGradient(starting: hex(0x2A2420), ending: hex(0x141210))!.draw(in: NSRect(origin: .zero, size: size), angle: -90)
    let glow = NSGradient(colors: [hex(0xC8621E, 0.55), hex(0x8A3E12, 0.18), hex(0x141210, 0)], atLocations: [0, 0.45, 1], colorSpace: .sRGB)!
    glow.draw(fromCenter: NSPoint(x: size.width * 0.86, y: size.height * 1.02), radius: 0,
              toCenter: NSPoint(x: size.width * 0.86, y: size.height * 1.02), radius: size.height * 1.1, options: [])
    let glow2 = NSGradient(colors: [hex(0xC8621E, 0.22), hex(0x141210, 0)])!
    glow2.draw(fromCenter: NSPoint(x: size.width * 0.12, y: -size.height * 0.1), radius: 0,
               toCenter: NSPoint(x: size.width * 0.12, y: -size.height * 0.1), radius: size.height * 0.9, options: [])
}

func render(_ size: NSSize, to name: String, draw: () -> Void) throws {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width), pixelsHigh: Int(size.height), bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    rep.size = size
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    NSGraphicsContext.current?.imageInterpolation = .high
    draw()
    NSGraphicsContext.restoreGraphicsState()
    // Opaque PNG: App Store Connect refuses art with an alpha channel.
    let ctx = CGContext(data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    ctx.draw(rep.cgImage!, in: CGRect(origin: .zero, size: size))
    try NSBitmapImageRep(cgImage: ctx.makeImage()!).representation(using: .png, properties: [:])!.write(to: out.appending(path: name))
}

let orange = hex(0xF0913F)

/// The app icon with the home screen's rounded corners (the PNG is square; iOS masks it).
func drawIcon(_ rect: NSRect) {
    NSGraphicsContext.saveGraphicsState()
    let shadow = NSShadow()
    shadow.shadowColor = NSColor(white: 0, alpha: 0.5)
    shadow.shadowBlurRadius = rect.width * 0.12
    shadow.shadowOffset = NSSize(width: 0, height: -rect.width * 0.04)
    shadow.set()
    let shape = NSBezierPath(roundedRect: rect, xRadius: rect.width * 0.225, yRadius: rect.width * 0.225)
    hex(0x2B2622).setFill()
    shape.fill()
    NSGraphicsContext.restoreGraphicsState()
    NSGraphicsContext.saveGraphicsState()
    shape.addClip()
    icon.draw(in: rect)
    NSGraphicsContext.restoreGraphicsState()
}
let phoneRatio: CGFloat = 2622.0 / 1206.0

/// Three phones fanned around a centre point, the middle one in front.
func fan(centerX: CGFloat, bottom: CGFloat, height: CGFloat, spread: CGFloat) {
    let w = height / phoneRatio
    let side = height * 0.9, sideW = side / phoneRatio
    phone(shot("4-preview"), in: NSRect(x: centerX - spread - sideW / 2, y: bottom + height * 0.02, width: sideW, height: side), angle: 6)
    phone(shot("2-site"), in: NSRect(x: centerX + spread - sideW / 2, y: bottom + height * 0.02, width: sideW, height: side), angle: -6)
    phone(shot("1-mac"), in: NSRect(x: centerX - w / 2, y: bottom, width: w, height: height))
}

// Header, 3840×1646: the name and line in the centre, phones rising from the bottom edge.
try render(NSSize(width: 3840, height: 1646), to: "header-3840x1646.png") {
    let size = NSSize(width: 3840, height: 1646)
    plate(size)
    fan(centerX: size.width / 2, bottom: -760, height: 1650, spread: 760)
    let iconSize: CGFloat = 200
    drawIcon(NSRect(x: size.width / 2 - iconSize / 2, y: 1370, width: iconSize, height: iconSize))
    var y = text("Patchy Remote", size: 150, weight: .bold, color: .white, centerX: size.width / 2, top: 1350, tracking: -3)
    y = text("Your local sites, in your pocket.", size: 84, weight: .semibold, color: orange, centerX: size.width / 2, top: y - 6, tracking: -1)
}

// Search results, 3840×2560: headline on top, three phones below.
try render(NSSize(width: 3840, height: 2560), to: "search-3840x2560.png") {
    let size = NSSize(width: 3840, height: 2560)
    plate(size)
    let iconSize: CGFloat = 230
    drawIcon(NSRect(x: size.width / 2 - iconSize / 2, y: 2190, width: iconSize, height: iconSize))
    var y = text("Run your Patchy sites", size: 168, weight: .bold, color: .white, centerX: size.width / 2, top: 2150, tracking: -4)
    y = text("from your iPhone and iPad.", size: 168, weight: .bold, color: orange, centerX: size.width / 2, top: y + 18, tracking: -4)
    _ = text("Start the server, add and share sites, and preview them at their real address.", size: 70, weight: .regular,
             color: hex(0xD8D2CC), centerX: size.width / 2, top: y - 30)
    fan(centerX: size.width / 2, bottom: -680, height: 2200, spread: 900)
}
print("wrote", out.path)
