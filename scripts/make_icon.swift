import AppKit
import Foundation

let root = URL(fileURLWithPath: CommandLine.arguments[1])
let icnsURL = root.appendingPathComponent("AppIcon.icns")

let specs: [(Int, String)] = [
    (32, "ic11"),
    (64, "ic12"),
    (128, "ic07"),
    (256, "ic13"),
    (256, "ic08"),
    (512, "ic14"),
    (512, "ic09"),
    (1024, "ic10")
]

func renderPNG(px: Int) -> Data? {
    let size = NSSize(width: px, height: px)
    guard let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: px,
        pixelsHigh: px,
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .deviceRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0
    ) else { return nil }

    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)

    let rect = NSRect(origin: .zero, size: size)
    let inset = CGFloat(px) * 0.08
    let cardRect = rect.insetBy(dx: inset, dy: inset)
    let cornerRadius = CGFloat(px) * 0.21

    let path = NSBezierPath(roundedRect: cardRect, xRadius: cornerRadius, yRadius: cornerRadius)
    let gradient = NSGradient(
        starting: NSColor(calibratedRed: 0.10, green: 0.22, blue: 0.48, alpha: 1.0),
        ending: NSColor(calibratedRed: 0.07, green: 0.11, blue: 0.24, alpha: 1.0)
    )!
    gradient.draw(in: path, angle: -90)

    NSColor.white.withAlphaComponent(0.18).setStroke()
    path.lineWidth = max(1, CGFloat(px) * 0.015)
    path.stroke()

    if let symbol = NSImage(systemSymbolName: "speaker.wave.3.fill", accessibilityDescription: nil) {
        let config = NSImage.SymbolConfiguration(pointSize: CGFloat(px) * 0.42, weight: .semibold)
            .applying(NSImage.SymbolConfiguration(paletteColors: [
                .white,
                NSColor(calibratedRed: 0.42, green: 0.80, blue: 1.0, alpha: 1.0),
                NSColor(calibratedRed: 0.55, green: 0.90, blue: 1.0, alpha: 1.0)
            ]))
        if let styled = symbol.withSymbolConfiguration(config) {
            let symSize = styled.size
            let targetRect = NSRect(
                x: (CGFloat(px) - symSize.width) / 2,
                y: (CGFloat(px) - symSize.height) / 2,
                width: symSize.width,
                height: symSize.height
            )
            styled.draw(in: targetRect)
        }
    }

    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])
}

func appendUInt32BE(_ data: inout Data, _ value: UInt32) {
    var big = value.bigEndian
    withUnsafeBytes(of: &big) { data.append(contentsOf: $0) }
}

var body = Data()
for (px, typeCode) in specs {
    if let png = renderPNG(px: px) {
        body.append(contentsOf: typeCode.utf8)
        appendUInt32BE(&body, UInt32(8 + png.count))
        body.append(png)
    }
}

var icnsData = Data("icns".utf8)
appendUInt32BE(&icnsData, UInt32(8 + body.count))
icnsData.append(body)

try icnsData.write(to: icnsURL)
print("Generated \(icnsURL.path) (\(icnsData.count) bytes)")
