import AppKit

/// The Lunette mark — a moon with the notch bitten out of its top — drawn as a
/// path so it stays crisp at any size and needs no bundled asset.
///
/// Geometry matches the app icon's generator, with the icon's top-down
/// coordinates flipped into AppKit's y-up space.
enum LunetteGlyph {
    private static let design: CGFloat = 1024
    private static let cx: CGFloat = 512
    private static let cy: CGFloat = design - 491
    private static let radius: CGFloat = 236
    private static let notchWidth: CGFloat = 268
    private static let corner: CGFloat = 50
    private static var nx0: CGFloat { cx - notchWidth / 2 }
    private static var nx1: CGFloat { cx + notchWidth / 2 }
    /// The rounded edge that bites into the moon.
    private static let notchBottom: CGFloat = design - 369

    /// One continuous outline of the moon minus the notch, so it can be filled
    /// or stroked. Built from arcs rather than by erasing pixels, which a
    /// stroke could not follow.
    static func path() -> CGPath {
        let p = CGMutablePath()
        let halfW = notchWidth / 2
        // Where the notch's vertical sides cross the moon.
        let yCross = cy + (radius * radius - halfW * halfW).squareRoot()
        let cornerY = notchBottom + corner

        p.move(to: CGPoint(x: nx0, y: yCross))
        p.addLine(to: CGPoint(x: nx0, y: cornerY))
        p.addArc(center: CGPoint(x: nx0 + corner, y: cornerY),
                 radius: corner, startAngle: .pi, endAngle: .pi * 1.5, clockwise: false)
        p.addLine(to: CGPoint(x: nx1 - corner, y: notchBottom))
        p.addArc(center: CGPoint(x: nx1 - corner, y: cornerY),
                 radius: corner, startAngle: .pi * 1.5, endAngle: 0, clockwise: false)
        p.addLine(to: CGPoint(x: nx1, y: yCross))
        p.addArc(center: CGPoint(x: cx, y: cy), radius: radius,
                 startAngle: atan2(yCross - cy, nx1 - cx),
                 endAngle: atan2(yCross - cy, nx0 - cx),
                 clockwise: true)
        p.closeSubpath()
        return p
    }

    /// Monochrome template for the status item: the icon's moon, minimised.
    /// Filled rather than stroked — an outline at this size needs a stroke
    /// heavy enough to swallow the notch. `glyphFraction` leaves a little
    /// breathing room inside the item, as other filled glyphs do.
    static func statusItemImage(size: CGFloat = 18, glyphFraction: CGFloat = 0.86) -> NSImage {
        let target = size * glyphFraction
        let scale = target / (radius * 2)
        let image = NSImage(size: NSSize(width: size, height: size), flipped: false) { _ in
            guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
            ctx.translateBy(x: (size - target) / 2, y: (size - target) / 2)
            ctx.scaleBy(x: scale, y: scale)
            ctx.translateBy(x: -(cx - radius), y: -(cy - radius))
            ctx.addPath(path())
            ctx.setFillColor(NSColor.black.cgColor)
            ctx.fillPath()
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "Lunette"
        return image
    }
}
