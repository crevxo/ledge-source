import AppKit
import SwiftUI

enum MediaArtworkColor {
    /// Average color of an image, tuned for use as a UI tint on a black
    /// background (saturation floor + brightness floor so it stays visible).
    static func tint(for image: NSImage?) -> Color {
        colors(for: image).tint
    }

    /// A deep, muted version of the cover's dominant colour, for filling the
    /// open notch. `tint(for:)` is tuned to glow as text on black and reads as
    /// neon when spread over a whole surface, so this one is darkened instead.
    /// Nil for grayscale covers, which would only make a muddy grey.
    static func backgroundTint(for image: NSImage?) -> Color? {
        colors(for: image).background
    }

    /// Both colours from a single pass over the artwork.
    static func colors(for image: NSImage?) -> (tint: Color, background: Color?) {
        let fallback = Color.white.opacity(0.85)
        guard let image,
              let rgb = averageColor(of: image)?.usingColorSpace(.deviceRGB)
        else { return (fallback, nil) }
        var h: CGFloat = 0, s: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        rgb.getHue(&h, saturation: &s, brightness: &b, alpha: &a)

        let tint: Color
        if s < 0.08 {
            // Effectively grayscale artwork — keep a neutral bright tint.
            tint = Color(white: max(0.75, min(b + 0.35, 0.95)))
        } else {
            tint = Color(nsColor: NSColor(
                hue: h,
                // Bright enough to glow on the notch's black: dark covers give dim averages.
                saturation: min(max(s, 0.45), 0.9),
                brightness: min(max(b, 0.9), 1.0),
                alpha: 1
            ))
        }

        let background: Color? = s < 0.12 ? nil : Color(nsColor: NSColor(
            hue: h,
            saturation: min(max(s, 0.4), 0.75),
            brightness: min(max(b * 0.58, 0.26), 0.40),
            alpha: 1
        ))
        return (tint, background)
    }

    /// Downsamples to a small bitmap and averages opaque pixels.
    static func averageColor(of image: NSImage) -> NSColor? {
        let sample = 12
        guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            return nil
        }
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        var pixels = [UInt8](repeating: 0, count: sample * sample * 4)
        guard let ctx = CGContext(
            data: &pixels,
            width: sample,
            height: sample,
            bitsPerComponent: 8,
            bytesPerRow: sample * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        ctx.interpolationQuality = .low
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: sample, height: sample))

        var r = 0.0, g = 0.0, b = 0.0, count = 0.0
        for i in stride(from: 0, to: pixels.count, by: 4) {
            let alpha = Double(pixels[i + 3])
            guard alpha > 25 else { continue }
            r += Double(pixels[i])
            g += Double(pixels[i + 1])
            b += Double(pixels[i + 2])
            count += 1
        }
        guard count > 0 else { return nil }
        return NSColor(
            red: r / count / 255.0,
            green: g / count / 255.0,
            blue: b / count / 255.0,
            alpha: 1
        )
    }

    /// The same tint, darkened until it reads on Liquid Glass in either state.
    ///
    /// `tint(for:)` is tuned bright for a black background, but a glass pill
    /// turns light over a bright page, and a pale tint — grey artwork, no
    /// artwork, a washed-out cover — disappears into it. The glass does not
    /// report which way it has flipped (the environment's colour scheme stays
    /// dark either way), so the tint cannot follow it. Instead its relative
    /// luminance is capped at a level that still contrasts with both: covers
    /// already that dark or darker, like most saturated blues and oranges, pass
    /// through unchanged.
    static func glassSafe(_ color: Color) -> Color {
        guard let srgb = NSColor(color).usingColorSpace(.sRGB),
              relativeLuminance(srgb) > glassLuminanceCap else { return color }
        var hue: CGFloat = 0, saturation: CGFloat = 0, brightness: CGFloat = 0, alpha: CGFloat = 0
        srgb.getHue(&hue, saturation: &saturation, brightness: &brightness, alpha: &alpha)

        // Luminance rises monotonically with HSB brightness at a fixed hue and
        // saturation, so a bisection finds the brightest version under the cap.
        var low: CGFloat = 0, high = brightness
        for _ in 0..<12 {
            let mid = (low + high) / 2
            let candidate = NSColor(hue: hue, saturation: saturation, brightness: mid, alpha: alpha)
            if relativeLuminance(candidate) > glassLuminanceCap { high = mid } else { low = mid }
        }
        return Color(nsColor: NSColor(hue: hue, saturation: saturation, brightness: low, alpha: alpha))
    }

    private static let glassLuminanceCap: CGFloat = 0.40

    /// WCAG relative luminance, 0 for black to 1 for white.
    private static func relativeLuminance(_ color: NSColor) -> CGFloat {
        guard let c = color.usingColorSpace(.sRGB) else { return 0 }
        func linear(_ v: CGFloat) -> CGFloat {
            v <= 0.03928 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear(c.redComponent)
            + 0.7152 * linear(c.greenComponent)
            + 0.0722 * linear(c.blueComponent)
    }
}
