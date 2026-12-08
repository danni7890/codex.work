import AppKit

let outputDirectory = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
let iconsetDirectory = outputDirectory.appendingPathComponent("AppIcon.iconset", isDirectory: true)
try? FileManager.default.removeItem(at: iconsetDirectory)
try FileManager.default.createDirectory(at: iconsetDirectory, withIntermediateDirectories: true)

func makeIcon(size: Int) -> NSImage {
    let dimensions = NSSize(width: size, height: size)
    let image = NSImage(size: dimensions)
    image.lockFocus()
    defer { image.unlockFocus() }

    guard let context = NSGraphicsContext.current else { return image }
    context.imageInterpolation = .high
    context.shouldAntialias = true

    let bounds = NSRect(origin: .zero, size: dimensions)
    NSColor.clear.setFill()
    bounds.fill()

    let inset = CGFloat(size) * 0.075
    let iconRect = bounds.insetBy(dx: inset, dy: inset)
    let radius = CGFloat(size) * 0.205
    let background = NSBezierPath(roundedRect: iconRect, xRadius: radius, yRadius: radius)

    let shadow = NSShadow()
    shadow.shadowColor = NSColor.black.withAlphaComponent(0.20)
    shadow.shadowOffset = NSSize(width: 0, height: -CGFloat(size) * 0.012)
    shadow.shadowBlurRadius = CGFloat(size) * 0.035
    shadow.set()

    NSColor(calibratedRed: 0.965, green: 0.945, blue: 0.900, alpha: 1).setFill()
    background.fill()

    NSGraphicsContext.current?.saveGraphicsState()
    background.addClip()

    let gradient = NSGradient(colors: [
        NSColor(calibratedRed: 0.985, green: 0.972, blue: 0.944, alpha: 1),
        NSColor(calibratedRed: 0.893, green: 0.828, blue: 0.711, alpha: 1)
    ])
    gradient?.draw(in: background, angle: -58)

    let ruleColor = NSColor(calibratedRed: 0.655, green: 0.298, blue: 0.180, alpha: 0.13)
    ruleColor.setStroke()
    for y in stride(from: CGFloat(size) * 0.24, through: CGFloat(size) * 0.79, by: CGFloat(size) * 0.092) {
        let line = NSBezierPath()
        line.move(to: NSPoint(x: iconRect.minX, y: y))
        line.line(to: NSPoint(x: iconRect.maxX, y: y))
        line.lineWidth = max(1, CGFloat(size) * 0.0022)
        line.stroke()
    }

    NSGraphicsContext.current?.restoreGraphicsState()

    let ink = NSColor(calibratedRed: 0.165, green: 0.130, blue: 0.105, alpha: 1)
    ink.setFill()

    let font = NSFont(name: "NewYork-Bold", size: CGFloat(size) * 0.49)
        ?? NSFont.systemFont(ofSize: CGFloat(size) * 0.49, weight: .black)
    let attributes: [NSAttributedString.Key: Any] = [
        .font: font,
        .foregroundColor: ink
    ]
    let letter = NSAttributedString(string: "T", attributes: attributes)
    letter.draw(at: NSPoint(
        x: CGFloat(size) * 0.285,
        y: CGFloat(size) * 0.245
    ))

    let accent = NSColor(calibratedRed: 0.655, green: 0.298, blue: 0.180, alpha: 1)
    accent.setFill()
    let dotSize = CGFloat(size) * 0.052
    NSBezierPath(
        ovalIn: NSRect(
            x: CGFloat(size) * 0.685,
            y: CGFloat(size) * 0.245,
            width: dotSize,
            height: dotSize
        )
    ).fill()

    return image
}

let iconSpecs: [(String, Int)] = [
    ("icon_16x16.png", 16),
    ("icon_16x16@2x.png", 32),
    ("icon_32x32.png", 32),
    ("icon_32x32@2x.png", 64),
    ("icon_128x128.png", 128),
    ("icon_128x128@2x.png", 256),
    ("icon_256x256.png", 256),
    ("icon_256x256@2x.png", 512),
    ("icon_512x512.png", 512),
    ("icon_512x512@2x.png", 1024)
]

for (name, size) in iconSpecs {
    let image = makeIcon(size: size)
    guard
        let tiff = image.tiffRepresentation,
        let bitmap = NSBitmapImageRep(data: tiff),
        let png = bitmap.representation(using: .png, properties: [:])
    else {
        fatalError("Could not render \(name)")
    }
    try png.write(to: iconsetDirectory.appendingPathComponent(name))
}
