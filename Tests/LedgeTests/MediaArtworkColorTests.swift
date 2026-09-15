import AppKit
import SwiftUI
import XCTest
@testable import Ledge

final class MediaArtworkColorTests: XCTestCase {
    private func luminance(_ color: Color) -> CGFloat {
        let c = NSColor(color).usingColorSpace(.sRGB)!
        func linear(_ v: CGFloat) -> CGFloat { v <= 0.03928 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
        return 0.2126 * linear(c.redComponent) + 0.7152 * linear(c.greenComponent) + 0.0722 * linear(c.blueComponent)
    }

    /// The fallback tint with no artwork, and the grey a greyscale cover gets,
    /// were the colours that vanished on light glass.
    func testPaleTintsAreDarkenedUnderTheCap() {
        let pale: [Color] = [
            .white.opacity(1),
            Color(white: 0.85),
            Color(nsColor: NSColor(hue: 0.15, saturation: 0.35, brightness: 0.95, alpha: 1)),
        ]
        for color in pale {
            let safe = MediaArtworkColor.glassSafe(color)
            XCTAssertLessThanOrEqual(luminance(safe), 0.401)
            // Darkened only as far as needed, not crushed to black.
            XCTAssertGreaterThan(luminance(safe), 0.35)
        }
    }

    func testDarkTintsPassThroughUnchanged() {
        let blue = Color(nsColor: NSColor(hue: 0.6, saturation: 0.7, brightness: 0.8, alpha: 1))
        XCTAssertEqual(luminance(MediaArtworkColor.glassSafe(blue)), luminance(blue), accuracy: 0.0001)
    }
}
