import SwiftUI

enum MenuBarRevealMode: String {
    case off, smart, option
}

/// Only the portion above the menu bar's bottom edge is handed back to macOS.
/// The hardware cutout and the player below the bar remain in place.
enum MenuBarSide: Equatable {
    case left, right
}

struct MenuBarReveal {
    private var previous: CGPoint?
    private(set) var side: MenuBarSide?

    mutating func update(mode: MenuBarRevealMode, point: CGPoint, option: Bool,
                         bar: CGRect, cutoutWidth: CGFloat, surfaceWidth: CGFloat) {
        defer { previous = point }
        let dx = point.x - bar.midX
        let distance = abs(dx)
        let edge = surfaceWidth / 2
        let candidate: MenuBarSide = dx < 0 ? .left : .right
        // AppKit can report the top row as exactly screenFrame.maxY.
        func inBar(_ p: CGPoint) -> Bool {
            p.x >= bar.minX && p.x < bar.maxX && p.y >= bar.minY && p.y <= bar.maxY
        }
        guard mode != .off, inBar(point), surfaceWidth > cutoutWidth,
              distance > cutoutWidth / 2, distance <= edge + 14 else {
            side = nil
            return
        }
        // Entering from the player or the cutout keeps Ledge's own buttons
        // usable. Approaching horizontally from the menu bar reveals icons.
        let approaching = previous.map {
            inBar($0) && (dx < 0 ? $0.x <= bar.midX - edge : $0.x >= bar.midX + edge)
        } ?? false
        if option || (mode == .smart && (side == candidate || approaching)) {
            side = candidate
        } else {
            side = nil
        }
    }
}

/// Interpolate both edges separately so crossing the center mid-animation
/// reverses the old wing instead of snapping it back into place.
struct MenuBarRevealMask: Shape {
    var left: CGFloat
    var right: CGFloat
    let cutoutWidth: CGFloat
    let height: CGFloat
    let expanded: Bool

    init(side: MenuBarSide?, cutoutWidth: CGFloat, height: CGFloat, expanded: Bool = true) {
        left = side == .left ? 1 : 0
        right = side == .right ? 1 : 0
        self.cutoutWidth = cutoutWidth
        self.height = height
        self.expanded = expanded
    }

    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { AnimatablePair(left, right) }
        set { left = newValue.first; right = newValue.second }
    }

    func path(in rect: CGRect) -> Path {
        let travel = max(0, (rect.width - cutoutWidth) / 2)
        let x0 = rect.minX + travel * left
        let x1 = rect.maxX - travel * right
        let y = min(rect.maxY, rect.minY + height)
        var path = Path()
        if !expanded {
            // Preserve the hardware notch's rounded lower corner as the wing
            // slides away. The normal silhouette still supplies the top flare.
            let radius = min(13, height / 2)
            path.addRoundedRect(in: CGRect(x: x0, y: rect.minY - radius, width: x1 - x0,
                                           height: y - rect.minY + radius),
                                cornerSize: CGSize(width: radius, height: radius))
        } else {
            let r = min(12, height / 2)
            path.move(to: CGPoint(x: x0, y: rect.minY))
            path.addLine(to: CGPoint(x: x0, y: y - r))
            path.addQuadCurve(to: CGPoint(x: x0 - r, y: y), control: CGPoint(x: x0, y: y))
            path.addLine(to: CGPoint(x: x1 + r, y: y))
            path.addQuadCurve(to: CGPoint(x: x1, y: y - r), control: CGPoint(x: x1, y: y))
            path.addLine(to: CGPoint(x: x1, y: rect.minY))
            path.closeSubpath()
        }
        path.addRect(CGRect(x: rect.minX, y: y, width: rect.width, height: rect.maxY - y))
        return path
    }
}
