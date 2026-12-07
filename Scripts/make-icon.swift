import AppKit

let outputDirectory = URL(fileURLWithPath: CommandLine.arguments.dropFirst().first ?? "build")
let iconset = outputDirectory.appendingPathComponent("AppIcon.iconset")
try FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)

func render(pixels: Int) -> Data {
    let bitmap = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8, samplesPerPixel: 4,
        hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
    )!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
    let side = CGFloat(pixels)
    let inset = side * 0.09
    let body = NSRect(x: inset, y: inset, width: side - inset * 2, height: side - inset * 2)
    let shape = NSBezierPath(roundedRect: body, xRadius: body.width * 0.225, yRadius: body.width * 0.225)
    NSGradient(colors: [
        NSColor(calibratedRed: 0.10, green: 0.14, blue: 0.20, alpha: 1),
        NSColor(calibratedRed: 0.05, green: 0.07, blue: 0.11, alpha: 1),
    ])!.draw(in: shape, angle: -90)

    let chart = body.insetBy(dx: body.width * 0.2, dy: body.width * 0.2)
    let gap = chart.width * 0.035
    let tiles: [(NSRect, NSColor)] = [
        (NSRect(x: 0, y: 0, width: 0.58, height: 1), .systemBlue),
        (NSRect(x: 0.58, y: 0.42, width: 0.42, height: 0.58), .systemOrange),
        (NSRect(x: 0.58, y: 0, width: 0.24, height: 0.42), .systemGreen),
        (NSRect(x: 0.82, y: 0, width: 0.18, height: 0.42), .systemPink),
    ]
    for (unit, color) in tiles {
        let tile = NSRect(
            x: chart.minX + unit.minX * chart.width + gap / 2,
            y: chart.minY + unit.minY * chart.height + gap / 2,
            width: unit.width * chart.width - gap,
            height: unit.height * chart.height - gap
        )
        color.setFill()
        NSBezierPath(roundedRect: tile, xRadius: chart.width * 0.05, yRadius: chart.width * 0.05).fill()
    }
    NSGraphicsContext.restoreGraphicsState()
    return bitmap.representation(using: .png, properties: [:])!
}

for points in [16, 32, 128, 256, 512] {
    try render(pixels: points).write(to: iconset.appendingPathComponent("icon_\(points)x\(points).png"))
    try render(pixels: points * 2).write(to: iconset.appendingPathComponent("icon_\(points)x\(points)@2x.png"))
}

let iconutil = Process()
iconutil.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
iconutil.arguments = ["-c", "icns", iconset.path, "-o", outputDirectory.appendingPathComponent("AppIcon.icns").path]
try iconutil.run()
iconutil.waitUntilExit()
try FileManager.default.removeItem(at: iconset)
exit(iconutil.terminationStatus)
