// Dibuja el icono de la app y genera el AppIcon.appiconset.
//
//   swift scripts/make-icon.swift
//
// Escribe los PNG (16 a 1024 px) y Contents.json en
// ReviewDesk/Assets.xcassets/AppIcon.appiconset. Solo usa AppKit.

import AppKit

let root = URL(fileURLWithPath: CommandLine.arguments[0])
    .deletingLastPathComponent().deletingLastPathComponent()
let iconSet = root.appendingPathComponent("ReviewDesk/Assets.xcassets/AppIcon.appiconset")

func color(_ hex: UInt32, _ alpha: CGFloat = 1) -> NSColor {
    NSColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
            green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255,
            alpha: alpha)
}

/// Dibuja el icono en un lienzo de 1024 × 1024 puntos.
func drawIcon() {
    // Placa con la forma y el margen de los iconos de macOS (824 px, radio ~185).
    let plate = NSRect(x: 100, y: 100, width: 824, height: 824)
    let platePath = NSBezierPath(roundedRect: plate, xRadius: 185, yRadius: 185)

    NSGraphicsContext.saveGraphicsState()
    let shadow = NSShadow()
    shadow.shadowColor = NSColor.black.withAlphaComponent(0.35)
    shadow.shadowBlurRadius = 28
    shadow.shadowOffset = NSSize(width: 0, height: -12)
    shadow.set()
    color(0x2B2F77).setFill()
    platePath.fill()
    NSGraphicsContext.restoreGraphicsState()

    NSGraphicsContext.saveGraphicsState()
    platePath.addClip()
    NSGradient(colors: [color(0x5B6CFF), color(0x3B3FB8), color(0x24205E)],
               atLocations: [0, 0.55, 1], colorSpace: .sRGB)!
        .draw(in: plate, angle: -90)
    // Brillo suave en la mitad superior.
    NSGradient(colors: [NSColor.white.withAlphaComponent(0.18), NSColor.white.withAlphaComponent(0)])!
        .draw(in: NSRect(x: plate.minX, y: plate.midY, width: plate.width, height: plate.height / 2), angle: -90)
    NSGraphicsContext.restoreGraphicsState()

    // Símbolo de pull request: dos ramas y la flecha de fusión.
    let white = NSColor.white
    let line: CGFloat = 46
    let radius: CGFloat = 62
    let leftX: CGFloat = 330, rightX: CGFloat = 610
    let topY: CGFloat = 715, bottomY: CGFloat = 370

    func ring(_ center: NSPoint) {
        let r = NSRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)
        let p = NSBezierPath(ovalIn: r)
        p.lineWidth = line
        white.setStroke()
        p.stroke()
    }

    white.setStroke()
    let trunk = NSBezierPath()
    trunk.move(to: NSPoint(x: leftX, y: topY - radius))
    trunk.line(to: NSPoint(x: leftX, y: bottomY + radius))
    trunk.lineWidth = line
    trunk.lineCapStyle = .round
    trunk.stroke()

    // Rama derecha: sube desde el círculo inferior y gira hacia la izquierda.
    let branch = NSBezierPath()
    branch.move(to: NSPoint(x: rightX, y: bottomY + radius))
    branch.line(to: NSPoint(x: rightX, y: topY - 90))
    branch.curve(to: NSPoint(x: rightX - 90, y: topY),
                 controlPoint1: NSPoint(x: rightX, y: topY - 40),
                 controlPoint2: NSPoint(x: rightX - 40, y: topY))
    branch.line(to: NSPoint(x: 470, y: topY))
    branch.lineWidth = line
    branch.lineCapStyle = .round
    branch.lineJoinStyle = .round
    branch.stroke()

    let arrow = NSBezierPath()
    arrow.move(to: NSPoint(x: 530, y: topY + 68))
    arrow.line(to: NSPoint(x: 460, y: topY))
    arrow.line(to: NSPoint(x: 530, y: topY - 68))
    arrow.lineWidth = line
    arrow.lineCapStyle = .round
    arrow.lineJoinStyle = .round
    arrow.stroke()

    ring(NSPoint(x: leftX, y: topY))
    ring(NSPoint(x: leftX, y: bottomY))
    ring(NSPoint(x: rightX, y: bottomY))

    // Insignia verde de "revisado" abajo a la derecha.
    let badgeCenter = NSPoint(x: 755, y: 265)
    let badgeRadius: CGFloat = 115
    let badge = NSBezierPath(ovalIn: NSRect(x: badgeCenter.x - badgeRadius, y: badgeCenter.y - badgeRadius,
                                            width: badgeRadius * 2, height: badgeRadius * 2))
    NSGraphicsContext.saveGraphicsState()
    let badgeShadow = NSShadow()
    badgeShadow.shadowColor = NSColor.black.withAlphaComponent(0.35)
    badgeShadow.shadowBlurRadius = 18
    badgeShadow.shadowOffset = NSSize(width: 0, height: -6)
    badgeShadow.set()
    color(0x2DBE6C).setFill()
    badge.fill()
    NSGraphicsContext.restoreGraphicsState()
    color(0x24205E).setStroke()
    badge.lineWidth = 22
    badge.stroke()

    let check = NSBezierPath()
    check.move(to: NSPoint(x: badgeCenter.x - 58, y: badgeCenter.y + 2))
    check.line(to: NSPoint(x: badgeCenter.x - 14, y: badgeCenter.y - 44))
    check.line(to: NSPoint(x: badgeCenter.x + 62, y: badgeCenter.y + 50))
    check.lineWidth = 36
    check.lineCapStyle = .round
    check.lineJoinStyle = .round
    white.setStroke()
    check.stroke()
}

func png(pixels: Int) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels,
                               bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                               colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    rep.size = NSSize(width: 1024, height: 1024)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    NSGraphicsContext.current?.imageInterpolation = .high
    drawIcon()
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

try FileManager.default.createDirectory(at: iconSet, withIntermediateDirectories: true)

var images: [String] = []
for points in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let name = "icon_\(points)x\(points)\(scale == 2 ? "@2x" : "").png"
        try png(pixels: points * scale).write(to: iconSet.appendingPathComponent(name))
        images.append("""
            { "filename" : "\(name)", "idiom" : "mac", "scale" : "\(scale)x", "size" : "\(points)x\(points)" }
        """)
    }
}

let contents = """
{
  "images" : [
\(images.joined(separator: ",\n"))
  ],
  "info" : { "author" : "xcode", "version" : 1 }
}

"""
try contents.write(to: iconSet.appendingPathComponent("Contents.json"), atomically: true, encoding: .utf8)
try """
{
  "info" : { "author" : "xcode", "version" : 1 }
}

""".write(to: iconSet.deletingLastPathComponent().appendingPathComponent("Contents.json"),
          atomically: true, encoding: .utf8)

print("Icono generado en \(iconSet.path)")
