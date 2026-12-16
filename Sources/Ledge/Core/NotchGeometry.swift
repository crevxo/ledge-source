import AppKit

/// Describes the physical (or simulated) notch on a screen.
struct NotchGeometry: Equatable {
    var screenFrame: CGRect
    /// Size of the notch cutout itself, in points.
    var notchSize: CGSize
    /// Whether the screen has a real hardware notch.
    var hasHardwareNotch: Bool

    var menuBarHeight: CGFloat = 0

    var menuBarFrame: CGRect {
        let height = max(menuBarHeight, notchSize.height)
        return CGRect(x: screenFrame.minX, y: screenFrame.maxY - height,
                      width: screenFrame.width, height: height)
    }

    /// Offscreen room above a physical display for the antialiased top edge.
    /// The visible notch still begins exactly at `screenFrame.maxY`; this only
    /// prevents the window boundary from flattening the first curved pixels.
    var topEdgeRenderMargin: CGFloat { hasHardwareNotch ? 4 : 0 }

    /// Frame of the notch in screen coordinates (origin bottom-left, AppKit style).
    var notchFrame: CGRect {
        CGRect(
            x: screenFrame.midX - notchSize.width / 2,
            y: screenFrame.maxY - notchSize.height,
            width: notchSize.width,
            height: notchSize.height
        )
    }

    static func forScreen(_ screen: NSScreen) -> NotchGeometry {
        let frame = screen.frame
        let topInset = screen.safeAreaInsets.top
        if topInset > 0 {
            // Real notch: width is what's left between the two auxiliary top areas.
            var width: CGFloat = 200
            if let left = screen.auxiliaryTopLeftArea, let right = screen.auxiliaryTopRightArea {
                width = frame.width - left.width - right.width
            }
            // macOS reports no cutout size. The two available signals bracket
            // it: `safeAreaInsets.top` is the content inset beside the notch
            // and reads short (32 on an M3 Air), while the menu bar's full
            // height reads long (34). The cutout sits between them, nearer the
            // inset — a quarter of the way gives 32.5 on that machine, matched
            // by eye. Half-points matter here, so this is deliberately not
            // rounded. Anything it misses is corrected by the Notch fit
            // sliders in settings.
            let menuBarHeight = frame.maxY - screen.visibleFrame.maxY
            let height = menuBarHeight > topInset
                ? topInset + (menuBarHeight - topInset) * 0.25
                : topInset
            return NotchGeometry(
                screenFrame: frame,
                notchSize: CGSize(width: width, height: height),
                hasHardwareNotch: true,
                menuBarHeight: max(menuBarHeight, topInset.rounded(.up))
            )
        }
        // No hardware notch (external display / older Mac): simulate one sized to the menu bar.
        let menuBarHeight = frame.maxY - screen.visibleFrame.maxY - (screen.visibleFrame.origin.y - frame.origin.y > 0 ? 0 : 0)
        let height = max(24, min(menuBarHeight, 38))
        return NotchGeometry(
            screenFrame: frame,
            notchSize: CGSize(width: 196, height: height),
            hasHardwareNotch: false,
            menuBarHeight: height
        )
    }

    /// The screen Ledge should live on, honoring the user's preference.
    static func preferredScreen(preferBuiltIn: Bool = true) -> NSScreen? {
        let screens = NSScreen.screens
        guard !screens.isEmpty else { return nil }
        if preferBuiltIn, let notched = screens.first(where: { $0.safeAreaInsets.top > 0 }) {
            return notched
        }
        return NSScreen.main ?? screens.first
    }
}
