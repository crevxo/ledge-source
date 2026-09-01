import AppKit

let output = CommandLine.arguments.dropFirst().first ?? "Resources/Lunette.iconset"
let fm = FileManager.default
try? fm.removeItem(atPath: output)
try fm.createDirectory(atPath: output, withIntermediateDirectories: true)

func draw(_ pixels: Int) throws -> Data {
    let size = NSSize(width: pixels, height: pixels)
    guard let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: pixels,
        pixelsHigh: pixels,
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .deviceRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0
    ) else { throw CocoaError(.fileWriteUnknown) }

    rep.size = size
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let scale = CGFloat(pixels) / 1024
    let canvas = NSRect(origin: .zero, size: size)
    NSColor.clear.setFill()
    canvas.fill()

    let tile = NSBezierPath(roundedRect: NSRect(x: 72*scale, y: 72*scale, width: 880*scale, height: 880*scale),
                            xRadius: 210*scale, yRadius: 210*scale)
    NSColor(calibratedWhite: 0.055, alpha: 1).setFill()
    tile.fill()

    // An lunette window reduced to three structural shapes: frame, opening, sill.
    let frame = NSBezierPath(roundedRect: NSRect(x: 246*scale, y: 244*scale, width: 532*scale, height: 570*scale),
                             xRadius: 176*scale, yRadius: 176*scale)
    NSColor(calibratedRed: 0.92, green: 0.87, blue: 0.76, alpha: 1).setFill()
    frame.fill()

    let opening = NSBezierPath(roundedRect: NSRect(x: 316*scale, y: 314*scale, width: 392*scale, height: 430*scale),
                               xRadius: 116*scale, yRadius: 116*scale)
    NSColor(calibratedWhite: 0.055, alpha: 1).setFill()
    opening.fill()

    let divider = NSRect(x: 494*scale, y: 324*scale, width: 36*scale, height: 400*scale)
    NSColor(calibratedRed: 0.72, green: 0.34, blue: 0.16, alpha: 1).setFill()
    divider.fill()

    let sill = NSBezierPath(roundedRect: NSRect(x: 206*scale, y: 226*scale, width: 612*scale, height: 76*scale),
                            xRadius: 38*scale, yRadius: 38*scale)
    NSColor(calibratedRed: 0.72, green: 0.34, blue: 0.16, alpha: 1).setFill()
    sill.fill()

    NSGraphicsContext.restoreGraphicsState()
    guard let data = rep.representation(using: .png, properties: [:]) else {
        throw CocoaError(.fileWriteUnknown)
    }
    return data
}

let outputs: [(String, Int)] = [
    ("icon_16x16.png", 16), ("icon_16x16@2x.png", 32),
    ("icon_32x32.png", 32), ("icon_32x32@2x.png", 64),
    ("icon_128x128.png", 128), ("icon_128x128@2x.png", 256),
    ("icon_256x256.png", 256), ("icon_256x256@2x.png", 512),
    ("icon_512x512.png", 512), ("icon_512x512@2x.png", 1024)
]

for (name, pixels) in outputs {
    try draw(pixels).write(to: URL(fileURLWithPath: output).appendingPathComponent(name))
}

func be32(_ value: Int) -> Data {
    var integer = UInt32(value).bigEndian
    return Data(bytes: &integer, count: 4)
}

let chunks: [(String, Int)] = [
    ("icp4", 16), ("icp5", 32), ("icp6", 64),
    ("ic07", 128), ("ic08", 256), ("ic09", 512), ("ic10", 1024)
]
var body = Data()
for (type, pixels) in chunks {
    let png = try draw(pixels)
    body.append(type.data(using: .ascii)!)
    body.append(be32(png.count + 8))
    body.append(png)
}
var icns = Data("icns".utf8)
icns.append(be32(body.count + 8))
icns.append(body)
let icnsURL = URL(fileURLWithPath: output).deletingLastPathComponent().appendingPathComponent("AppIcon.icns")
try icns.write(to: icnsURL, options: .atomic)
