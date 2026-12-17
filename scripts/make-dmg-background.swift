// Dibuja el fondo de la ventana del DMG (640 × 400 puntos) en 1x y 2x.
//
//   swift scripts/make-dmg-background.swift <carpeta-de-salida> [nombre-de-la-app]
//
// Escribe background.png y background@2x.png; release.sh los une en un TIFF
// con tiffutil. Las posiciones coinciden con las que release.sh da a los iconos:
// la app en x = 170 y Aplicaciones en x = 470, ambas a 200 puntos del borde superior.

import AppKit

let width: CGFloat = 640, height: CGFloat = 400
let args = CommandLine.arguments
guard args.count >= 2 else {
    FileHandle.standardError.write("Uso: make-dmg-background.swift <carpeta> [nombre]\n".data(using: .utf8)!)
    exit(1)
}
let output = URL(fileURLWithPath: args[1])
let appName = args.count >= 3 ? args[2] : "Revisor PR"

func color(_ hex: UInt32, _ alpha: CGFloat = 1) -> NSColor {
    NSColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
            green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255,
            alpha: alpha)
}

func draw() {
    let bounds = NSRect(x: 0, y: 0, width: width, height: height)
    NSGradient(colors: [color(0x2E3192), color(0x1E1B4B)])!.draw(in: bounds, angle: -90)

    let iconY = height - 200

    // Flecha entre la app y Aplicaciones.
    let arrowY = iconY + 8
    let arrow = NSBezierPath()
    arrow.move(to: NSPoint(x: 268, y: arrowY))
    arrow.line(to: NSPoint(x: 370, y: arrowY))
    arrow.move(to: NSPoint(x: 350, y: arrowY + 20))
    arrow.line(to: NSPoint(x: 370, y: arrowY))
    arrow.line(to: NSPoint(x: 350, y: arrowY - 20))
    arrow.lineWidth = 7
    arrow.lineCapStyle = .round
    arrow.lineJoinStyle = .round
    NSColor.white.withAlphaComponent(0.75).setStroke()
    arrow.stroke()

    let paragraph = NSMutableParagraphStyle()
    paragraph.alignment = .center

    let title = NSAttributedString(string: "Instalar \(appName)", attributes: [
        .font: NSFont.systemFont(ofSize: 24, weight: .semibold),
        .foregroundColor: NSColor.white,
        .paragraphStyle: paragraph,
    ])
    title.draw(in: NSRect(x: 0, y: height - 74, width: width, height: 34))

    let hint = NSAttributedString(string: "Arrastra la app a la carpeta Aplicaciones", attributes: [
        .font: NSFont.systemFont(ofSize: 14, weight: .regular),
        .foregroundColor: NSColor.white.withAlphaComponent(0.7),
        .paragraphStyle: paragraph,
    ])
    hint.draw(in: NSRect(x: 0, y: 46, width: width, height: 22))
}

func png(scale: Int) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil,
                               pixelsWide: Int(width) * scale, pixelsHigh: Int(height) * scale,
                               bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                               colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    rep.size = NSSize(width: width, height: height)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    draw()
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
try png(scale: 1).write(to: output.appendingPathComponent("background.png"))
try png(scale: 2).write(to: output.appendingPathComponent("background@2x.png"))
