// Draws ReglowPad's icons: `swift mac/icon.swift <output dir>` writes AppIcon.iconset/, MenuBarIcon(@2x).png
// and the iPad app's AppIcon76x76(@2x).png and AppIcon83.5x83.5@2x.png.
// The logo: an old tablet, home button and all, with the sun rising again on its screen.
import AppKit

let output = URL(fileURLWithPath: CommandLine.arguments[1])

func png(_ size: Int, _ name: String, draw: (CGFloat) -> Void) {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size, bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                               bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    draw(CGFloat(size))
    NSGraphicsContext.restoreGraphicsState()
    try! rep.representation(using: .png, properties: [:])!.write(to: output.appendingPathComponent(name))
}

func rounded(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ r: CGFloat) -> NSBezierPath {
    NSBezierPath(roundedRect: NSRect(x: x, y: y, width: w, height: h), xRadius: r, yRadius: r)
}

func circle(_ x: CGFloat, _ y: CGFloat, _ r: CGFloat) -> NSBezierPath {
    NSBezierPath(ovalIn: NSRect(x: x - r, y: y - r, width: 2 * r, height: 2 * r))
}

func color(_ hex: Int, _ alpha: CGFloat = 1) -> NSColor {
    NSColor(srgbRed: CGFloat(hex >> 16 & 0xff) / 255, green: CGFloat(hex >> 8 & 0xff) / 255,
            blue: CGFloat(hex & 0xff) / 255, alpha: alpha)
}

func scaled(_ factor: CGFloat, _ draw: () -> Void) {
    NSGraphicsContext.saveGraphicsState()
    let transform = NSAffineTransform()
    transform.scale(by: factor)
    transform.concat()
    draw()
    NSGraphicsContext.restoreGraphicsState()
}

let night = NSGradient(starting: color(0x1F5C5A), ending: color(0x0B2430))!

/// The glow and the tablet, centered on a 1024 grid.
func motif() {
    NSGradient(starting: color(0xFFB454, 0.55), ending: color(0xFFB454, 0))!
        .draw(fromCenter: NSPoint(x: 512, y: 512), radius: 120, toCenter: NSPoint(x: 512, y: 512), radius: 430, options: [])

    color(0xFFF6E6).setFill()
    rounded(212, 302, 600, 420, 62).fill()
    color(0x0B2430).setFill()
    circle(770, 512, 17).fill()  // home button, on the right in landscape

    let screen = rounded(258, 344, 470, 336, 24)
    NSGraphicsContext.saveGraphicsState()
    screen.addClip()
    NSGradient(colors: [color(0xFFD27A), color(0xFF8A4C), color(0xC8455B)])!.draw(in: screen.bounds, angle: 90)
    let center = NSPoint(x: 493, y: 436)
    for (radius, alpha) in [(200, 0.16), (156, 0.22)] as [(CGFloat, CGFloat)] {
        color(0xFFFFFF, alpha).setFill()
        circle(center.x, center.y, radius).fill()
    }
    color(0xFFF6E6).setFill()
    circle(center.x, center.y, 108).fill()
    color(0x7A2B4A).setFill()  // horizon
    NSRect(x: 258, y: 344, width: 470, height: 92).fill()
    color(0xFFF6E6, 0.55).setFill()  // reflection
    rounded(413, 400, 160, 14, 7).fill()
    rounded(443, 372, 100, 14, 7).fill()
    NSGraphicsContext.restoreGraphicsState()
}

/// Mac icon on Apple's 1024 grid: 824 pt rounded square, 100 pt margin.
func appIcon(_ size: CGFloat) {
    scaled(size / 1024) {
        let tile = rounded(100, 100, 824, 824, 185)
        NSGraphicsContext.saveGraphicsState()
        let shadow = NSShadow()  // in pixels: shadows ignore the transform
        shadow.shadowColor = color(0x000000, 0.35)
        shadow.shadowOffset = NSSize(width: 0, height: -12 * size / 1024)
        shadow.shadowBlurRadius = 24 * size / 1024
        shadow.set()
        color(0x0B2430).setFill()
        tile.fill()
        NSGraphicsContext.restoreGraphicsState()
        night.draw(in: tile, angle: -90)
        tile.addClip()
        motif()
    }
}

/// iPad icon: the same, square and full-bleed (iOS rounds the corners itself).
func iosIcon(_ size: CGFloat) {
    scaled(size / 824) {
        night.draw(in: NSRect(x: 0, y: 0, width: 824, height: 824), angle: -90)
        let shift = NSAffineTransform()
        shift.translateX(by: -100, yBy: -100)
        shift.concat()
        motif()
    }
}

/// Menu bar template image on an 18 pt grid: black silhouette, macOS tints it.
func menuBarIcon(_ size: CGFloat) {
    scaled(size / 18) {
        NSColor.black.set()
        let tablet = rounded(1.1, 3.1, 15.8, 11.8, 2.2)
        tablet.lineWidth = 1.2
        tablet.stroke()
        let sun = NSBezierPath()
        sun.appendArc(withCenter: NSPoint(x: 9, y: 6.4), radius: 2.9, startAngle: 0, endAngle: 180)
        sun.close()
        sun.fill()
        for degrees in [35, 90, 145] as [CGFloat] {
            let a = degrees * .pi / 180
            let ray = NSBezierPath()
            ray.move(to: NSPoint(x: 9 + 4.1 * cos(a), y: 6.4 + 4.1 * sin(a)))
            ray.line(to: NSPoint(x: 9 + 5.5 * cos(a), y: 6.4 + 5.5 * sin(a)))
            ray.lineWidth = 1.1
            ray.lineCapStyle = .round
            ray.stroke()
        }
    }
}

let iconset = output.appendingPathComponent("AppIcon.iconset")
try! FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)
for points in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        png(points * scale, "AppIcon.iconset/icon_\(points)x\(points)\(scale == 2 ? "@2x" : "").png", draw: appIcon)
    }
}
png(18, "MenuBarIcon.png", draw: menuBarIcon)
png(36, "MenuBarIcon@2x.png", draw: menuBarIcon)
png(76, "AppIcon76x76.png", draw: iosIcon)
png(152, "AppIcon76x76@2x.png", draw: iosIcon)
png(167, "AppIcon83.5x83.5@2x.png", draw: iosIcon)
